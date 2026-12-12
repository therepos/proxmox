#!/usr/bin/env python3
# Run by setup-hermes.sh, menu option "Google". Not run directly.
"""Gmail (and optionally Contacts) for extra Google accounts (one sign-in per person). Never prints secrets.

  hermes-google accounts                          connected account names, one per line
  hermes-google status   --account N              one line: CONNECTED <email> / NOT_CONNECTED / EXPIRED / NO_CLIENT / ERROR ...
  hermes-google auth-url --account N [--contacts] sign-in link (the browser ends on http://localhost:1/...)
  hermes-google exchange --account N              redirected address on stdin; saves the sign-in
  hermes-google remove   --account N              forget the sign-in
  hermes-google install-skill                     (re)write the gmail-accounts skill for Hermes
  hermes-google count    --account N --query Q    number of messages matching a Gmail search
  hermes-google senders  --account N [--query Q] [--max 500]   top senders (who fills the mailbox)
  hermes-google search   --account N --query Q [--max 25]      date, sender, subject per message
  hermes-google labels   --account N              label names
  hermes-google archive  --account N --query Q [--limit 500] [--yes]   take out of the inbox
  hermes-google trash    --account N --query Q [--limit 500] [--yes]   move to Trash (kept 30 days)
  hermes-google label    --account N --query Q --name L [--limit 500] [--yes]
  hermes-google rules    --account N              the person's approved sorting rules (JSON)
  hermes-google rules-set --account N             save rules (JSON on stdin) once the owner has approved them
  hermes-google organize --account N [--max 300] [--yes] [--explain]   sort inbox mail by the saved rules
  hermes-google contacts --account N [--query Q] [--max 25]           name, emails, phones per contact
  hermes-google contacts-sync --from A --to B --query Q [--pick N] [--into N|--as-new] [--yes CODE]
                    (sync, load and delete take several people: --query "A, B and C" -> one preview, one ok)
                                                  copy/merge one contact into B (tag to Company, notes added); A unchanged
  hermes-google contacts-sync-all --from A --to B [--yes CODE]      the same for every contact in A
  hermes-google contacts-load --from B --to A --query Q [--pick N] [--into N|--as-new] [--tag N|--no-tag] [--yes CODE]
                                                  copy one contact back into A, company as the [tag]; no notes; B unchanged
  hermes-google contacts-delete [--pair A,B] [--account A] --query Q [--check-in B] [--pick N] [--yes CODE]
                                                  delete one contact; --check-in (or --pair, for A) refuses unless B
                                                  holds everything; --pair without --account asks which account
  hermes-google contacts-find --account A [--account B] --query Q   masked matches in each account
  hermes-google contacts-reply --text "<owner's answer>"              answer the last contacts question
Contact commands only preview and end with a question for the owner; pass the owner's answer, word for word, to
`contacts-reply --text "..."`, which runs what it means (ok, a number, different person, no tag, an account name).
--yes CODE applies a preview only while nothing has changed.

Account "you" is the owner's own Gmail through the existing google-workspace sign-in (no second sign-in).
Without --yes, archive/trash/label/organize only report what they would change.
--contacts also asks for Contacts (read and write); Gmail is then optional. Account "you" reads contacts only.
Contacts match on email/phone, then on the name without a leading [tag]; ambiguous matches are skipped, never guessed.
The [tag] moves to Company in B; a birthday also adds B's month label (Jan..Dec) when B has those labels.
Merging only adds: new emails/phones/details, and note lines B lacks (into B's same "# section:" or a new one at the end).
Rules: {"match": "first", "sweep": false, "rules": [{"labels": ["@Bank"], "from": ["dbs.com"], "archive": false}, ...]}
  from: sender domains or addresses (subdomains match); from_has: text anywhere in the From line (from_has_all:
  every text); subject: words (subject_not: none of these words);
  category: promotions/social/updates/forums/personal. Every field given must match (any value within a field).
  archive: out of the inbox after labelling. keep: leave matching mail in the inbox, untouched.
  match "first" (default): the first matching rule decides. "all": labels of every matching rule add up until a
  rule with "stop". fallback: rules tried only when nothing else matched. any: matches everything (a deliberate
  catch-all; only when the owner asks for one). sweep: also archive inbox mail that already carries an archiving
  label. Mail no rule matches stays in the inbox.
Uses the Google app of Hermes' own google-workspace sign-in (google_client_secret.json).
"""
import base64
import concurrent.futures
import hashlib
import json
import os
import re
import secrets
import shlex
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from collections import Counter

DATA = os.environ.get("HERMES_GOOGLE_DATA", "/opt/data")
CLIENT = os.path.join(DATA, "google_client_secret.json")
ACCOUNTS = os.path.join(DATA, "google_accounts")
SKILL = os.path.join(DATA, "skills", "productivity", "gmail-accounts", "SKILL.md")
REDIRECT = "http://localhost:1"
SCOPE = "https://www.googleapis.com/auth/gmail.modify"
CONTACTS_SCOPE = "https://www.googleapis.com/auth/contacts"
EMAIL_SCOPE = "https://www.googleapis.com/auth/userinfo.email"
AUTH = "https://accounts.google.com/o/oauth2/v2/auth"
TOKEN = "https://oauth2.googleapis.com/token"
GMAIL = "https://gmail.googleapis.com/gmail/v1/users/me/"
PEOPLE = "https://people.googleapis.com/v1/"
USERINFO = "https://openidconnect.googleapis.com/v1/userinfo"
NAME = re.compile(r"^[a-z0-9_-]{1,32}$")


class Fail(Exception):
    pass


# --- storage -----------------------------------------------------------------
def _path(name, ext):
    if not NAME.match(name or ""):
        raise Fail("account names use lowercase letters, digits, - or _ (e.g. mum)")
    return os.path.join(ACCOUNTS, f"{name}.{ext}")


def _save(path, data):
    os.makedirs(ACCOUNTS, mode=0o700, exist_ok=True)
    tmp = path + ".tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump(data, f)
    os.replace(tmp, path)


def _load(path):
    try:
        with open(path) as f:
            return json.load(f)
    except FileNotFoundError:
        return None


def client():
    c = _load(CLIENT)
    if not c:
        raise Fail("NO_CLIENT")
    c = c.get("installed") or c.get("web") or c
    if not c.get("client_id") or not c.get("client_secret"):
        raise Fail("NO_CLIENT")
    return c


# --- HTTP --------------------------------------------------------------------
def _http(method, url, data=None, headers=None, form=False):
    body = None
    headers = dict(headers or {})
    if data is not None:
        if form:
            body = urllib.parse.urlencode(data).encode()
            headers["Content-Type"] = "application/x-www-form-urlencoded"
        else:
            body = json.dumps(data).encode()
            headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=body, method=method, headers=headers)
    for attempt in range(5):
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                raw = r.read()
                return json.loads(raw) if raw else {}
        except urllib.error.HTTPError as e:
            if e.code in (429, 500, 503) and attempt < 4:
                time.sleep(2 ** attempt)
                continue
            try:
                err = json.loads(e.read() or b"{}")
            except ValueError:
                err = {}
            kind = err.get("error") if isinstance(err.get("error"), str) else ""
            msg = err.get("error_description") or (err.get("error") or {})
            if isinstance(msg, dict):
                off = re.search(r"(\S+ API) has not been used in project \S+ before or it is disabled.*?(https://\S+)",
                                msg.get("message") or "")
                if off:  # the API is switched off in the owner's Google Cloud project
                    raise Fail(f"API_OFF The {off.group(1)} is switched off in your Google project. Turn it on here, "
                               f"wait a minute, then try again: {off.group(2)}")
                msg = msg.get("message") or msg.get("status") or ""
            raise Fail(f"HTTP {e.code}{' ' + kind if kind else ''}: {msg or e.reason}")
    raise Fail("Google kept refusing the request; try again later")


OWN = "you"  # the owner's Gmail: the google-workspace skill's sign-in, used as it is
OWN_TOKEN = os.path.join(DATA, "google_token.json")
GMAIL_SCOPES = (SCOPE, "https://mail.google.com/")


def _own():
    tok = _load(OWN_TOKEN)
    if not tok or not tok.get("refresh_token"):
        raise Fail("NOT_CONNECTED")
    scopes = tok.get("scopes") or tok.get("scope") or []
    scopes = scopes.split() if isinstance(scopes, str) else scopes
    if scopes and not any(x in scopes for x in GMAIL_SCOPES):
        raise Fail("your Google sign-in has no permission to change Gmail; reconnect it (Google > Connect account)")
    return tok


def access_token(name):
    if name == OWN:
        tok = _own()
        c = {"client_id": tok.get("client_id") or client()["client_id"],
             "client_secret": tok.get("client_secret") or client()["client_secret"]}
    else:
        tok = _load(_path(name, "json"))
        if not tok:
            raise Fail("NOT_CONNECTED")
        c = client()
    try:
        r = _http("POST", TOKEN, {"client_id": c["client_id"], "client_secret": c["client_secret"],
                                  "refresh_token": tok["refresh_token"], "grant_type": "refresh_token"}, form=True)
    except Fail as e:
        if "invalid_client" in str(e) or "deleted_client" in str(e):
            raise Fail("APP_DEAD")  # the Google app (OAuth client) was deleted, or its secret changed
        if any(x in str(e) for x in ("invalid_grant", "unauthorized_client")) or "expired" in str(e).lower() \
                or "revoked" in str(e).lower():
            raise Fail("EXPIRED")
        raise
    return r["access_token"]


