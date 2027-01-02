#!/usr/bin/env python3
# Purpose: hermes-accounts.sh: Google, Outlook and GitHub actions say when they failed
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_hermes_accounts.py
# =============================================================================

import unittest

from harness import Script, TempCase

SH = Script("apps/hermes-accounts.sh")
VARS = ["DATA_DIR", "OWN", "OUTLOOK_PY", "GSETUP", "GO_HELPER", "GH_HELPER", "GH_APP_PAGE"]


class Accounts(TempCase):
    def act(self, call, pct, stdin="", before=""):
        """Run one action; the answers a person types come from stdin, and pct is the Hermes container."""
        code = f'EXISTING_CTID=100; HUID=10000; LOG_FILE="{self.tmp}/log"\n{before}\n{call}'
        stub = 'case "$*" in\n"status 100") echo "status: running" ;;\n' + pct + "\nesac"
        return SH.run(code, vars=VARS + ["OWN"], stubs={"pct": stub}, stdin=stdin, paths={"</dev/tty": ""})


class State(Accounts):
    """hermes-accounts.sh state: one line per account for Status, none for a service without one."""
    ALL = "google_token.json\\ngoogle_accounts/b.json\\nscripts/outlook_auth.py\\nsecrets/github_app.json"
    GOOGLE = '*app-check*) printf "you CONNECTED\\nb EXPIRED\\n" ;;\n'
    OUTLOOK = ('*auth.py\\ accounts*) printf "a\\nNO_APP\\n" ;;\n*status\\ --account\\ a*) echo "CONNECTED: a@b.c" ;;\n')
    GITHUB = '*hermes-github\\ status*) echo "CONNECTED: x[bot], 20 repos" ;;\n'

    def state(self, have, pct=""):
        r = self.act("accounts_state 100", f'*sh\\ -c\\ cd*) printf "{have}\\n"; exit 2 ;;\n{pct}*) exit 1 ;;')
        self.assertEqual(r.rc, 0, r)
        return r.out.splitlines()

    def test_every_account(self):
        self.assertEqual(self.state(self.ALL, self.GOOGLE + self.OUTLOOK + self.GITHUB),
                         ["google|owner|CONNECTED", "google|b|EXPIRED", "outlook|a|CONNECTED", "github||CONNECTED|20 repos", "done"])

    def test_nothing_set_up_asks_no_one(self):
        r = self.act("accounts_state 100", "*) exit 1 ;;")
        self.assertEqual((r.rc, r.out, len([c for c in r.calls if c.startswith("pct")])), (0, "done\n", 1), r)
        self.assertEqual(self.state("scripts/outlook_auth.py", '*auth.py\\ accounts*) echo "NO_APP: x"; exit 2 ;;\n'), ["done"])

    def test_no_answer_is_an_error_line(self):
        self.assertEqual(self.state(self.ALL), ["google|owner|ERROR", "outlook||ERROR", "github||ERROR|", "done"])
        self.assertEqual(self.state("google_accounts/b.json"), ["google||ERROR", "done"])

    def test_an_older_install_has_the_owners_sign_in_checked(self):
        for says, want in (("AUTHENTICATED: ok", "CONNECTED"), ("NOT_AUTHENTICATED: x", "EXPIRED")):
            self.assertEqual(self.state("google_token.json", f'*--check*) echo "{says}" ;;\n'), [f"google|owner|{want}", "done"])

    def test_github_says_which_account_only_with_several(self):
        two = '*hermes-github\\ accounts*) printf "x off ready o\\nx-02 on empty o\\n" ;;\n'
        one = '*hermes-github\\ accounts*) printf "x on empty o\\n" ;;\n'
        for says, more, want in (("NOT_INSTALLED: x", one, "|NOT_INSTALLED|"), ("NOT_INSTALLED: x", two, "x-02|NOT_INSTALLED|"),
                                 ("ERROR: GitHub returned 401", "", "|REFUSED|"), ("ERROR: GitHub returned 403", "", "|ERROR|"),
                                 ("ERROR: URLError", two, "x-02|ERROR|")):
            with self.subTest(says):
                self.assertEqual(self.state("secrets/github_app.json", f'*hermes-github\\ status*) echo "{says}" ;;\n' + more),
                                 [f"github|{want}", "done"])


