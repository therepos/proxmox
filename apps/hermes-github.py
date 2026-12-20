#!/usr/bin/env python3
# Run by setup-hermes.sh, menu option "GitHub". Not run directly.
"""Hermes as a GitHub App: tokens, connect, disconnect. Never prints secrets.

  hermes-github manifest <code>     finish app creation (GitHub manifest code), save id + key
  hermes-github status              one line: CONNECTED ... / NO_APP / NOT_INSTALLED ... / ERROR ...
  hermes-github check               app, permissions, installation, repos
  hermes-github repos               repos the app can reach: name private protected
  hermes-github disconnect          uninstall the app from the account and delete local files
  hermes-github install-gh          download the gh CLI and put the app-token wrapper in front of it
  hermes-github setup-git           commit as <app>[bot] and push with app tokens
  hermes-github token               print an installation token (for the gh wrapper; do not run by hand)
  hermes-github get                 git credential helper
"""
import base64, io, json, os, platform, subprocess, sys, tarfile, time, urllib.error, urllib.request
from pathlib import Path

SECRETS = Path(os.environ.get("HERMES_SECRETS", "/opt/data/secrets"))
CONF = SECRETS / "github_app.json"
KEY = SECRETS / "github_app.pem"
CACHE = SECRETS / "github_app_token.json"
API = "https://api.github.com"
BIN = Path(os.environ.get("HERMES_BIN", "/opt/data/bin"))
SELF = BIN / "hermes-github"
WRAPPER = """#!/bin/sh
# gh as Hermes' GitHub App (setup-hermes.sh > GitHub). Token minted per call, cached ~1h.
GH_TOKEN="$(%s token)" || { echo "gh: GitHub App not connected (setup-hermes.sh > GitHub)" >&2; exit 1; }
export GH_TOKEN
exec %s "$@"
"""
RULESET = "protect main"