class Gmail:
    def __init__(self, name):
        self.tok = access_token(name)

    def call(self, method, path, data=None):
        return _http(method, GMAIL + path, data, {"Authorization": f"Bearer {self.tok}"})

    def ids(self, query, limit):
        out, page = [], None
        while len(out) < limit:
            q = {"q": query, "maxResults": min(500, limit - len(out))}
            if page:
                q["pageToken"] = page
            r = self.call("GET", "messages?" + urllib.parse.urlencode(q))
            out += [m["id"] for m in r.get("messages", [])]
            page = r.get("nextPageToken")
            if not page:
                break
        return out

    def headers(self, ids, names=("From", "Subject", "Date")):
        qs = "&".join(["format=metadata"] + [f"metadataHeaders={n}" for n in names])

        def one(i):
            r = self.call("GET", f"messages/{i}?{qs}")
            h = {x["name"]: x["value"] for x in r.get("payload", {}).get("headers", [])}
            return i, h

        with concurrent.futures.ThreadPoolExecutor(8) as ex:
            return dict(ex.map(one, ids))

    def label_id(self, name, create=False):
        for lab in self.call("GET", "labels").get("labels", []):
            if lab["name"].lower() == name.lower():
                return lab["id"]
        if not create:
            raise Fail(f"no label named {name}")
        return self.call("POST", "labels", {"name": name})["id"]

    def modify(self, ids, add=(), remove=()):
        for k in range(0, len(ids), 1000):
            self.call("POST", "messages/batchModify",
                      {"ids": ids[k:k + 1000], "addLabelIds": list(add), "removeLabelIds": list(remove)})

    def trash(self, ids):
        with concurrent.futures.ThreadPoolExecutor(8) as ex:
            list(ex.map(lambda i: self.call("POST", f"messages/{i}/trash"), ids))


# --- sign-in -----------------------------------------------------------------
def _not_own(a):
    if a.account == OWN:
        raise Fail("your own Google sign-in is managed in setup-hermes.sh: Google > Connect account, then Enter")


def cmd_auth_url(a):
    _not_own(a)
    c = client()
    verifier = secrets.token_urlsafe(64)
    state = secrets.token_urlsafe(16)
    _save(_path(a.account, "pending"), {"state": state, "verifier": verifier, "at": time.time(),
                                        "contacts": bool(a.contacts)})
    scope = " ".join([SCOPE] + ([CONTACTS_SCOPE, EMAIL_SCOPE] if a.contacts else []))
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).decode().rstrip("=")
    print(AUTH + "?" + urllib.parse.urlencode({
        "client_id": c["client_id"], "redirect_uri": REDIRECT, "response_type": "code", "scope": scope,
        "access_type": "offline", "prompt": "consent select_account", "state": state,
        "code_challenge": challenge, "code_challenge_method": "S256"}))


def cmd_exchange(a):
    _not_own(a)
    pend = _load(_path(a.account, "pending"))
    if not pend:
        raise Fail("no sign-in in progress; get a new link")
    pasted = sys.stdin.read().strip()
    q = urllib.parse.parse_qs(urllib.parse.urlparse(pasted).query)
    code = (q.get("code") or [pasted if "=" not in pasted else ""])[0]
    if not code:
        raise Fail("that address has no code; copy the whole address from the browser")
    if q.get("state") and q["state"][0] != pend["state"]:
        raise Fail("that address belongs to an older link; get a new link")
    c = client()
    r = _http("POST", TOKEN, {"client_id": c["client_id"], "client_secret": c["client_secret"], "code": code,
                              "code_verifier": pend["verifier"], "redirect_uri": REDIRECT,
                              "grant_type": "authorization_code"}, form=True)
    if "refresh_token" not in r:
        raise Fail("Google gave no lasting sign-in; remove Hermes at myaccount.google.com/permissions and retry")
    granted = r.get("scope", "").split()
    contacts = CONTACTS_SCOPE in granted
    if pend.get("contacts") and not contacts:
        raise Fail("Contacts access was not ticked; sign in again and tick every box")
    if SCOPE not in granted and not contacts:
        raise Fail("Gmail access was not ticked; sign in again and tick every box")
    auth = {"Authorization": f"Bearer {r['access_token']}"}
    if SCOPE in granted:
        email = _http("GET", GMAIL + "profile", headers=auth)["emailAddress"]
    else:
        email = _http("GET", USERINFO, headers=auth).get("email", "")
    _save(_path(a.account, "json"), {"refresh_token": r["refresh_token"], "email": email,
                                     "gmail": SCOPE in granted, "contacts": contacts, "connected": int(time.time())})
    os.remove(_path(a.account, "pending"))
    print(f"CONNECTED {email}")


def cmd_status(a):
    if a.account == OWN:
        try:
            g = Gmail(OWN)
            print(f"CONNECTED {g.call('GET', 'profile').get('emailAddress', '')}")
        except Fail as e:
            print(str(e) if str(e) in STATES else f"ERROR {e}")
        return
    tok = _load(_path(a.account, "json"))
    if not tok:
        print("NOT_CONNECTED")
        return
    try:
        access_token(a.account)
        print(f"CONNECTED {tok.get('email', '')}")
    except Fail as e:
        print(str(e) if str(e) in STATES else f"ERROR {e}")


STATES = ("NOT_CONNECTED", "EXPIRED", "NO_CLIENT", "APP_DEAD")


def _names():
    out = [OWN] if os.path.exists(OWN_TOKEN) else []
    if os.path.isdir(ACCOUNTS):
        out += [f[:-5] for f in sorted(os.listdir(ACCOUNTS)) if f.endswith(".json") and NAME.match(f[:-5])]
    return out


def cmd_app_check(a):
    """One line per account: <name> CONNECTED|EXPIRED|APP_DEAD|NOT_CONNECTED|NO_CLIENT|ERROR [...]."""
    for name in _names():
        try:
            access_token(name)
            st = "CONNECTED"
        except Fail as e:
            st = str(e) if str(e) in STATES else f"ERROR {e}"
        print(f"{name} {st}")


def cmd_app_sync(a):
    """After a new Google app file: carry a changed secret into the owner's sign-in (same app, new secret)."""
    c = client()
    tok = _load(OWN_TOKEN)
    if tok and tok.get("client_id") == c["client_id"] and tok.get("client_secret") != c["client_secret"]:
        tok["client_secret"] = c["client_secret"]
        tmp = OWN_TOKEN + ".tmp"
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w") as f:
            json.dump(tok, f)
        os.replace(tmp, OWN_TOKEN)
    print("PROJECT " + c.get("project_id", ""))
    cmd_app_check(a)


def cmd_accounts(a):
    for name in _names():
        if name != OWN:
            print(name)


def cmd_remove(a):
    _not_own(a)
    for ext in ("json", "pending", "rules"):
        try:
            os.remove(_path(a.account, ext))
        except FileNotFoundError:
            pass
    print(f"REMOVED {a.account}")


# --- Gmail -------------------------------------------------------------------
def cmd_count(a):
    n = len(Gmail(a.account).ids(a.query, 100000))
    print(f"{n}{'+' if n >= 100000 else ''} messages match: {a.query}")


def cmd_senders(a):
    g = Gmail(a.account)
    ids = g.ids(a.query or "in:inbox", a.max)
    who = Counter(h.get("From", "?") for h in g.headers(ids, ("From",)).values())
    print(f"Top senders in {len(ids)} messages matching: {a.query or 'in:inbox'}")
    for sender, n in who.most_common(40):
        print(f"{n:6}  {sender}")


def cmd_search(a):
    g = Gmail(a.account)
    ids = g.ids(a.query, a.max)
    for i, h in g.headers(ids).items():
        print(f"{h.get('Date', '')[:25]:25}  {h.get('From', '')[:40]:40}  {h.get('Subject', '')[:80]}")
    print(f"({len(ids)} shown)")


def cmd_labels(a):
    for lab in sorted(Gmail(a.account).call("GET", "labels").get("labels", []), key=lambda x: x["name"]):
        print(lab["name"])


def _change(a, verb, run):
    g = Gmail(a.account)
    ids = g.ids(a.query, a.limit)
    if not ids:
        print(f"Nothing matches: {a.query}")
        return
    if not a.yes:
        print(f"Would {verb} {len(ids)} messages matching: {a.query}"
              f"{' (limit reached; run again for more)' if len(ids) >= a.limit else ''}. Examples:")
        for h in list(g.headers(ids[:5], ("From", "Subject")).values()):
            print(f"  {h.get('From', '')[:40]:40}  {h.get('Subject', '')[:70]}")
        print("Nothing changed. Run again with --yes once the owner has agreed.")
        return
    run(g, ids)
    print(f"Done: {verb} {len(ids)} messages matching: {a.query}")


def cmd_archive(a):
    _change(a, "archive", lambda g, ids: g.modify(ids, remove=["INBOX"]))


def cmd_trash(a):
    _change(a, "move to Trash", lambda g, ids: g.trash(ids))


def cmd_label(a):
    _change(a, f"label '{a.name}'", lambda g, ids: g.modify(ids, add=[g.label_id(a.name, create=True)]))


# --- rules-based sorting -------------------------------------------------------
CATEGORIES = ("promotions", "social", "updates", "forums", "personal")
LISTS = ("from", "from_has", "from_has_all", "subject", "subject_not")


def _validate(data):
    if not isinstance(data, dict) or not isinstance(data.get("rules"), list) or not data["rules"]:
        raise Fail('rules must be {"rules": [ ... ]} with at least one rule')
    mode = str(data.get("match", "first")).lower()
    if mode not in ("first", "all"):
        raise Fail('match must be "first" or "all"')
    clean = []
    for n, r in enumerate(data["rules"], 1):
        if not isinstance(r, dict):
            raise Fail(f"rule {n} is not an object")
        labels = r.get("labels", [r["label"]] if r.get("label") else [])
        labels = [str(x).strip() for x in (labels if isinstance(labels, list) else [labels]) if str(x).strip()]
        c = {k: [str(x).lower().strip() for x in r.get(k, []) if str(x).strip()] for k in LISTS}
        cat = str(r.get("category", "")).lower().strip()
        keep, anything = bool(r.get("keep")), bool(r.get("any"))
        if cat and cat not in CATEGORIES:
            raise Fail(f"rule {n}: category must be one of {', '.join(CATEGORIES)}")
        if keep == bool(labels):
            raise Fail(f"rule {n} needs labels, or \"keep\": true to leave mail in the inbox (not both)")
        if not (any(c.values()) or cat or anything):
            raise Fail(f"rule {n} matches everything; give it from, subject or category, or \"any\": true on purpose")
        clean.append({"labels": labels, **c, "category": cat, "archive": bool(r.get("archive")), "keep": keep,
                      "stop": bool(r.get("stop")), "fallback": bool(r.get("fallback")), "any": anything})
    return {"match": mode, "sweep": bool(data.get("sweep")), "rules": clean}