class GoogleConnect(Accounts):
    LINK = '*--auth-url*) echo "https://accounts.google.com/o/oauth2/auth?x=1" ;;\n'
    IN = '*--check*) echo "AUTHENTICATED: token is valid" ;;\n'
    READY = "google_deps(){ :; }"

    def test_no_sign_in_link_says_so(self):
        r = self.act("action_google", '*--check*) echo NOT_AUTHENTICATED ;;\n*--auth-url*) echo "ERROR: x"; exit 1 ;;',
                     before=self.READY)
        self.assertEqual(r.rc, 1)
        self.assertIn("[FAIL]", r.err)

    def reconnect(self, exchange):
        return self.act("action_google", self.IN + self.LINK + f"*--auth-code*) {exchange} ;;",
                        stdin="http://localhost:1/?code=abc\n", before=self.READY)

    def test_a_failed_reconnect_is_not_called_connected(self):
        for exchange in ('echo "ERROR: Token exchange failed: expired"; exit 1', 'echo "ERROR: Token exchange failed: expired"',
                         "exit 1"):
            with self.subTest(exchange):
                r = self.reconnect(exchange)
                self.assertEqual(r.rc, 0, r)
                self.assertIn("[WARN]", r.text)
                self.assertNotIn("[ OK ]", r.text)

    def test_a_good_reconnect_is_connected(self):
        r = self.reconnect('echo "OK: Authenticated."')
        self.assertIn("[ OK ]", r.text)
        self.assertNotIn("[WARN]", r.text)

    def test_a_first_sign_in_goes_by_the_check(self):
        r = self.act("action_google", f'*--check*) if [ -f {self.tmp}/in ]; then echo AUTHENTICATED; else echo NOT_AUTHENTICATED; fi ;;\n'
                     + self.LINK + f"*--auth-code*) touch {self.tmp}/in ;;",
                     stdin="http://localhost:1/?code=abc\n", before=self.READY)
        self.assertEqual(r.rc, 0, r)
        self.assertIn("[ OK ]", r.text)