def _write_private(path, text):
    SECRETS.mkdir(mode=0o700, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(text)
    os.replace(tmp, path)


def b64(b):
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


def conf():
    return json.loads(CONF.read_text())


def app_jwt():
    now = int(time.time())
    head = b64(json.dumps({"alg": "RS256", "typ": "JWT"}).encode())
    body = b64(json.dumps({"iat": now - 60, "exp": now + 540, "iss": str(conf()["app_id"])}).encode())
    msg = f"{head}.{body}".encode()
    sig = subprocess.run(["openssl", "dgst", "-sha256", "-sign", str(KEY)], input=msg,
                         capture_output=True, check=True).stdout
    return f"{head}.{body}.{b64(sig)}"


def api(method, path, auth=None, body=None):
    headers = {"Accept": "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28"}
    if auth:
        headers["Authorization"] = auth
    req = urllib.request.Request(API + path, method=method, headers=headers,
                                 data=json.dumps(body).encode() if body is not None else None)
    with urllib.request.urlopen(req, timeout=30) as r:
        raw = r.read()
        return json.loads(raw) if raw else {}


def installation_id(jwt, refresh=False):
    c = conf()
    if c.get("installation_id") and not refresh:
        return c["installation_id"]
    insts = api("GET", "/app/installations", f"Bearer {jwt}")
    if not insts:
        return None
    c["installation_id"] = insts[0]["id"]
    _write_private(CONF, json.dumps(c))
    return c["installation_id"]


def token():
    if CACHE.exists():
        c = json.loads(CACHE.read_text())
        if c.get("exp", 0) - 300 > time.time():
            return c["token"]
    jwt = app_jwt()
    iid = installation_id(jwt)
    if not iid:
        raise SystemExit("NOT_INSTALLED: the GitHub App is not installed on any repository yet")
    try:
        t = api("POST", f"/app/installations/{iid}/access_tokens", f"Bearer {jwt}")
    except urllib.error.HTTPError as e:
        if e.code != 404:
            raise
        iid = installation_id(jwt, refresh=True)  # reinstalled: new installation id
        if not iid:
            raise SystemExit("NOT_INSTALLED: the GitHub App is not installed on any repository yet")
        t = api("POST", f"/app/installations/{iid}/access_tokens", f"Bearer {jwt}")
    exp = time.mktime(time.strptime(t["expires_at"], "%Y-%m-%dT%H:%M:%SZ")) - time.timezone
    _write_private(CACHE, json.dumps({"token": t["token"], "exp": exp}))
    return t["token"]


def repos():
    out, page = [], 1
    while True:
        r = api("GET", f"/installation/repositories?per_page=100&page={page}", f"token {token()}")
        out += r["repositories"]
        if len(out) >= r["total_count"] or not r["repositories"]:
            return out
        page += 1


def protected(full_name, tok):
    try:
        rs = api("GET", f"/repos/{full_name}/rulesets", f"token {tok}")
    except urllib.error.HTTPError:
        return False
    return any(r.get("name") == RULESET and r.get("enforcement") == "active" for r in rs)


def cmd_manifest(code):
    try:
        a = api("POST", f"/app-manifests/{code.strip()}/conversions")
    except urllib.error.HTTPError as e:
        raise SystemExit(f"GitHub refused the code ({e.code}). It lasts one hour and works once; start again.")
    _write_private(KEY, a["pem"])
    _write_private(CONF, json.dumps({"app_id": a["id"], "app_slug": a["slug"], "owner": a["owner"]["login"]}))
    if CACHE.exists():
        CACHE.unlink()
    print(f"{a['slug']} {a['owner']['login']}")


def cmd_status():
    if not CONF.exists() or not KEY.exists():
        print("NO_APP: no GitHub App connected")
        return 2
    try:
        c = conf()
        if not installation_id(app_jwt(), refresh=True):
            print(f"NOT_INSTALLED: {c['app_slug']} is not installed on any repository")
            return 2
        n = len(repos())
    except urllib.error.HTTPError as e:
        print(f"ERROR: GitHub returned {e.code}")
        return 1
    except (OSError, subprocess.CalledProcessError) as e:
        print(f"ERROR: {e.__class__.__name__}")
        return 1
    print(f"CONNECTED: {c['app_slug']}[bot], {n} repos")
    return 0


def cmd_check():
    jwt = app_jwt()
    a = api("GET", "/app", f"Bearer {jwt}")
    print(f"App: {a['slug']} (id {a['id']}), owner {a['owner']['login']}")
    print("Permissions: " + ", ".join(f"{k}={v}" for k, v in sorted(a["permissions"].items())))
    iid = installation_id(jwt, refresh=True)
    if not iid:
        print("Installed: no")
        return
    inst = api("GET", f"/app/installations/{iid}", f"Bearer {jwt}")
    print(f"Installed on: {inst['account']['login']} ({inst['repository_selection']} repositories)")
    print(f"Repos: {len(repos())}")


def cmd_repos():
    tok = token()
    for r in repos():
        print(f"{r['name']} {'private' if r['private'] else 'public'} "
              f"{'protected' if protected(r['full_name'], tok) else 'unprotected'}")


def cmd_unset_git():
    for k in ("user.name", "user.email", "credential.https://github.com.helper"):
        _git("--unset-all", k)
    wrapper = BIN / "gh"
    if wrapper.exists() and "hermes-github" in wrapper.read_text(errors="replace"):
        wrapper.unlink()


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    try:
        if cmd == "manifest" and len(sys.argv) == 3:
            cmd_manifest(sys.argv[2])
        elif cmd == "status":
            sys.exit(cmd_status())
        elif cmd == "check":
            cmd_check()
        elif cmd == "repos":
            cmd_repos()
        elif cmd == "disconnect":
            cmd_disconnect()
            cmd_unset_git()
        elif cmd == "install-gh":
            cmd_install_gh()
        elif cmd == "setup-git":
            cmd_setup_git()
        elif cmd == "token":
            print(token())
        elif cmd == "get":
            req = dict(l.split("=", 1) for l in sys.stdin.read().splitlines() if "=" in l)
            if req.get("host") == "github.com":
                print(f"username=x-access-token\npassword={token()}")
        elif cmd in ("store", "erase"):
            pass
        else:
            sys.exit(__doc__)
    except urllib.error.HTTPError as e:
        sys.exit(f"ERROR: GitHub returned {e.code}")