def _sender(frm):
    m = re.search(r"[\w.+-]+@([\w-]+\.)+[\w-]+", frm.lower())
    return m.group(0) if m else frm.lower()


def match(rule, frm, subject, gmail_labels):
    if rule["any"]:
        return True
    addr = _sender(frm)
    dom = addr.split("@", 1)[-1]
    if rule["from"] and not any(addr == f or dom == f or dom.endswith("." + f) for f in rule["from"]):
        return False
    if rule["from_has"] and not any(w in frm.lower() for w in rule["from_has"]):
        return False
    if rule["from_has_all"] and not all(w in frm.lower() for w in rule["from_has_all"]):
        return False
    if rule["subject"] and not any(w in subject.lower() for w in rule["subject"]):
        return False
    if rule["subject_not"] and any(w in subject.lower() for w in rule["subject_not"]):
        return False
    if rule["category"] and f"CATEGORY_{rule['category'].upper()}" not in gmail_labels:
        return False
    return True


def decide(rs, frm, subject, gmail_labels):
    """(labels, archive) for one message; ([], False) leaves it in the inbox untouched.
    Rules run in order. match "first": the first matching rule decides. match "all": labels of every matching rule
    add up until a rule with "stop". "keep" leaves the mail alone when it matches before any label. Rules marked
    "fallback" run only when nothing else matched, first match wins."""
    labels, archive = [], False
    for r in (x for x in rs["rules"] if not x["fallback"]):
        if not match(r, frm, subject, gmail_labels):
            continue
        if r["keep"]:
            if not labels:
                return [], False
            continue
        labels += r["labels"]
        archive = archive or r["archive"]
        if rs["match"] == "first" or r["stop"]:
            break
    if not labels:
        for r in (x for x in rs["rules"] if x["fallback"]):
            if match(r, frm, subject, gmail_labels):
                return (([], False) if r["keep"] else (list(r["labels"]), r["archive"]))
    return list(dict.fromkeys(labels)), archive


def cmd_rules(a):
    r = _load(_path(a.account, "rules"))
    print(json.dumps(r, indent=2) if r else "NO_RULES")


def cmd_rules_set(a):
    try:
        data = json.loads(sys.stdin.read())
    except ValueError as e:
        raise Fail(f"rules are not valid JSON: {e}")
    data = _validate(data)
    _save(_path(a.account, "rules"), data)
    print(f"SAVED {len(data['rules'])} rules for {a.account}")


def cmd_organize(a):
    rs = _load(_path(a.account, "rules"))
    if not rs:
        raise Fail(f"no rules saved for {a.account}; draft them from 'senders' and save with rules-set")
    rs = _validate(rs)
    names = list(dict.fromkeys(x for r in rs["rules"] for x in r["labels"]))
    g = Gmail(a.account)
    ids = g.ids("in:inbox " + " ".join(f'-label:"{n}"' for n in names), a.max)

    def meta(i):
        r = g.call("GET", f"messages/{i}?format=metadata&metadataHeaders=From&metadataHeaders=Subject")
        h = {x["name"]: x["value"] for x in r.get("payload", {}).get("headers", [])}
        return i, h.get("From", ""), h.get("Subject", ""), r.get("labelIds", [])

    with concurrent.futures.ThreadPoolExecutor(8) as ex:
        rows = list(ex.map(meta, ids))
    plan = {}  # (labels, archive) -> ids
    for i, frm, subj, labs in rows:
        labels, arch = decide(rs, frm, subj, labs)
        if a.explain:
            print(f"{', '.join(labels) + (' (archived)' if arch else '') if labels else 'stays in inbox':32}  "
                  f"{frm[:40]:40}  {subj[:60]}")
        if labels:
            plan.setdefault((tuple(labels), arch), []).append(i)
    # sweep: mail that already has an archiving label but is still in the inbox
    swept = []
    arch_labels = list(dict.fromkeys(x for r in rs["rules"] if r["archive"] for x in r["labels"]))
    if rs["sweep"] and arch_labels:
        swept = g.ids("in:inbox {" + " ".join(f'label:"{n}"' for n in arch_labels) + "}", 5000)
    sorted_n = sum(len(v) for v in plan.values())
    if not a.yes:
        print(f"Would sort {sorted_n} of {len(ids)} unsorted inbox messages for {a.account}; the rest stay in the inbox:")
        for (labs, arch), v in sorted(plan.items(), key=lambda x: -len(x[1])):
            print(f"  {len(v):5}  {', '.join(labs)}{' (archived)' if arch else ''}")
        if swept:
            print(f"  {len(swept):5}  already labelled, still in the inbox: archived")
        print("Nothing changed. Run again with --yes once the owner has agreed.")
        return
    lab_ids = {n: g.label_id(n, create=True) for n in names}
    for (labs, arch), v in plan.items():
        g.modify(v, add=[lab_ids[n] for n in labs], remove=["INBOX"] if arch else [])
    if swept:
        g.modify(swept, remove=["INBOX"])
    print(f"Gmail ({a.account}): Organised {sorted_n} new emails.")


# --- Contacts ------------------------------------------------------------------
FIELDS = "names,emailAddresses,phoneNumbers"


def _people(name, method, path, data=None):
    try:
        return _http(method, PEOPLE + path, data, {"Authorization": f"Bearer {access_token(name)}"})
    except Fail as e:
        if "HTTP 403" in str(e) and "scope" in str(e).lower():
            raise Fail(f"{name} was connected without Contacts; Connect account again and answer y to contacts")
        raise


def _row(p):
    n = (p.get("names") or [{}])[0].get("displayName", "(no name)")
    em = ", ".join(x.get("value", "") for x in p.get("emailAddresses", []))
    ph = ", ".join(x.get("value", "") for x in p.get("phoneNumbers", []))
    return f"{n[:35]:35}  {em[:45]:45}  {ph}"


def cmd_contacts(a):
    if a.query:
        _people(a.account, "GET", "people:searchContacts?" + urllib.parse.urlencode({"query": "", "readMask": FIELDS}))
        time.sleep(1)  # Google asks for a warm-up search before real ones
        r = _people(a.account, "GET", "people:searchContacts?" + urllib.parse.urlencode(
            {"query": a.query, "readMask": FIELDS, "pageSize": min(30, a.max)}))
        found = [x["person"] for x in r.get("results", [])]
        for p in found:
            print(_row(p))
        print(f"({len(found)} match: {a.query})")
        return
    r = _people(a.account, "GET", "people/me/connections?" + urllib.parse.urlencode(
        {"personFields": FIELDS, "pageSize": min(1000, a.max), "sortOrder": "FIRST_NAME_ASCENDING"}))
    for p in r.get("connections", []):
        print(_row(p))
    print(f"({len(r.get('connections', []))} shown of {r.get('totalPeople', r.get('totalItems', 0))} contacts)")


# --- Contacts: retire and backfill ---------------------------------------------
FULL = ("names,emailAddresses,phoneNumbers,biographies,addresses,birthdays,organizations,urls,nicknames,"
        "relations,events,occupations,userDefined,imClients,memberships")
MULTI = ("emailAddresses", "phoneNumbers", "addresses", "organizations", "urls", "nicknames", "relations",
         "events", "occupations", "userDefined", "imClients")
OUTPUT_ONLY = {"metadata", "formattedType", "canonicalForm", "displayName", "displayNameLastFirst",
               "unstructuredName", "formattedProtocol", "phoneticFullName"}
TAG = re.compile(r"^\s*\[[^\]]*\]\s*")
MONTHS = ("Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec")
HEAD = re.compile(r"^\s*#\s*(.+?)\s*:\s*$")


def _all(name):
    out, tok = [], None
    while True:
        q = {"personFields": FULL, "pageSize": 1000}
        if tok:
            q["pageToken"] = tok
        r = _people(name, "GET", "people/me/connections?" + urllib.parse.urlencode(q))
        out += r.get("connections", [])
        tok = r.get("nextPageToken")
        if not tok:
            return out


def _name(p):
    """Name without a leading [tag]; a contact without a name goes by its company, as Google shows it."""
    n = TAG.sub("", (p.get("names") or [{}])[0].get("displayName", "")).strip()
    return n or (p.get("organizations") or [{}])[0].get("name", "").strip()


def _tag(p):
    n = (p.get("names") or [{}])[0]
    for v in (n.get("honorificPrefix", ""), n.get("givenName", ""), n.get("displayName", "")):
        m = re.match(r"^\s*\[([^\]]+)\]", v)
        if m:
            return m.group(1).strip()
    return ""


def _with_tag(src):
    """src with its [tag] added as a Company entry (unless already there), the way B keeps the org."""
    t, orgs = _tag(src), list(src.get("organizations", []))
    if t and not any(o.get("name", "").strip().lower() == t.lower() for o in orgs):
        orgs.insert(0, {"name": t})
    return {**src, "organizations": orgs} if orgs else src


def _month_groups(name):
    r = _people(name, "GET", "contactGroups?pageSize=1000")
    return {g.get("formattedName", g.get("name")): g["resourceName"] for g in r.get("contactGroups", [])
            if g.get("formattedName", g.get("name")) in MONTHS}


def _month_label(person, groups):
    """(month name, group) when person has a birthday month whose label exists and is not set yet."""
    m = (person.get("birthdays") or [{}])[0].get("date", {}).get("month")
    if not m or MONTHS[m - 1] not in groups:
        return None
    g = groups[MONTHS[m - 1]]
    have = {x.get("contactGroupMembership", {}).get("contactGroupResourceName") for x in person.get("memberships", [])}
    return None if g in have else (MONTHS[m - 1], g)


