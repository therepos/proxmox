#!/usr/bin/env python3
# Run by setup-hermes.sh, menu option "Connector > GitHub". Not run directly.
"""Hermes as a GitHub App: accounts, tokens, connect, disconnect. Never prints secrets.

Each account is a GitHub App of its own, named by its slug. One is on: gh and git use that one.

  hermes-github accounts            one line per account: <app> on|off ready|empty <owner> (empty: no repos yet)
  hermes-github new-name <owner>    a free name for the next app: <owner>-hermes, then <owner>-hermes-02 ...
  hermes-github manifest <code>     finish app creation (GitHub manifest code), save id + key; changes nothing else
  hermes-github use <app>           turn this account on, once GitHub accepts it; the one before it goes off
  hermes-github status [app]        one line: CONNECTED ... / NO_APP / NOT_INSTALLED ... / ERROR ...
  hermes-github check [app]         app, permissions, installation, repos
  hermes-github repos [app]         repos the app can reach: name private protected
  hermes-github disconnect [app]    uninstall the app from its repos and delete its local files; prints the app's
                                    name, then STILL_INSTALLED when GitHub did not uninstall it, then NOW <app>
                                    when it was on and another account took over
  hermes-github install-gh [again]  download the gh CLI (again: even when it is there) and put the app-token
                                    wrapper in front of it
  hermes-github setup-git           commit as <app>[bot] and push with app tokens
  hermes-github token               print an installation token (for the gh wrapper; do not run by hand)
  hermes-github get                 git credential helper

Without [app]: the account that is on.
"""
import base64, calendar, io, json, os, platform, re, subprocess, sys, tarfile, tempfile, time, urllib.error, urllib.request
from pathlib import Path

SECRETS = Path(os.environ.get("HERMES_SECRETS", "/opt/data/secrets"))
ON = SECRETS / "github_app_on"  # the slug of the account that is on; without it the first one is
API = "https://api.github.com"
BIN = Path(os.environ.get("HERMES_BIN", "/opt/data/bin"))
SELF = BIN / "hermes-github"
WRAPPER = """#!/bin/sh
# gh as Hermes' GitHub App (setup-hermes.sh > Connector > GitHub). Token minted per call, cached ~1h.
GH_TOKEN="$(%s token)" || { echo "gh: GitHub App not connected (setup-hermes.sh > Connector > GitHub)" >&2; exit 1; }
export GH_TOKEN
exec %s "$@"
"""
RULESET = "protect main"


def _write_private(path, text):
    SECRETS.mkdir(mode=0o700, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=SECRETS, prefix=path.name + ".")  # own name (0600): gh and git may run together
    try:
        with os.fdopen(fd, "w") as f:
            f.write(text)
        os.replace(tmp, path)
    except BaseException:
        os.unlink(tmp)
        raise


def b64(b):
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


class Account:
    """One GitHub App: github_app.* is the first (as older versions saved it), github_app-<slug>.* the others."""

    def __init__(self, stem):
        self.conf_file = SECRETS / f"{stem}.json"
        self.key = SECRETS / f"{stem}.pem"
        self.cache = SECRETS / f"{stem}_token.json"
        try:
            self.slug = self.conf()["app_slug"]
        except (OSError, ValueError, KeyError, TypeError):  # missing or damaged: still listed, so it can be removed
            self.slug = stem.partition("-")[2] or "unnamed"

    def conf(self):
        return json.loads(self.conf_file.read_text())

    def save(self, **more):
        _write_private(self.conf_file, json.dumps({**self.conf(), **more}))

    def saved(self, key):
        try:
            return self.conf().get(key)
        except (OSError, ValueError, AttributeError):
            return None


def accounts():
    """Every account, the oldest first."""
    stems = [p.stem for p in SECRETS.glob("github_app-*.json") if not p.stem.endswith("_token")]
    found = sorted((Account(s) for s in stems), key=lambda a: (a.saved("added") or 0, a.slug))
    return ([Account("github_app")] if (SECRETS / "github_app.json").exists() else []) + found


def active():
    """The account that is on, None without any."""
    all_ = accounts()
    on = ON.read_text().strip() if ON.exists() else ""
    return next((a for a in all_ if a.slug == on), all_[0] if all_ else None)


def find(slug=None):
    a = next((a for a in accounts() if a.slug == slug), None) if slug else active()
    if not a:
        raise SystemExit(f"NO_APP: {slug} is not connected" if slug else "NO_APP: no GitHub App connected")
    return a