class GoogleAccounts(Accounts):
    """The owner's own sign-in is stored as you and shown as owner."""

    CHECK = '*app-check) printf "you CONNECTED\\nprimary CONNECTED\\nsecondary EXPIRED\\n" ;;\n'
    IN = '*--check*) echo "AUTHENTICATED: ok" ;;\n'
    OUT = '*--check*) echo "NOT_AUTHENTICATED: no token" ;;\n'
    FILE = "*google_client_secret.json) ;;\n"
    SIGN_IN = "google_sign_in(){ echo \"SIGN IN $1\"; }; google_app_upload(){ echo \"UPLOAD $2\"; }"

    def act(self, call, pct, stdin="", before=""):
        return super().act(f"G_ST=''; G_FRESH=0; GO_FRESH=1; declare -A G_STATE=(); G_NAMES=(); GO_CMDS='gc gt'; GO_SKILLS='mail'\n"
                           f"menu_pause(){{ :; }}\n{before}\n{call}", pct, stdin)

    def line(self, pct, before=""):
        """The status line of Connector > Google."""
        return self.act('menu(){ CHOICE=Back; }; menu_back(){ :; }; google_open(){ G_FRESH=1; }; google_menu', pct, before=before).text

    def test_one_line_counts_the_accounts_and_names_what_needs_a_sign_in(self):
        for pct, want in ((self.IN + "*app-check) echo 'primary CONNECTED' ;;", "[ OK ] Accounts: 2\n"),
                          (self.IN + self.CHECK, "[WARN] Accounts: 3, secondary sign-in expired\n"),
                          (self.OUT + self.CHECK, "[WARN] Accounts: 3, sign-ins expired: owner, secondary\n")):
            with self.subTest(want):
                text = self.line(pct)
                self.assertIn(want, text)
                self.assertEqual(text.count("[ OK ]") + text.count("[WARN]"), 1, text)

    def test_the_screen_has_four_rows_and_no_list_of_accounts(self):
        r = self.act('menu(){ printf "row: %s\\n" "$@"; CHOICE=Back; }; menu_back(){ :; }; google_open(){ G_FRESH=1; }; google_menu', self.IN + self.CHECK)
        self.assertEqual([x[5:] for x in r.out.splitlines() if x.startswith("row: ")], ["Status", "Connect", "Disconnect", "Consent pages", "Back"], r)

    def test_an_account_named_owner_is_not_the_owner(self):
        r = self.act('google_label you; google_label owner; google_name "$(google_label owner)"; google_name owner', "")
        self.assertEqual(r.out.splitlines(), ["owner", "owner (other)", "owner", "you"])

    def test_connect_adds_an_account_or_signs_one_in_again(self):
        pct = self.IN + self.CHECK + self.FILE
        go = lambda keys, pct=pct: self.act("google_read 100; google_connect", pct, keys, self.SIGN_IN)
        self.assertIn("SIGN IN personal", go("B@d\nPersonal\n").out)
        self.assertIn("SIGN IN secondary", go("\n").out)                     # the one that expired is offered
        self.assertIn("SIGN IN primary", go("primary\ny\n").out)
        for keys in ("primary\nn\n", "primary\n\n", "me\nn\n", "owner\nn\n", "\033\n"):
            with self.subTest(keys):
                self.assertNotIn("SIGN IN", go(keys).out)
        first = self.OUT + "*app-check) ;;\n" + self.FILE
        self.assertIn("SIGN IN you", go("owner\n", first).out)
        self.assertIn("SIGN IN you", go("\n", first).out)
        both = self.IN + "*app-check) echo 'primary CONNECTED' ;;\n" + self.FILE
        self.assertEqual(go("\n", both).out.count("SIGN IN"), 0)              # nothing expired: no name to offer

    def test_a_dead_app_is_replaced_first(self):
        pct = self.IN + "*app-check) echo 'primary APP_DEAD' ;;\n" + self.FILE
        self.assertIn("UPLOAD replace", self.act("google_read 100; google_connect", pct, "personal\n", self.SIGN_IN).out)

    def remove(self, name, answer, pct):
        return self.act(f"google_read 100; choose_long(){{ CHOICE={name}; }}; google_disconnect", self.IN + self.CHECK + pct, answer)

    def test_a_failed_removal_warns(self):
        r = self.remove("primary", "y\n", '*"remove --account primary"*) echo "ERROR disk full"; exit 1 ;;')
        self.assertIn("[WARN]", r.text)
        self.assertIn("disk full", r.text)
        self.assertNotIn("[ OK ]", r.text)

    def test_a_removal_is_confirmed(self):
        r = self.remove("primary", "y\n", '*"remove --account primary"*) echo "REMOVED primary" ;;')
        self.assertIn("[ OK ] Disconnected primary", r.text, r)
        r = self.act("google_read 100; n=0; choose_long(){ (( n++ )) && CHOICE=Back || CHOICE=primary; }; google_disconnect",
                     self.IN + self.CHECK, "n\n")
        self.assertEqual(([c for c in r.calls if "remove" in c], r.rc), ([], 0), r)

    def test_the_owner_needs_a_typed_yes(self):
        r = self.remove("owner", "yes\n", "*google_token.json) ;;")
        self.assertTrue([c for c in r.calls if "rm -f" in c and "google_token.json" in c], r)
        self.assertEqual([c for c in r.calls if "remove --account" in c], [])

    def status(self, items, *states):
        say = "".join(f'*"status --account {n}") echo "{s}" ;;\n' for n, s in states)
        names = " ".join(n for n, _ in states)
        return self.act(f"google_read 100; google_status_screen {names}", self.IN + self.CHECK + say + f"*md5sum*) printf '{items}' ;;")

    def test_status_lists_each_check_and_counts_them(self):
        ok = "cmd /gc 1\\ncmd /gt 1\\nskill mail 1\\n"
        r = self.status(ok, ("you", "CONNECTED a@example.com"), ("primary", "CONNECTED b@example.com"))
        self.assertEqual(r.out, "[ OK ] Commands: /gc\n                 /gt\n[ OK ] Skills:   mail\n[ OK ] Accounts: owner    a@example.com\n"
                                "                 primary  b@example.com\n\n       3 passed\n", r)
        r = self.status(ok.replace("cmd /gt 1\\n", ""), ("you", "CONNECTED a@example.com"), ("secondary", "EXPIRED"))
        self.assertIn("[FAIL] Commands:", r.out)
        self.assertRegex(r.out, r"/gt +missing")
        self.assertIn("                 secondary  sign-in expired\n\n       1 passed, 2 failed\n\n       To fix:\n         1. Commands: ", r.out)
        self.assertIn("    2. secondary: ", r.out)