def _email(v):
    return v.strip().lower()


def _phone(v):
    d = re.sub(r"\D", "", v)
    return d[-8:] if len(d) >= 8 else d


def _ids(p):
    return ({"e:" + _email(x.get("value", "")) for x in p.get("emailAddresses", []) if x.get("value")}
            | {"p:" + _phone(x.get("canonicalForm") or x.get("value", "")) for x in p.get("phoneNumbers", [])
               if len(_phone(x.get("value", ""))) >= 8})


def _mask(kind, v):
    if kind == "emailAddresses":
        u, _, d = v.partition("@")
        return f"{u[:1]}***@{d}"
    return "***" + re.sub(r"\D", "", v)[-4:]


def _clean(item):
    return {k: v for k, v in item.items() if k not in OUTPUT_ONLY}


def _key(field, item):
    if field == "emailAddresses":
        return _email(item.get("value", ""))
    if field == "phoneNumbers":
        return _phone(item.get("canonicalForm") or item.get("value", ""))
    if field == "organizations":
        return " ".join(item.get("name", "").split()).lower()
    return json.dumps(_clean(item), sort_keys=True).lower()


def _match(src, index, by_name):
    """Target person for src: one shared email/phone, else one same plain name. Returns (person, how) or (None, why)."""
    hits = {id(t): t for k in _ids(src) for t in index.get(k, [])}
    if len(hits) == 1:
        return next(iter(hits.values())), "email/phone"
    if len(hits) > 1:
        return None, "ambiguous: email/phone matches " + ", ".join(sorted(_name(t) for t in hits.values()))
    same = by_name.get(_name(src).lower(), [])
    if len(same) == 1:
        return same[0], "name only"
    if len(same) > 1:
        return None, f"ambiguous: {len(same)} contacts named {_name(src)}"
    return None, "new"


def _index(people):
    index, by_name = {}, {}
    for t in people:
        for k in _ids(t):
            index.setdefault(k, []).append(t)
        if _name(t):
            by_name.setdefault(_name(t).lower(), []).append(t)
    return index, by_name


def _norm(line):
    return " ".join(line.strip().lstrip("-*• ").split()).lower()


def _content(line):
    t = line.strip()
    return bool(t) and not re.fullmatch(r"[=\-_~*]{3,}", t)


def merge_notes(target, source):
    """Add source note lines missing from target: into target's same '# section:' or a new section at the end."""
    have = {_norm(x) for x in target.splitlines() if _content(x)}
    new, order, sec = {}, [], None
    for line in source.splitlines():
        m = HEAD.match(line)
        if m:
            sec = m.group(1)
            continue
        if _content(line) and _norm(line) not in have:
            have.add(_norm(line))
            if sec not in new:
                new[sec] = []
                order.append(sec)
            new[sec].append(line.rstrip())
    if not new:
        return target, []
    lines, tail, summary = target.splitlines(), [], []
    for sec in order:
        at = None
        if sec is not None:
            for i, x in enumerate(lines):
                m = HEAD.match(x)
                if m and m.group(1).lower() == sec.lower():
                    end = next((j for j in range(i + 1, len(lines)) if HEAD.match(lines[j]) or
                                (lines[j].strip() and not _content(lines[j]))), len(lines))
                    at = max([j for j in range(i, end) if lines[j].strip()]) + 1
                    break
        if at is None:
            tail.append((sec, new[sec]))
            summary.append(f"new section {sec or '(no heading)'}: {len(new[sec])} line(s)")
        else:
            lines[at:at] = new[sec]
            summary.append(f"# {sec}: {len(new[sec])} line(s)")
    for sec, add in tail:
        if lines and lines[-1].strip() and _content(lines[-1]):
            lines.append("-----")
        lines += ([f"# {sec}:"] if sec else []) + add
    return "\n".join(lines), summary


def _plan(src, tgt):
    """Body and field list to create (tgt None) or update tgt with what src adds; plus human-readable changes."""
    changes, body, fields = [], {}, []
    src = _with_tag(src)
    if tgt is None:
        raw = (src.get("names") or [{}])[0]
        n = _clean(raw)
        if TAG.match(n.get("honorificPrefix", "")):
            n.pop("honorificPrefix")
        for k in ("givenName", "familyName"):
            if k in n:
                n[k] = TAG.sub("", n[k]).strip()
        if not (n.get("givenName") or n.get("familyName")):  # name kept only as free text, e.g. "Singapore Police"
            n["unstructuredName"] = TAG.sub("", raw.get("unstructuredName") or raw.get("displayName", "")).strip()
        body["names"] = [n] if any(n.values()) else []
        for f in MULTI + ("birthdays", "biographies"):
            if src.get(f):
                body[f] = [_clean(x) for x in src[f]][:1 if f in ("birthdays", "biographies") else None]
        for f in ("emailAddresses", "phoneNumbers"):
            changes += ["+ " + _mask(f, x.get("value", "")) for x in src.get(f, [])]
        if body.get("organizations"):
            changes.append("+ company " + ", ".join(o.get("name", "") for o in body["organizations"]))
        extra = [f for f in body if f not in ("names", "emailAddresses", "phoneNumbers", "biographies", "organizations")]
        if extra:
            changes.append("+ " + ", ".join(extra))
        if src.get("biographies"):
            changes.append(f"+ notes ({len(src['biographies'][0].get('value', '').splitlines())} lines)")
        return body, list(body), changes
    for f in MULTI:
        have = {_key(f, x) for x in tgt.get(f, [])}
        add = [_clean(x) for x in src.get(f, []) if _key(f, x) not in have and _key(f, x)]
        add = list({_key(f, x): x for x in add}.values())
        if add:
            body[f] = tgt.get(f, []) + add
            fields.append(f)
            changes += ["+ " + (_mask(f, x.get("value", "")) if f in ("emailAddresses", "phoneNumbers") else
                                "company " + x.get("name", "") if f == "organizations" else f) for x in add]
    if src.get("birthdays") and not tgt.get("birthdays"):
        body["birthdays"], _ = [_clean(src["birthdays"][0])], fields.append("birthdays")
        changes.append("+ birthday")
    sn = (src.get("biographies") or [{}])[0].get("value", "")
    if sn.strip():
        old = tgt.get("biographies") or []
        tn = (old or [{}])[0].get("value", "")
        merged, summary = merge_notes(tn, sn) if tn.strip() else (sn, [f"copied ({len(sn.splitlines())} lines)"])
        if summary:
            body["biographies"] = [{**(_clean(old[0]) if old else {"contentType": "TEXT_PLAIN"}), "value": merged}]
            fields.append("biographies")
            changes += ["+ notes " + x for x in summary]
    if fields:
        body["etag"] = tgt["etag"]
    return body, fields, changes


def _label_change(src, tgt, groups):
    """Month label the B record would need once src's birthday is in: preview text and group, or None."""
    after = tgt if tgt and tgt.get("birthdays") else {**(tgt or {}), "birthdays": src.get("birthdays", [])}
    return _month_label(after, groups)


def _apply(to, tgt, body, fields, groups):
    if not fields:
        after = tgt
    elif tgt is None:
        after = _people(to, "POST", "people:createContact?personFields=" + FULL, body)
    else:
        after = _people(to, "PATCH", f"{tgt['resourceName']}:updateContact?" + urllib.parse.urlencode(
            {"updatePersonFields": ",".join(fields), "personFields": FULL}), body)
    lab = _month_label(after, groups)
    if lab:
        _people(to, "POST", f"{lab[1]}/members:modify", {"resourceNamesToAdd": [after["resourceName"]]})
    return after


def _verify(src, after):
    """True when after holds every email, phone and note line of src."""
    missing = _ids(src) - _ids(after)
    note = (after.get("biographies") or [{}])[0].get("value", "")
    have = {_norm(x) for x in note.splitlines() if _content(x)}
    want = {_norm(x) for x in (src.get("biographies") or [{}])[0].get("value", "").splitlines()
            if _content(x) and not HEAD.match(x)}
    named = bool((after.get("names") or [{}])[0].get("displayName")) or not _name(src)
    return not missing and want <= have and named


def _brief(p):
    """One masked line describing a contact, for previews and choices."""
    d = [(p.get("names") or [{}])[0].get("displayName", "") or _name(p) or "(no name)"]
    orgs = [o.get("name", "") for o in p.get("organizations", []) if o.get("name")]
    d += ["company " + ", ".join(orgs)] if orgs else []
    d += [_mask("phoneNumbers", x.get("value", "")) for x in p.get("phoneNumbers", [])]
    d += [_mask("emailAddresses", x.get("value", "")) for x in p.get("emailAddresses", [])]
    b = (p.get("birthdays") or [{}])[0].get("date")
    d += [f"birthday {b.get('day', '?')}/{b.get('month', '?')}"] if b else []
    n = (p.get("biographies") or [{}])[0].get("value", "").strip()
    d += [f"notes {len(n.splitlines())} lines"] if n else []
    return " | ".join(d)


def _code(state):
    return hashlib.sha256(json.dumps(state, sort_keys=True, default=str).encode()).hexdigest()[:6]


FLAGS = (("--pair", "pair"), ("--account", "account"), ("--from", "source"), ("--to", "target"), ("--check-in", "check_in"),
         ("--query", "query"), ("--pick", "pick"), ("--into", "into"), ("--as-new", "as_new"), ("--tag", "tag"),
         ("--no-tag", "no_tag"))
EXCLUSIVE = ({"--into", "--as-new"}, {"--tag", "--no-tag"})


BATCH = {}  # set while one person of a several-people request runs: questions are collected, not asked