def app_jwt(a):
    now = int(time.time())
    head = b64(json.dumps({"alg": "RS256", "typ": "JWT"}).encode())
    body = b64(json.dumps({"iat": now - 60, "exp": now + 540, "iss": str(a.conf()["app_id"])}).encode())
    msg = f"{head}.{body}".encode()
    sig = subprocess.run(["openssl", "dgst", "-sha256", "-sign", str(a.key)], input=msg,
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


def installation_id(a, jwt, refresh=False):
    iid = a.conf().get("installation_id")
    if iid and not refresh:
        return iid
    insts = api("GET", "/app/installations", f"Bearer {jwt}")
    new = insts[0]["id"] if insts else None
    if new != iid:
        a.save(installation_id=new)
    return new


def token(a):
    if a.cache.exists():
        c = json.loads(a.cache.read_text())
        same = c.get("installation_id") == a.conf().get("installation_id")  # reinstalled: GitHub revoked the old token
        if same and c.get("exp", 0) - 300 > time.time():
            return c["token"]
    jwt = app_jwt(a)
    iid = installation_id(a, jwt)
    if not iid:
        raise SystemExit("NOT_INSTALLED: the GitHub App is not installed on any repository yet")
    try:
        t = api("POST", f"/app/installations/{iid}/access_tokens", f"Bearer {jwt}")
    except urllib.error.HTTPError as e:
        if e.code != 404:
            raise
        iid = installation_id(a, jwt, refresh=True)  # reinstalled: new installation id
        if not iid:
            raise SystemExit("NOT_INSTALLED: the GitHub App is not installed on any repository yet")
        t = api("POST", f"/app/installations/{iid}/access_tokens", f"Bearer {jwt}")
    exp = calendar.timegm(time.strptime(t["expires_at"], "%Y-%m-%dT%H:%M:%SZ"))
    _write_private(a.cache, json.dumps({"token": t["token"], "exp": exp, "installation_id": iid}))
    return t["token"]


def repos(a):
    out, page = [], 1
    while True:
        r = api("GET", f"/installation/repositories?per_page=100&page={page}", f"token {token(a)}")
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


def bot_id(a):
    """The bot's user id, part of its commit address: kept, so switching needs no extra answer from GitHub."""
    if not a.saved("bot_id"):
        a.save(bot_id=api("GET", f"/users/{a.slug}%5Bbot%5D")["id"])
    return a.saved("bot_id")


def cmd_accounts():
    on = active()
    for a in accounts():
        print(a.slug, "on" if a.slug == on.slug else "off", "ready" if a.saved("installation_id") else "empty",
              a.saved("owner") or "-")


def cmd_new_name(owner):
    base = re.sub(r"[^A-Za-z0-9-]", "", owner)[:24] + "-hermes"  # GitHub takes 34 characters, -02 included
    used = {a.slug for a in accounts()}
    for n in range(1, 100):
        name = base if n == 1 else f"{base}-{n:02d}"
        if name.lower() in used:
            continue
        try:
            api("GET", f"/users/{name}%5Bbot%5D")
        except OSError:  # 404: free. No answer: GitHub's own page says so when it is taken
            break
    print(name)


def cmd_manifest(code):
    try:
        new = api("POST", f"/app-manifests/{code.strip()}/conversions")
    except urllib.error.HTTPError as e:
        raise SystemExit(f"GitHub refused the code ({e.code}): it works once and lasts an hour")
    slug = new["slug"]
    on = active()
    # an app deleted on GitHub and made again under its old name takes the place of the old one
    a = next((a for a in accounts() if a.slug == slug), None) or Account(f"github_app-{slug}")
    if on and not ON.exists():
        _write_private(ON, on.slug)
    a.cache.unlink(missing_ok=True)
    _write_private(a.key, new["pem"])
    _write_private(a.conf_file, json.dumps({"app_id": new["id"], "app_slug": slug, "owner": new["owner"]["login"],
                                            "added": int(time.time())}))
    print(f"{slug} {new['owner']['login']}")


def cmd_use(slug):
    a = find(slug)
    if not installation_id(a, app_jwt(a), refresh=True):
        raise SystemExit(f"NOT_INSTALLED: {a.slug} is not installed on any repository")
    bot_id(a)
    turn_on(a)
    print(f"{a.slug}[bot]")


def turn_on(a):
    _write_private(ON, a.slug)
    git_identity(a)


def cmd_status(slug=None):
    if not accounts():
        print("NO_APP: no GitHub App connected")
        return 2
    a = find(slug)
    try:
        if not installation_id(a, app_jwt(a), refresh=True):
            print(f"NOT_INSTALLED: {a.slug} is not installed on any repository")
            return 2
        n = len(repos(a))
    except urllib.error.HTTPError as e:
        print(f"ERROR: GitHub returned {e.code}")
        return 1
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as e:
        print(f"ERROR: {e.__class__.__name__}")
        return 1
    print(f"CONNECTED: {a.slug}[bot], {n} repo{'' if n == 1 else 's'}")
    return 0


def cmd_check(slug=None):
    acc = find(slug)
    jwt = app_jwt(acc)
    a = api("GET", "/app", f"Bearer {jwt}")
    print(f"App: {a['slug']} (id {a['id']}), owner {a['owner']['login']}")
    print("Permissions: " + ", ".join(f"{k}={v}" for k, v in sorted(a["permissions"].items())))
    iid = installation_id(acc, jwt, refresh=True)
    if not iid:
        print("Installed: no")
        return
    inst = api("GET", f"/app/installations/{iid}", f"Bearer {jwt}")
    print(f"Installed on: {inst['account']['login']} ({inst['repository_selection']} repositories)")
    print(f"Repos: {len(repos(acc))}")


def cmd_repos(slug=None):
    a = find(slug)
    tok = token(a)
    for r in repos(a):
        print(f"{r['name']} {'private' if r['private'] else 'public'} "
              f"{'protected' if protected(r['full_name'], tok) else 'unprotected'}")


def cmd_disconnect(slug=None):
    if not accounts():
        for p in SECRETS.glob("github_app*"):  # a key without its settings file
            p.unlink()
        print("")
        cmd_unset_git()
        return
    a, left = find(slug), False
    was_on = a.slug == active().slug
    try:
        jwt = app_jwt(a)
        iid = installation_id(a, jwt, refresh=True)
        if iid:
            api("DELETE", f"/app/installations/{iid}", f"Bearer {jwt}")
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as e:  # a damaged file too: delete the key
        left = getattr(e, "code", 0) != 404  # 404: the app is already deleted on GitHub
    others = [o for o in accounts() if o.slug != a.slug]
    now = next((o for o in others if o.saved("installation_id")), others[0] if others else None)
    if now and was_on:  # before its files go, so gh and git always find an account
        turn_on(now)
    for p in (a.key, a.conf_file, a.cache):
        p.unlink(missing_ok=True)
    print(a.slug)
    if left:
        print("STILL_INSTALLED")
    if not now:
        ON.unlink(missing_ok=True)
        cmd_unset_git()
    elif was_on:
        print(f"NOW {now.slug}")


def cmd_install_gh(again=False):
    BIN.mkdir(parents=True, exist_ok=True)
    real = BIN / "gh-real"
    if again or not real.exists():
        arch = {"x86_64": "amd64", "aarch64": "arm64", "arm64": "arm64"}.get(platform.machine(), "amd64")
        rel = api("GET", "/repos/cli/cli/releases/latest")
        ver = rel["tag_name"].lstrip("v")
        url = f"https://github.com/cli/cli/releases/download/v{ver}/gh_{ver}_linux_{arch}.tar.gz"
        with urllib.request.urlopen(url, timeout=120) as r:
            data = r.read()
        with tarfile.open(fileobj=io.BytesIO(data)) as t:
            member = next(m for m in t.getmembers() if m.name.endswith("/bin/gh"))
            new = BIN / "gh-real.new"  # swapped in whole: a failed download keeps the old one, also while it runs
            new.write_bytes(t.extractfile(member).read())
        new.chmod(0o755)
        os.replace(new, real)
    wrapper = BIN / "gh"
    wrapper.write_text(WRAPPER % (SELF, real))
    wrapper.chmod(0o755)
    print(subprocess.run([str(real), "--version"], capture_output=True, text=True).stdout.split("\n")[0])


def _git(*args):
    os.makedirs(os.path.expanduser("~"), exist_ok=True)
    subprocess.run(["git", "config", "--global", *args], check=False)


def git_identity(a):
    try:
        uid = f"{bot_id(a)}+"
    except (OSError, ValueError, KeyError):  # GitHub does not answer: never keep the name of another account
        uid = ""
    _git("user.name", f"{a.slug}[bot]")
    _git("user.email", f"{uid}{a.slug}[bot]@users.noreply.github.com")
    _git("--unset-all", "credential.https://github.com.helper")
    _git("credential.https://github.com.helper", f"!{SELF}")


def cmd_setup_git():
    a = find()
    bot_id(a)
    git_identity(a)
    print(f"{a.slug}[bot]")


def cmd_unset_git():
    for k in ("user.name", "user.email", "credential.https://github.com.helper"):
        _git("--unset-all", k)
    wrapper = BIN / "gh"
    if wrapper.exists() and "hermes-github" in wrapper.read_text(errors="replace"):
        wrapper.unlink()


if __name__ == "__main__":
    cmd, arg = (sys.argv[1:] + ["", ""])[:2]
    try:
        if cmd == "manifest" and arg:
            cmd_manifest(arg)
        elif cmd == "accounts":
            cmd_accounts()
        elif cmd == "new-name" and arg:
            cmd_new_name(arg)
        elif cmd == "use" and arg:
            cmd_use(arg)
        elif cmd == "status":
            sys.exit(cmd_status(arg))
        elif cmd == "check":
            cmd_check(arg)
        elif cmd == "repos":
            cmd_repos(arg)
        elif cmd == "disconnect":
            cmd_disconnect(arg)
        elif cmd == "install-gh":
            cmd_install_gh(arg == "again")
        elif cmd == "setup-git":
            cmd_setup_git()
        elif cmd == "token":
            print(token(find()))
        elif cmd == "get":
            req = dict(l.split("=", 1) for l in sys.stdin.read().splitlines() if "=" in l)
            if req.get("host") == "github.com":
                print(f"username=x-access-token\npassword={token(find())}")
        elif cmd in ("store", "erase"):
            pass
        else:
            sys.exit(__doc__)
    except urllib.error.HTTPError as e:
        sys.exit(f"ERROR: GitHub returned {e.code}")
    except urllib.error.URLError:
        sys.exit("ERROR: GitHub does not answer")