class Outlook(TempCase):
    """Hermes' own script is not in the repo: a stand-in keeps one sign-in per file, or all of them in one file."""

    SCRIPT = """import glob, json, os, sys
S, a = os.path.dirname(os.path.dirname(os.path.abspath(__file__))) + "/secrets", sys.argv[1:]
one = S + "/outlook_tokens.json"
def names():
    if os.path.exists(one):
        return sorted(json.load(open(one)))
    return sorted(os.path.basename(f)[8:-5] for f in glob.glob(S + "/outlook_*.json") if not f.endswith("_app.json"))
if not os.path.exists(S + "/outlook_app.json"):
    print("NO_APP")
    sys.exit(2)
if a[0] == "accounts":
    print("\\n".join(names()))
elif a[0] == "status":
    print("CONNECTED: x@example.com" if a[2] in names() else "NOT_CONNECTED")
elif a[0] == "login":
    print(os.environ["SAYS"], flush=True)
    if os.environ.get("FAILS"):
        sys.exit(1)
    json.dump({"refresh_token": "r"}, open(f"{S}/outlook_{a[2]}.json", "w"))
"""
    PCT = """[[ "$1" != status ]] || { echo "status: running"; exit 0; }
shift 5; while [[ "$1" == -* ]]; do [[ "$1" != -u ]] || shift; shift; done; shift
[[ "$1" != python ]] || { shift; set -- python3 "$@"; }
exec "$@" """
    STOCK = "To sign in, use a web browser to open the page https://www.microsoft.com/link and enter the code ABCD2345 to authenticate."

    def setUp(self):
        super().setUp()
        self.write("scripts/outlook_auth.py", self.SCRIPT)
        self.write("secrets/outlook_app.json", '{"client_id": "x"}')
        for name in ("ryan", "ryan-work"):
            self.write(f"secrets/outlook_{name}.json", '{"refresh_token": "r"}')

    def act(self, call, stdin="", **env):
        code = f'EXISTING_CTID=100; HUID=10000; LOG_FILE="{self.tmp}/log"; O_FRESH=0\n' \
               f'choose_long(){{ CHOICE=ryan; }}; menu_pause(){{ :; }}\n{call}'
        return SH.run(code, vars=["OUTLOOK_PY"], stubs={"pct": self.PCT}, stdin=stdin, env=env,
                      paths={"</dev/tty": "", "/opt/data": self.tmp})

    def files(self):
        return sorted(f.name for f in self.tmp.rglob("*") if f.is_file() and f.name != "log")

    def test_disconnect_deletes_only_that_sign_in(self):
        other = self.write("google_accounts/ryan.json", '{"refresh_token": "r"}')
        r = self.act("outlook_disconnect ryan ryan-work", "y\n")
        self.assertIn("[ OK ] Disconnected ryan", r.text, r)
        self.assertEqual(self.files(), ["outlook_app.json", "outlook_auth.py", "outlook_ryan-work.json", "ryan.json"])
        self.assertTrue(other.exists())

    def test_disconnect_finds_other_places(self):
        for path in ("secrets/outlook/ryan.json", "outlook_tokens/ryan/token.json", "secrets/msal_ryan_cache.bin"):
            with self.subTest(path):
                (self.tmp / "secrets/outlook_ryan.json").unlink(missing_ok=True)
                f = self.write(path, '{"RefreshToken": "r"}')
                self.write("scripts/outlook_auth.py", 'import os, sys\nin_ = os.path.exists(%r)\n'
                           'print(("ryan" if in_ else "") if sys.argv[1] == "accounts" else "CONNECTED" if in_ else "NOT_CONNECTED")\n' % str(f))
                r = self.act("outlook_disconnect ryan", "y\n")
                self.assertIn("[ OK ]", r.text, r)
                self.assertFalse(f.exists())

    def test_a_sign_in_it_cannot_remove_is_still_connected_and_unchanged(self):
        # one file for all, and a file that the script does not go by
        for left in ("secrets/outlook_tokens.json", "backup/outlook/ryan.json"):
            with self.subTest(left):
                self.write("secrets/outlook_tokens.json", '{"ryan": {"refresh_token": "r"}, "other": {"refresh_token": "r"}}')
                self.write(left, (self.tmp / "secrets/outlook_tokens.json").read_text())
                before = {f: f.read_text() for f in self.tmp.rglob("*.json")}
                r = self.act("outlook_disconnect ryan other", "y\n")
                self.assertIn("[WARN] Still connected: ryan", r.text, r)
                self.assertNotIn("[ OK ]", r.text)
                self.assertEqual({f: f.read_text() for f in self.tmp.rglob("*.json")}, before)
                self.assertEqual([p for p in self.tmp.iterdir() if p.name.startswith(".outlook-")], [])

    def test_connect_asks_again_for_a_name_it_cannot_use(self):
        r = self.act("outlook_connect '' 2", "B@d\nPersonal\n", SAYS=self.STOCK)
        self.assertIn("(e.g. personal)", r.text)
        self.assertIn("       1. Open https://www.microsoft.com/link on any device.\n       2. Enter the code ABCD2345.\n", r.text)
        self.assertIn("[ OK ] Connected personal", r.text, r)
        self.assertIn("outlook_personal.json", self.files())

    def test_other_words_show_as_they_are(self):
        says = "Visit microsoft dot com and type AB-12. " + "word " * 30
        r = self.act("outlook_connect '' 1", "personal\n", SAYS=says)
        self.assertIn(" ".join(says.split()), " ".join(r.out.split()))
        self.assertLessEqual(max(map(len, r.out.splitlines())), 79)

    def test_a_failed_sign_in_says_so(self):
        r = self.act("outlook_connect '' 1", "personal\n", SAYS="ERROR: no network", FAILS="1")
        self.assertIn("ERROR: no network", r.text)
        self.assertIn("[WARN]", r.text)
        self.assertNotIn("[ OK ]", r.text)

    def test_an_account_in_the_list_signs_in_again_after_a_yes(self):
        r = self.act("outlook_sign_in ryan", "n\n", SAYS=self.STOCK)
        self.assertEqual([c for c in r.calls if " login " in c], [])
        r = self.act("outlook_sign_in ryan", "y\n", SAYS=self.STOCK)
        self.assertIn("[ OK ] Connected ryan", r.text, r)

    def test_connect_offers_the_one_that_needs_a_sign_in(self):
        for keys in ("\n", "ryan\n"):
            r = self.act("outlook_sign_in(){ echo \"SIGN IN $1\"; }; outlook_connect ryan 2", keys)
            self.assertIn("SIGN IN ryan\n", r.out, r)

    def test_the_screen_counts_the_accounts_and_lists_none(self):
        self.write("scripts/outlook_auth.py", 'import sys\nprint("ryan\\nwork" if sys.argv[1] == "accounts" else '
                   '"CONNECTED: x" if sys.argv[3] == "work" else "NOT_CONNECTED")\n')
        r = self.act('O_FRESH=1; menu(){ printf "row: %s\\n" "$@"; CHOICE=Back; }; menu_back(){ :; }; outlook_menu')
        self.assertIn("[WARN] Accounts: 2, ryan sign-in expired\n", r.text, r)
        self.assertEqual([x[5:] for x in r.out.splitlines() if x.startswith("row: ")], ["Connect", "Disconnect", "Back"])