def _again(a, *extra):
    """The exact command the agent runs next: this one plus `extra` (which replaces the same or a rival option)."""
    if BATCH:
        return " ".join(extra)  # the batch turns this into a per-person decision
    drop = set(extra)
    for group in EXCLUSIVE:
        if group & drop:
            drop |= group
    out = [a.cmd]
    for flag, attr in FLAGS:
        v = getattr(a, attr, None)
        if flag in drop or v in (None, False, ""):
            continue
        out += [flag] if v is True else [flag, str(v)]
    return " ".join(shlex.quote(x) for x in out) + "".join(" " + x for x in extra)


PENDING = os.path.join(ACCOUNTS, "contacts.question")  # not *.json: that would list it as an account
APPLIED = "\x1e"  # marks where an approved preview ends and the result begins
OK_WORDS = {"ok", "okay", "k", "yes", "y", "yep", "yeah", "sure", "go", "go ahead", "proceed", "confirm", "do it"}
NO_WORDS = {"no", "n", "nope", "stop", "cancel", "wait", "hold", "hold off", "don't", "dont", "abort", "never mind"}


def _ask(question, options):
    """End with a question for the owner; contacts-reply maps the answer to one of `options` (key -> command)."""
    if BATCH:
        BATCH["ask"] = (question, options)
        return
    print(question)
    _save(PENDING, {"options": options, "at": time.time()})


def _done(text):
    print(text)
    if BATCH:
        return
    if os.path.exists(PENDING):
        os.remove(PENDING)


def cmd_contacts_reply(a):
    """Apply the owner's answer to the last contacts question: ok, a number, different person, no tag, an account."""
    q = _load(PENDING) if os.path.exists(PENDING) else None
    if not q or time.time() - q.get("at", 0) > 3600:
        return _done("No contacts question is waiting for an answer; nothing changed.")
    opts = q["options"]
    t = " ".join(re.sub(r"[^\w\s]", " ", a.text.lower()).split())
    pick = None
    if t.replace(" ", "") == "notag" and "no tag" in opts:
        pick = opts["no tag"]
    elif t in NO_WORDS or t.startswith(("no ", "stop", "cancel", "wait", "don")):
        return _done("OK, nothing changed.")
    elif t in OK_WORDS and "ok" in opts:
        pick = opts["ok"]
    elif re.fullmatch(r"(no|number|option|#)?\s*(\d+)", t) and (t.split()[-1] in opts or "#" in opts):
        n = t.split()[-1]
        pick = opts.get(n) or opts["#"].replace("{n}", n)
    elif ("different" in t or "new person" in t or t in ("new", "none", "none of them")) and "different" in opts:
        pick = opts["different"]
    elif t in opts and t not in ("#",):
        pick = opts[t]
    if pick is None:
        print("Sorry, I didn't get that; nothing changed. Reply with one of: "
              + ", ".join(sorted("a number" if k == "#" else k for k in opts)) + ".")
        return None
    os.remove(PENDING)
    if "--yes" not in pick and "--codes" not in pick:
        return main(shlex.split(pick))
    import contextlib
    import io
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf):
        rc = main(shlex.split(pick))
    out = buf.getvalue()
    print(out.split(APPLIED, 1)[1] if APPLIED in out else out, end="")  # the owner already saw the preview
    return rc


def _confirm(a, code, what):
    """Stop at the preview, or check the code the owner approved still matches what would happen now."""
    if a.yes is None:
        _ask("Nothing has changed yet. OK to go ahead?", {"ok": _again(a, "--yes", code)})
        return False
    if a.yes != code:
        print("This changed since the last preview, so nothing was done. Above is the up-to-date version.")
        _ask("OK to go ahead?", {"ok": _again(a, "--yes", code)})
        return False
    print(APPLIED, end="")
    return True


def _source(a, name):
    """The one contact in account `name` that --query (and --pick) points at; prints choices and returns None."""
    q = a.query.strip().lower()
    digits = re.sub(r"\D", "", q)
    hits = [p for p in _all(name) if q in _name(p).lower() or
            q in (p.get("names") or [{}])[0].get("displayName", "").lower() or
            any(q == _email(x.get("value", "")) for x in p.get("emailAddresses", [])) or
            (len(digits) >= 8 and any(_phone(x.get("value", "")) == digits[-8:] for x in p.get("phoneNumbers", [])))]
    hits.sort(key=lambda p: (_name(p).lower(), p["resourceName"]))
    exact = [p for p in hits if _name(p).lower() == q]
    if len(exact) == 1 and not a.pick:
        return exact[0]
    if not hits:
        return _done(f"No contact in {name} matches \"{a.query}\". How is the name saved, or what is the phone number?")
    if a.pick:
        if not 1 <= a.pick <= len(hits):
            raise Fail(f"--pick must be 1 to {len(hits)}")
        return hits[a.pick - 1]
    if len(hits) == 1:
        return hits[0]
    print(f"{len(hits)} contacts in {name} match '{a.query}':")
    for i, p in enumerate(hits[:30], 1):
        print(f"  {i}. {_brief(p)}")
    _ask("Which one do you mean? Reply with the number.", {"#": _again(a, "--pick", "{n}")})
    return None


def _candidates(src, tgt_all):
    """Possible same-person records in the other account: shared email/phone first, then same plain name."""
    index, by_name = _index(tgt_all)
    by_ids = sorted({id(t): t for k in _ids(src) for t in index.get(k, [])}.values(), key=lambda t: t["resourceName"])
    named = [t for t in sorted(by_name.get(_name(src).lower(), []), key=lambda t: t["resourceName"]) if t not in by_ids]
    return by_ids, by_ids + named


def _target(a, src, tgt_all):
    """(record to merge into or None, how), or prints the owner's choice and returns (False, '')."""
    by_ids, cands = _candidates(src, tgt_all)
    if a.as_new:
        return None, "as a new contact"
    if a.into:
        if not 1 <= a.into <= len(cands):
            raise Fail(f"--into must be 1 to {len(cands)}" if cands else "there is nothing to merge into; use --as-new")
        return cands[a.into - 1], "chosen by the owner"
    if len(by_ids) == 1:
        return by_ids[0], "same email/phone"
    if not cands:
        return None, "new"
    print(f"From {a.source}: {_brief(src)}")
    print(f"{a.target} has {len(cands)} contact(s) that might be the same person:")
    for i, t in enumerate(cands, 1):
        print(f"  {i}. {_brief(t)}" + ("  (same email/phone)" if t in by_ids else "  (same name only)"))
    _ask("Is it the same person as one of these? Reply with the number, or \"different person\".",
         {"#": _again(a, "--into", "{n}"), "different": _again(a, "--as-new")})
    return False, ""


def cmd_contacts_sync(a):
    """One person from A into B (merge or create); A unchanged."""
    src = _source(a, a.source)
    if src is None:
        return
    tgt, how = _target(a, src, _all(a.target))
    if tgt is False:
        return
    groups = _month_groups(a.target)
    body, fields, changes = _plan(src, tgt)
    lab = _label_change(src, tgt, groups)
    changes += [f"+ label {lab[0]}"] if lab else []
    print(f"Sync from {a.source}: {_brief(src)}")
    print(f"  {a.target}: merge into {_brief(tgt)} ({how})" if tgt else f'  {a.target}: create "{_name(src)}" ({how})')
    print("".join(f"    {c}\n" for c in changes) or "    nothing new to add\n", end="")
    print(f"  {a.source}: unchanged")
    if not fields and not lab:
        _done(f"{_name(src)} is already complete in {a.target}; nothing to do.")
        return
    code = _code([src["resourceName"], src.get("etag"), tgt and tgt["resourceName"], tgt and tgt.get("etag"), fields, lab])
    if not _confirm(a, code, "sync"):
        return
    after = _apply(a.target, tgt, body, fields, groups)
    if not _verify(src, after):
        raise Fail(f"{a.target} did not keep everything; check it with find")
    _done(f"Done: {_name(src)} synced to {a.target}; {a.source} unchanged.")


LOAD = ("phoneNumbers", "emailAddresses", "addresses")


def _plan_load(src, tgt, tag):
    """Body and fields to put src (from the full account) into the daily account: name with [tag], phones, emails,
    addresses, birthday. Notes and companies stay behind; an existing record only gains what it lacks."""
    changes, body, fields = [], {}, []
    if tgt is None:
        raw = (src.get("names") or [{}])[0]
        n = {k: TAG.sub("", raw[k]).strip() for k in ("givenName", "middleName", "familyName", "honorificSuffix")
             if raw.get(k)}
        if not (n.get("givenName") or n.get("familyName")):
            n["unstructuredName"] = _name(src)
        if tag:
            n["honorificPrefix"] = f"[{tag}]"
        body["names"] = [n]
        changes.append(f'+ name "{("[" + tag + "] ") if tag else ""}{_name(src)}"')
        for f in LOAD:
            if src.get(f):
                body[f] = [_clean(x) for x in src[f]]
                changes += ["+ " + (_mask(f, x.get("value", "")) if f != "addresses" else "address") for x in src[f]]
        if src.get("birthdays"):
            body["birthdays"] = [_clean(src["birthdays"][0])]
            changes.append("+ birthday")
        return body, list(body), changes
    for f in LOAD:
        have = {_key(f, x) for x in tgt.get(f, [])}
        add = list({_key(f, x): _clean(x) for x in src.get(f, []) if _key(f, x) and _key(f, x) not in have}.values())
        if add:
            body[f] = tgt.get(f, []) + add
            fields.append(f)
            changes += ["+ " + (_mask(f, x.get("value", "")) if f != "addresses" else "address") for x in add]
    if src.get("birthdays") and not tgt.get("birthdays"):
        body["birthdays"] = [_clean(src["birthdays"][0])]
        fields.append("birthdays")
        changes.append("+ birthday")
    if fields:
        body["etag"] = tgt["etag"]
    return body, fields, changes


def cmd_contacts_load(a):
    """One person from the full account A into the daily account B, name tagged from A's company; A unchanged."""
    src = _source(a, a.source)
    if src is None:
        return
    tgt, how = _target(a, src, _all(a.target))
    if tgt is False:
        return
    tag = ""
    if tgt is None and not a.no_tag:
        orgs = list(dict.fromkeys(o.get("name", "").strip() for o in src.get("organizations", []) if o.get("name")))
        if a.tag:
            if not 1 <= a.tag <= len(orgs):
                raise Fail(f"--tag must be 1 to {len(orgs)}" if orgs else "there is no company to tag with; use --no-tag")
            tag = orgs[a.tag - 1]
        elif len(orgs) == 1:
            tag = orgs[0]
        elif orgs:
            print(f"{_brief(src)}")
            print("has more than one company. Which one goes in the name tag?")
            for i, o in enumerate(orgs, 1):
                print(f"  {i}. [{o}] {_name(src)}")
            _ask("Reply with the number, or \"no tag\".", {"#": _again(a, "--tag", "{n}"), "no tag": _again(a, "--no-tag")})
            return
    body, fields, changes = _plan_load(src, tgt, tag)
    print(f"Load from {a.source}: {_brief(src)}")
    print(f"  {a.target}: add to {_brief(tgt)} ({how})" if tgt else f"  {a.target}: create ({how})")
    print("".join(f"    {c}\n" for c in changes) or "    nothing new to add\n", end="")
    print(f"  {a.source}: unchanged (notes stay there)")
    if not fields:
        _done(f"{_name(src)} is already in {a.target} with every phone and email; nothing to do.")
        return
    code = _code([src["resourceName"], src.get("etag"), tgt and tgt["resourceName"], tgt and tgt.get("etag"), fields, tag])
    if not _confirm(a, code, "load"):
        return
    after = _apply(a.target, tgt, body, fields, {})
    if _ids(src) - _ids(after) or not (after.get("names") or [{}])[0].get("displayName"):
        raise Fail(f"{a.target} did not keep every phone and email; check it with find")
    _done(f"Done: {_name(src)} loaded into {a.target}; {a.source} unchanged.")


def cmd_contacts_delete(a):
    pair = [x.strip() for x in (a.pair or "").split(",") if x.strip()]
    if pair and len(pair) != 2:
        raise Fail("--pair needs two accounts: daily,full")
    if not a.account:
        if not pair:
            raise Fail("say which account: --account, or --pair daily,full to ask the owner")
        _ask(f"Delete \"{a.query}\" from {pair[0]} or {pair[1]}?", {x: _again(a, "--account", x) for x in pair})
        return
    if pair and a.account == pair[0] and not a.check_in:
        a.check_in = pair[1]  # the daily account only lets go of people the full one already holds
    p = _source(a, a.account)
    if p is None:
        return
    safe = ""
    if a.check_in:
        by_ids, cands = _candidates(p, _all(a.check_in))
        twin = by_ids[0] if len(by_ids) == 1 else (cands[0] if not by_ids and len(cands) == 1 else None)
        if twin is None:
            why = "is not there" if not cands else "can't be matched to one contact there"
            print(f"Not deleted: {_brief(p)} {why} in {a.check_in}.")
            sync = "contacts-sync --from {} --to {} --query {}".format(
                shlex.quote(a.account), shlex.quote(a.check_in),
                shlex.quote((p.get("names") or [{}])[0].get("displayName", "") or _name(p)))
            _ask(f"Sync it to {a.check_in} first? Reply ok to see what would be synced (then delete it again).", {"ok": sync})
            return
        _, fields, changes = _plan(p, twin)
        if fields:
            print(f"Not deleted: {a.check_in} is still missing some of {_brief(p)}:")
            print("".join(f"    {c}\n" for c in changes), end="")
            sync = "contacts-sync --from {} --to {} --query {}".format(
                shlex.quote(a.account), shlex.quote(a.check_in),
                shlex.quote((p.get("names") or [{}])[0].get("displayName", "") or _name(p)))
            _ask(f"Sync it to {a.check_in} first? Reply ok to see what would be synced (then delete it again).", {"ok": sync})
            return
        safe = f"  {a.check_in} keeps everything: {_brief(twin)}"
    print(f"Delete from {a.account}: {_brief(p)}")
    if safe:
        print(safe)
    if _confirm(a, _code([p["resourceName"], p.get("etag"), "delete", a.check_in]), "delete"):
        _people(a.account, "DELETE", f"{p['resourceName']}:deleteContact")
        _done(f"Done: deleted {_name(p)} from {a.account}.")


DECIDE = {"--pick": ("pick", int), "--into": ("into", int), "--as-new": ("as_new", None), "--tag": ("tag", int),
          "--no-tag": ("no_tag", None), "--account": ("account", str)}


def _person(a, i, q):
    """Arguments for person i of a several-people request, with the owner's earlier decisions for them."""
    import copy
    b = copy.copy(a)
    b.query, b.yes = q, None
    for d in a.decide or []:
        n, _, extra = d.partition("=")
        if n != str(i):
            continue
        t = shlex.split(extra)
        while t:
            flag = t.pop(0)
            attr, kind = DECIDE[flag]
            setattr(b, attr, True if kind is None else kind(t.pop(0)))
    return b


def _batch(a, fn):
    """Several people in one request: settle each one's questions first, then one preview and one ok for all."""
    import contextlib
    import io
    base = [a.cmd] + [x for flag, attr in FLAGS if flag not in ("--query", "--yes") and getattr(a, attr, None) not in
                      (None, False, "") for x in ([flag] if getattr(a, attr) is True else [flag, str(getattr(a, attr))])]
    for q in a.query:
        base += ["--query", q]
    for d in a.decide or []:
        base += ["--decide", d]
    cmd = " ".join(shlex.quote(x) for x in base)
    pair = [x.strip() for x in (getattr(a, "pair", None) or "").split(",") if x.strip()]
    if a.cmd == "contacts-delete" and not a.account and len(pair) == 2:  # one account question for everyone
        names = ", ".join(a.query[:-1]) + " and " + a.query[-1]
        return _ask(f"Delete {names} from {pair[0]} or {pair[1]}?", {x: f"{cmd} --account {shlex.quote(x)}" for x in pair})
    codes = dict(x.split("=", 1) for x in (a.codes or "").split(",") if "=" in x)
    previews, ready, outs = [], {}, []
    for i, q in enumerate(a.query, 1):
        b = _person(a, i, q)
        if codes:
            if str(i) not in codes:
                continue
            b.yes = codes[str(i)]
        BATCH.clear()
        BATCH["on"] = True
        buf = io.StringIO()
        try:
            with contextlib.redirect_stdout(buf):
                fn(b)
        finally:
            ask = BATCH.pop("ask", None)
            BATCH.clear()
        text = buf.getvalue()
        if codes:
            out = text.split(APPLIED, 1)[1] if APPLIED in text else (
                text.strip() + f"\n(Nothing was done for {q}: it changed since the preview. Ask for it again.)\n")
            outs.append(out)
            continue
        if ask and set(ask[1]) == {"ok"} and "--yes" in ask[1]["ok"]:
            ready[i] = ask[1]["ok"].split("--yes", 1)[1].strip()
            previews.append(text)
        elif ask and set(ask[1]) == {"ok"}:  # a refused delete offering a sync: show why, leave this one out
            previews.append(text + f"(Left out: {ask[0].split('?')[0]}.)\n")
        elif ask:  # this person needs the owner's decision before anything else
            print(text, end="")
            _ask(ask[0], {k: cmd + " --decide " + shlex.quote(f"{i}={v}") for k, v in ask[1].items()})
            return
        else:
            previews.append(text)
    if codes:
        print(APPLIED + "".join(outs), end="")
        return
    print("".join(previews), end="")
    if not ready:
        return _done("Nothing to do for any of them.")
    names = ", ".join(a.query[i - 1] for i in ready)
    _ask(f"Nothing has changed yet. OK to go ahead with all {len(ready)} ({names})?" if len(ready) > 1 else
         "Nothing has changed yet. OK to go ahead?",
         {"ok": cmd + " --codes " + shlex.quote(",".join(f"{i}={c}" for i, c in ready.items()))})


def cmd_contacts_find(a):
    for name in a.account:
        q = a.query.strip().lower()
        digits = re.sub(r"\D", "", q)
        hits = sorted((p for p in _all(name) if q in _name(p).lower() or
                       q in (p.get("names") or [{}])[0].get("displayName", "").lower() or
                       any(q in _email(x.get("value", "")) for x in p.get("emailAddresses", [])) or
                       (len(digits) >= 4 and any(re.sub(r"\D", "", x.get("value", "")).endswith(digits)
                                                 for x in p.get("phoneNumbers", [])))),
                      key=lambda p: _name(p).lower())
        print(f"{name}: " + ("no match" if not hits else f"{len(hits)} match"))
        for p in hits[:30]:
            print(f"  {_brief(p)}")