class GitHubActions(Accounts):
    READY = "github_ready(){ :; }"
    ONE = 'GH_APPS=(me-hermes); GH_STATE=("on ready"); GH_ON=me-hermes\n'
    TWO = 'GH_APPS=(me-hermes me-hermes-02); GH_STATE=("on ready" "off ready"); GH_ON=me-hermes\n'

    def accounts(self, *rows):
        return "*hermes-github\\ accounts) printf '%s\\n' " + " ".join(f"'{r}'" for r in rows) + " ;;\n"

    def test_a_failed_disconnect_is_not_called_removed(self):
        r = self.act("action_github_disconnect", "*disconnect\\ me-hermes) echo NameError >&2; exit 1 ;;", "y\n",
                     self.ONE + self.READY)
        self.assertEqual(r.rc, 1)
        self.assertNotIn("[ OK ]", r.text)
        self.assertIn("NameError", (self.tmp / "log").read_text())

    def test_disconnect_warns_when_github_kept_the_app(self):
        for lines, warns in (("me-hermes", False), ("me-hermes\\nSTILL_INSTALLED", True)):
            with self.subTest(lines):
                r = self.act("action_github_disconnect", f"*disconnect\\ me-hermes) printf '{lines}\\n' ;;", "y\n",
                             self.ONE + self.READY + "\nmenu_pause(){ :; }")
                self.assertEqual(r.rc, 0, r)
                self.assertIn("[ OK ]", r.text)
                self.assertEqual("[WARN]" in r.text, warns)
                self.assertIn("/settings/apps/me-hermes/advanced", r.text)

    def test_disconnect_removes_the_one_picked_and_names_the_one_now_on(self):
        pick = "choose_long(){ shift; printf '%s\\n' \"$@\"; CHOICE='me-hermes[bot]'; }\nmenu_pause(){ :; }\n"
        r = self.act("action_github_disconnect", "*disconnect\\ me-hermes) printf 'me-hermes\\nNOW me-hermes-02\\n' ;;",
                     "y\n", self.TWO + pick + self.READY)
        self.assertEqual(r.rc, 0, r)
        self.assertIn("me-hermes[bot]|in use\nme-hermes-02[bot]\n", r.text)
        self.assertIn("me-hermes-02[bot] is on now", r.text)

    def test_disconnect_and_repair_without_an_account_do_nothing(self):
        for action in ("action_github_disconnect", "action_github_repair"):
            r = self.act(action, "", before="GH_APPS=()\n" + self.READY)
            self.assertEqual((r.rc, r.calls), (0, []), r)
            self.assertIn("no account connected", r.text)

    def connect(self, rows, stdin, pct="", before=READY):
        return self.act("action_github_connect", self.accounts(*rows) + pct, stdin, before)

    NEW = ("*new-name*) echo me-hermes-02 ;;\n*manifest*) echo 'me-hermes-02 me' ;;\n"
           '*"status me-hermes-02") echo "CONNECTED: me-hermes-02[bot], 1 repo" ;;\n')

    def test_connect_adds_another_and_leaves_the_first_on(self):
        r = self.connect(["me-hermes on ready me", "me-hermes-02 off ready me"], "\ncode1\n", self.NEW)
        self.assertEqual(r.rc, 0, r)
        self.assertIn("?owner=me&name=me-hermes-02\n", r.text)
        self.assertIn("[ OK ]", r.text)
        self.assertEqual([c for c in r.calls if " use " in c], [])

    def test_the_first_account_that_works_is_turned_on(self):
        for row in ("me-hermes-02 on ready me", "me-hermes on empty me"):
            with self.subTest(row):
                r = self.connect([row], "n\nme\ncode1\n" if "empty" in row else "me\ncode1\n", self.NEW)
                self.assertEqual(r.rc, 0, r)
                self.assertEqual(len([c for c in r.calls if c.endswith("use me-hermes-02")]), 1, r)

    def test_connect_finishes_an_app_without_repos(self):
        st = f'*"status me-b") if [ -f {self.tmp}/in ]; then echo "CONNECTED: me-b[bot], 1 repo"; else touch {self.tmp}/in; ' \
             'echo "NOT_INSTALLED: x"; fi ;;\n'
        r = self.connect(["me-a on ready me", "me-b off empty me"], "\n\n", st)
        self.assertEqual(r.rc, 0, r)
        self.assertIn("apps/me-b/installations/new", r.text)
        self.assertEqual([c for c in r.calls if "manifest" in c], [])
        self.assertIn("[ OK ]", r.text)

    def test_an_app_still_without_repos_warns(self):
        r = self.connect(["me-b on empty me"], "\n\n", '*"status me-b") echo "NOT_INSTALLED: x" ;;\n')
        self.assertEqual(r.rc, 0, r)
        self.assertIn("[WARN]", r.text)
        self.assertNotIn("[ OK ]", r.text)

    def test_connect_stops_when_gh_cannot_be_installed(self):
        r = self.connect(["me-hermes on ready me"], "\ncode1\n", self.NEW + "*install-gh) exit 1 ;;")
        self.assertEqual(r.rc, 1)
        self.assertNotIn("[ OK ] Connected", r.text)

    def test_an_older_helper_is_replaced_before_its_account_is_read(self):
        row = f'*hermes-github\\ accounts) [ -f {self.tmp}/new ] || exit 1; echo "me-hermes on ready me" ;;\n'
        r = self.act('github_read 100; echo "apps: ${GH_APPS[*]}"', row, before=f"github_ready(){{ touch {self.tmp}/new; }}")
        self.assertIn("apps: me-hermes\n", r.text)

    def test_a_letter_switches_and_a_failed_switch_warns(self):
        r = self.act("action_github_use me-hermes-02", "", before=self.TWO + self.READY)
        self.assertEqual((r.rc, "[WARN]" in r.text), (0, False), r)
        self.assertTrue(any(c.endswith("use me-hermes-02") for c in r.calls), r)
        r = self.act("action_github_use me-hermes-02", "*use*) echo 'ERROR: GitHub returned 401' >&2; exit 1 ;;",
                     before=self.TWO + self.READY)
        self.assertEqual(r.rc, 0, r)
        self.assertIn("[WARN] me-hermes[bot] stays on: GitHub returned 401", r.text)
        r = self.act("action_github_use me-hermes", "", before=self.TWO + self.READY)
        self.assertEqual(r.calls, [])

    def test_repair_reinstalls_the_tools(self):
        r = self.act("action_github_repair", "", before=self.ONE + self.READY)
        self.assertIn("[ OK ]", r.text)
        self.assertEqual([c.split("hermes-github ")[1] for c in r.calls if "hermes-github " in c],
                         ["install-gh again", "setup-git"])


if __name__ == "__main__":
    unittest.main()