def cmd_contacts_sync_all(a):
    src_all, tgt_all = _all(a.source), _all(a.target)
    index, by_name = _index(tgt_all)
    groups = _month_groups(a.target)
    plan, skipped = [], []
    for src in src_all:
        if not _name(src) and not _ids(src):
            continue
        tgt, how = _match(src, index, by_name)
        if how.startswith("ambiguous"):
            skipped.append(src)
            continue
        body, fields, changes = _plan(src, tgt)
        lab = _label_change(src, tgt, groups)
        if how == "name only" and (fields or lab):  # same name, no shared email/phone: maybe someone else
            skipped.append(src)
            continue
        if fields or lab:
            plan.append((src, tgt, how, body, fields, changes + ([f"+ label {lab[0]}"] if lab else [])))
    for src, tgt, how, _, _, changes in plan:
        print(f"{_brief(src)}")
        print(f"  {a.target}: " + (f"merge into {_brief(tgt)}" if tgt else f'create "{_name(src)}"'))
        print("".join(f"    {c}\n" for c in changes), end="")
    creates = sum(1 for x in plan if x[1] is None)
    print(f"{a.source} -> {a.target}: {creates} to create, {len(plan) - creates} to add details to, "
          f"{len(skipped)} need the owner, {len(src_all) - len(plan) - len(skipped)} already complete. "
          f"Nothing is deleted from {a.source}.")
    if skipped:
        print(f"These need your decision (same name in {a.target}, nothing else matches):")
        for i, src in enumerate(skipped, 1):
            print(f"  {i}. {_brief(src)}")
    decide = {str(i): "contacts-sync --from {} --to {} --query {}".format(
        shlex.quote(a.source), shlex.quote(a.target),
        shlex.quote((src.get("names") or [{}])[0].get("displayName", "") or _name(src))) for i, src in enumerate(skipped, 1)}
    if not plan:
        if skipped:
            _ask("Nothing else to copy. Reply with a number to decide that person, or \"stop\".", decide)
        else:
            _done("Nothing to copy; secondary already has everyone.".replace("secondary", a.target))
        return
    code = _code([[s["resourceName"], s.get("etag"), t and t["resourceName"], t and t.get("etag"), f]
                  for s, t, _, _, f, _ in plan])
    if a.yes is None:
        _ask("Nothing has changed yet. OK to go ahead?" + (" (Reply with a number instead to decide one of the "
             "people above first.)" if skipped else ""), {"ok": _again(a, "--yes", code), **decide})
        return
    _confirm(a, code, "backfill")
    done = 0
    for src, tgt, how, body, fields, _ in plan:
        after = _apply(a.target, tgt, body, fields, groups)
        if not _verify(src, after):
            raise Fail(f"{_name(src)} did not save completely; stopped after {done} of {len(plan)}")
        done += 1
        time.sleep(1)  # People API: keep writes under the per-minute limit
    _done(f"Done: synced {done} contacts into {a.target}.")


# --- skill for Hermes ----------------------------------------------------------
SKILL_TEXT = """---
name: gmail-accounts
description: Sort and tidy Gmail by saved rules, for the owner (account "you") and for people the owner has connected (for example mum). Use for any request about Gmail sorting rules or labels, or about someone else's Gmail; reading the owner's mail and Calendar stay with google-workspace.
---

# Gmail sorting rules, and other people's accounts

Account `you` is the owner's own Gmail, through the sign-in google-workspace already has. Changing the owner's sorting
(e.g. "file shopee under @Receipts") means editing `you`'s rules: show `rules --account you`, propose the change,
save the whole updated list with `rules-set` only after the owner agrees, then run `organize --account you` (dry run).
If `/opt/data/scripts/outlook_auto_organize.py` exists, it sorts the owner's Outlook with these same `you` rules (Outlook's
"Other" tab counts as promotions), so one `rules-set` changes both mailboxes; its dry run is `--dry-run`.

Connected people: `python /opt/data/bin/hermes-google accounts`. If the person is not listed, tell the owner to run
setup-hermes.sh and choose Google > Connect account with that person's short name; they sign in themselves.

Every command takes `--account <name>` and a Gmail search (`--query`), the same syntax as the Gmail search box:
`category:promotions older_than:1y`, `from:shop.com`, `is:unread older_than:2y`, `larger:10M`, `has:attachment`.

- Who fills the inbox: `python /opt/data/bin/hermes-google senders --account mum --query "in:inbox" --max 500`
- How many match: `python /opt/data/bin/hermes-google count --account mum --query "category:promotions older_than:1y"`
- Look first: `python /opt/data/bin/hermes-google search --account mum --query "..." --max 25`
- Tidy: `archive` (out of the inbox, still searchable), `label --name <Label>`, `trash` (Trash keeps mail 30 days).

Rules:
1. Never change mail without the owner's yes for that exact search. Run the command without `--yes` first: it only
   reports the count and examples. Show those, ask, and only then repeat it with `--yes`. The one standing yes is a
   scheduled `organize --yes` with rules the owner approved (below).
2. Prefer archive over trash. Never trash anything from people (family, banks, government, doctors, receipts) unless
   asked by name.
3. Work in batches (`--limit 500`, the default) and report what changed after each one.
4. Nothing here deletes permanently; mail in Trash comes back with "Move to inbox" for 30 days.

Contacts: accounts connected with contacts (the menu asks) can be read with
`python /opt/data/bin/hermes-google contacts --account <name> [--query "tan"] [--max 25]`; `you` reads contacts only.
Moving contacts between two connected accounts: `contacts-sync`, `contacts-sync-all`, `contacts-load`,
`contacts-delete`, `contacts-find` (see `--help`). Send the owner their output exactly; pass the owner's answer to
`contacts-reply --text "..."` and send its output exactly.

Declutter recipe: run `senders` on the inbox, group the top senders into newsletters, shops, social and people,
propose one search per group with its count, and apply only the groups the owner approves.

Quota and frequency (Gmail API, per user per project: 6,000 units/min; `messages.list` 5, `messages.get` metadata 20,
`batchModify` 50; each connected person has their own per-user budget, the 1.2M/min project budget is shared):
- `organize` costs ~5 units with nothing new and ~20 per unsorted message, so 30-minute runs are safe. Only a backlog of
  roughly 300 unsorted messages (`--max` default) can hit the per-minute limit, e.g. a newly connected account's first run.
- Google answers that limit with HTTP 403 "Quota exceeded ... Units per minute per user", NOT 429, and `_http` in
  hermes-google only retries 429/500/503 — so a big backlog run fails outright. For bulk reads, pace requests
  (sequential, ~0.25 s apart) and sleep ~30 s on a 403 quota message before retrying.
- The organize cron jobs are script + agent prompt (not `no_agent`): every run also spends one LLM turn to say
  `[SILENT]`. Mention that when the owner asks about cost or frequency; check `no_agent` in the job list, don't assume.

Reviewing whether mail is categorised well ("check my labels", "revisit categories"): follow
`references/categorisation-audit.md` — dump every message's metadata, replay the saved rules to split stale labels from
rule-design problems, then propose lettered rule changes and wait for the owner's pick before any `rules-set`.

## Daily sorting into labels (like the owner's own organizer)

1. Draft rules from `senders` (inbox, `--max 1000`): one rule per group, e.g. banks -> `@Bank`, shops -> `@Shopping`
   with `"archive": true`, Gmail's promotions -> `{"label": "@Promos", "category": "promotions", "archive": true}`.
   Format and matching: `python /opt/data/bin/hermes-google --help` (labels add up with "match": "all"; "keep",
   "fallback", "any" and "sweep" exist for the owner's own style). Keep mail from people, doctors, banks,
   insurers and government in the inbox (no archive) unless the owner says otherwise. There is no catch-all: mail
   no rule matches stays in the inbox.
2. Show the rules in plain words and ask. Save only what the owner approves:
   `python /opt/data/bin/hermes-google rules-set --account mum <<'EOF'` ... `EOF`
3. Dry run: `python /opt/data/bin/hermes-google organize --account mum` and show the counts (`--explain` lists each
   message and where it would go). Ask again.
4. Run it with `--yes`, then offer a daily scheduled job that runs exactly
   `python /opt/data/bin/hermes-google organize --account mum --yes` and reports its one-line result.
   Saved rules are the owner's standing yes for that command only; any new or changed rule needs asking again.
"""


CONTACTS_SKILL = os.path.join(DATA, "skills", "productivity", "google-contacts")
CONTACTS_SKILL_TEXT = r"""---
name: google-contacts
description: Use when the owner manages Google Contacts. Daily vs full list.
---

# Google Contacts (daily account and full list)

- **primary** = the owner's daily account (synced to the phone, kept short).
- **secondary** = everyone the owner has ever met, with notes. Not synced to the phone.
- Both are hermes-google sign-ins with contacts (setup-hermes.sh > Google > Connect account, answer y to contacts).
- Four commands: **sync** (primary -> secondary), **load** (secondary -> primary), **delete**, **find**.
  To retire someone the owner says "sync X", then "delete X from primary".

The tool does everything, including understanding the owner's answers. You only run commands and pass text along.
Never write your own code or call Google directly for contacts.

## Every turn, two steps

1. Run ONE command: a new request -> the table below; the owner answering your last contacts message ->
   `python /opt/data/bin/hermes-google contacts-reply --text "<their message, word for word>"`.
2. Your reply = everything the command printed, copied in full. Nothing before it, nothing after it.
   Never describe the output ("The output ends with a question..."), never summarise it, never ask your own question.

## Example

Owner: sync ann tan
You run: `python /opt/data/bin/hermes-google contacts-sync --from primary --to secondary --query "ann tan"`
It prints:
```
Sync from primary: [ACME] Ann Tan | ***1234
  secondary: merge into Ann Tan | company ACME (same email/phone)
    + ***1234
  primary: unchanged
Nothing has changed yet. OK to go ahead?
```
You reply with exactly those 5 lines.
Owner: ok
You run: `python /opt/data/bin/hermes-google contacts-reply --text "ok"`
It prints: `Done: Ann Tan synced to secondary; primary unchanged.`
You reply with exactly that line.

## The table: the owner's new request -> command

| Owner says | Run |
|---|---|
| "sync <name>" | `python /opt/data/bin/hermes-google contacts-sync --from primary --to secondary --query "<name>"` |
| "sync all" | `python /opt/data/bin/hermes-google contacts-sync-all --from primary --to secondary` |
| "load <name>" | `python /opt/data/bin/hermes-google contacts-load --from secondary --to primary --query "<name>"` |
| "delete <name> from primary" | `python /opt/data/bin/hermes-google contacts-delete --pair primary,secondary --account primary --query "<name>"` |
| "delete <name> from secondary" | `python /opt/data/bin/hermes-google contacts-delete --pair primary,secondary --account secondary --query "<name>"` |
| "delete <name>" (no account named) | `python /opt/data/bin/hermes-google contacts-delete --pair primary,secondary --query "<name>"` |
| "find <name>" | `python /opt/data/bin/hermes-google contacts-find --account primary --account secondary --query "<name>"` |

Use the owner's words for `<name>` exactly as typed. If they name several people ("sync ann and ben",
"delete ann, ben and cat from primary"), still run ONE command with all of them in the one `--query`, exactly as
typed (`--query "ann and ben"`). The tool shows one preview for all and asks for one ok.

## Never

- Never add `--yes`, `--pick`, `--into`, `--tag` or any other option yourself; only the commands above.
- Never use account `you` for contacts, and never remove any Google account.

Tool internals, data shapes, access and how to change the tool: `references/maintaining.md`.
"""
CONTACTS_REF_TEXT = r"""# Maintaining the contacts tool (not needed for day-to-day requests)

## Data shapes

- Primary names usually carry an org tag, e.g. `[ACME] Ann Tan` (as the name prefix, or inside the first name);
  secondary names don't: there the tag is the Company. Match on email/phone, then on the name with the tag stripped.
- Some contacts keep the name only as free text (`unstructuredName`) with the tag only in the prefix; copying
  given/family alone would create a nameless contact. A nameless contact shows its company.
- Short service numbers (under 8 digits) don't count as phone matches.
- Notes live in `biographies`. Sync adds missing note lines to secondary, never overwrites, never duplicates;
  load leaves notes behind.
- Secondary may label contacts by birthday month (`Jan`..`Dec` contact groups); sync adds the month label when a
  record has a birthday and those groups exist.
- Never merge on a name-only match without the owner's choice (the tool asks).

## Access and the Google app

- `primary` and `secondary` are hermes-google sign-ins with Contacts read/write. `you` (the google-workspace
  sign-in) is contacts read-only and runs Gmail, Calendar, Tasks, Drive. Never edit contacts through `you`.
- Contacts need the People API switched on in the Google Cloud project; when it is off the tool prints the link.
- Every sign-in hangs off one Desktop OAuth client (`google_client_secret.json`). Hermes uses no API key.
  Disabling an API breaks only that feature. A new client secret: Hermes needs the new JSON, sign-ins stay valid.
  A deleted client or project: new JSON, then reconnect every account. `hermes-google app-check` shows
  `APP_DEAD` for both; setup-hermes.sh > Google > Connect account then asks for the new JSON and runs `app-sync`.

## Changing the tool

- Source: `apps/hermes-google.py` in github.com/therepos/proxmox; setup-hermes.sh re-downloads it from `main` and
  reruns `install-skill` whenever the Google menu opens, so local-only edits are reverted. Change it by PR
  (repo AGENTS.md, `scripts/lint.sh --fix --changed origin/main`).
- `install-skill` writes this skill and gmail-accounts from texts in the script. Keep them free of personal data:
  fake names, codes and digits in examples, no email addresses.
- Don't widen scopes by editing the bundled google-workspace skill; new Google permissions go into hermes-google.
- Output contract the playbook relies on: every contacts command prints only owner-facing text; a stop point ends
  with a question and saves its options to `google_accounts/contacts.question` (1 h); `contacts-reply --text`
  maps ok / a number / different person / no tag / an account name / no-stop to the saved step and runs it.
- Test every write path on live accounts with throwaway contacts (`Zz...` names, fake numbers) in both accounts,
  walking each flow through `contacts-reply`, then delete them. Never test on real contacts.
- After any bulk write, rerun `contacts-sync-all` without `--yes`: it must say nothing to copy.
- People API `people:searchContacts` needs a warm-up call with an empty query first.

## Designing commands for an agent (any model) to run

- Give every owner decision its own flag (`--pick`, `--into`, `--as-new`, `--tag`, `--no-tag`) so the agent
  never writes code; ad-hoc API scripts are where weaker models go wrong.
- Before building, list each planned command with its direction and effect (what is copied, kept, deleted,
  checked) and let the owner pick the words.
- Put every interpretation of the owner's words in the tool, never in the playbook: answers (`contacts-reply`),
  several names in one `--query` (", ", "and", "&"), one account question for a multi-person delete.
- When the model ignores a rule, move that decision into the tool's output; rewording the skill alone fails.
- Small models follow a worked example better than rules; keep one in SKILL.md.
- Validate with the local model: `hermes chat -Q --provider local -m <model> -s google-contacts -t terminal
  --pass-session-id -q "<owner's words>"`, then `--resume <sid> -q "<reply>"` per turn. `session_id` is printed on
  STDERR; reading only stdout silently starts a fresh chat each turn.
- Judge transcripts, not just end state: fail a run when ok is asked without a preview shown, when tool internals
  reach the chat, or when the model summarises instead of relaying.
"""


def cmd_install_skill(a):
    for path, text in ((SKILL, SKILL_TEXT), (os.path.join(CONTACTS_SKILL, "SKILL.md"), CONTACTS_SKILL_TEXT),
                       (os.path.join(CONTACTS_SKILL, "references", "maintaining.md"), CONTACTS_REF_TEXT)):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as f:
            f.write(text)
        print(f"SKILL {path}")


def main(argv):
    import argparse
    p = argparse.ArgumentParser(prog="hermes-google", description=__doc__,
                                formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    simple = {"accounts": cmd_accounts, "install-skill": cmd_install_skill, "app-check": cmd_app_check,
              "app-sync": cmd_app_sync}
    named = {"status": cmd_status, "auth-url": cmd_auth_url, "exchange": cmd_exchange, "remove": cmd_remove,
             "labels": cmd_labels}
    for n in simple:
        sub.add_parser(n)
    for n in named:
        s = sub.add_parser(n)
        s.add_argument("--account", required=True)
        if n == "auth-url":
            s.add_argument("--contacts", action="store_true")
    for n, req in (("count", True), ("search", True), ("senders", False), ("contacts", False)):
        s = sub.add_parser(n)
        s.add_argument("--account", required=True)
        s.add_argument("--query", required=req, default="")
        s.add_argument("--max", type=int, default=500 if n == "senders" else 25)
    for n in ("archive", "trash", "label"):
        s = sub.add_parser(n)
        s.add_argument("--account", required=True)
        s.add_argument("--query", required=True)
        s.add_argument("--limit", type=int, default=500)
        s.add_argument("--yes", action="store_true")
        if n == "label":
            s.add_argument("--name", required=True)
    for n in ("rules", "rules-set"):
        sub.add_parser(n).add_argument("--account", required=True)
    for n in ("contacts-sync", "contacts-load", "contacts-sync-all", "contacts-delete"):
        s = sub.add_parser(n)
        if n == "contacts-delete":
            s.add_argument("--account")
            s.add_argument("--check-in", help="refuse unless this account already holds everything about the contact")
            s.add_argument("--pair", help="daily,full: asks which account when --account is missing; deleting from "
                                          "daily checks full first")
        else:
            s.add_argument("--from", dest="source", required=True)
            s.add_argument("--to", dest="target", required=True)
        if n != "contacts-sync-all":
            s.add_argument("--query", required=True, action="append",
                           help="a name, phone or email; several people: repeat it, or \"A, B and C\"")
            s.add_argument("--pick", type=int)
            s.add_argument("--decide", action="append", help=argparse.SUPPRESS)
            s.add_argument("--codes", help=argparse.SUPPRESS)
        if n in ("contacts-sync", "contacts-load"):
            g = s.add_mutually_exclusive_group()
            g.add_argument("--into", type=int)
            g.add_argument("--as-new", action="store_true")
        if n == "contacts-load":
            g = s.add_mutually_exclusive_group()
            g.add_argument("--tag", type=int)
            g.add_argument("--no-tag", action="store_true")
        s.add_argument("--yes", metavar="CODE")
    sub.add_parser("contacts-reply").add_argument("--text", required=True)
    s = sub.add_parser("contacts-find")
    s.add_argument("--account", action="append", required=True)
    s.add_argument("--query", required=True)
    s = sub.add_parser("organize")
    s.add_argument("--account", required=True)
    s.add_argument("--max", type=int, default=300)
    s.add_argument("--yes", action="store_true")
    s.add_argument("--explain", action="store_true")
    a = p.parse_args(argv)
    funcs = {**simple, **named, "count": cmd_count, "search": cmd_search, "senders": cmd_senders,
             "archive": cmd_archive, "trash": cmd_trash, "label": cmd_label, "rules": cmd_rules,
             "rules-set": cmd_rules_set, "organize": cmd_organize,
             "contacts": cmd_contacts, "contacts-sync": cmd_contacts_sync, "contacts-load": cmd_contacts_load,
             "contacts-sync-all": cmd_contacts_sync_all, "contacts-delete": cmd_contacts_delete,
             "contacts-find": cmd_contacts_find, "contacts-reply": cmd_contacts_reply}
    try:
        if a.cmd in ("contacts-sync", "contacts-load", "contacts-delete"):
            people = [x for q in a.query for x in re.split(r"\s*(?:,|&|\band\b)\s*", q.strip()) if x]
            if len(people) > 1:
                a.query = people
                return _batch(a, funcs[a.cmd]) or 0
            a.query = people[0] if people else ""
        funcs[a.cmd](a)
    except Fail as e:
        e = str(e)
        who = next((x for x in (getattr(a, "account", None), getattr(a, "source", None)) if isinstance(x, str)), "")
        fix = "On the Proxmox host run setup-hermes.sh: Google > Connect account"
        if e == "APP_DEAD":
            print(f"Hermes' Google app was deleted or its secret changed. {fix}, and give it the new JSON.")
        elif e == "NOT_CONNECTED":
            print((f"The Google account {who} is not" if who else "A Google account Hermes needs is not")
                  + f" connected to Hermes. {fix}.")
        elif e == "EXPIRED":
            print(f"The Google sign-in for {who or 'this account'} has expired. {fix} and pick it to sign in again.")
        elif e == "NO_CLIENT":
            print(f"Hermes has no Google app yet. {fix}.")
        elif e.startswith("API_OFF "):
            print(e[len("API_OFF "):])
        else:
            print(e if e in STATES else f"ERROR {e}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
