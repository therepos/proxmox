#!/usr/bin/env python3
# Purpose: hermes-accounts.sh: Google and GitHub actions say when they failed
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_hermes_accounts.py
# =============================================================================

import unittest

from harness import Script, TempCase

SH = Script("apps/hermes-accounts.sh")
VARS = ["DATA_DIR", "OUTLOOK_PY", "GSETUP", "GO_HELPER", "GH_HELPER", "GH_APP_PAGE"]


class Accounts(TempCase):
    def act(self, call, pct, stdin="", before=""):
        """Run one action; the answers a person types come from stdin, and pct is the Hermes container."""
        code = f'EXISTING_CTID=100; HUID=10000; LOG_FILE="{self.tmp}/log"; _MENU_HOME=0\n{before}\n{call}'
        stub = 'case "$*" in\n"status 100") echo "status: running" ;;\n' + pct + "\nesac"
        return SH.run(code, vars=VARS, stubs={"pct": stub}, stdin=stdin, paths={"</dev/tty": ""})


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
                         ["google|you|CONNECTED", "google|b|EXPIRED", "outlook|a|CONNECTED", "github||CONNECTED|20 repos", "done"])

    def test_nothing_set_up_asks_no_one(self):
        r = self.act("accounts_state 100", "*) exit 1 ;;")
        self.assertEqual((r.rc, r.out, len([c for c in r.calls if c.startswith("pct")])), (0, "done\n", 1), r)
        self.assertEqual(self.state("scripts/outlook_auth.py", '*auth.py\\ accounts*) echo "NO_APP: x"; exit 2 ;;\n'), ["done"])

    def test_no_answer_is_an_error_line(self):
        self.assertEqual(self.state(self.ALL), ["google|you|ERROR", "outlook||ERROR", "github||ERROR|", "done"])
        self.assertEqual(self.state("google_accounts/b.json"), ["google||ERROR", "done"])

    def test_an_older_install_has_the_owners_sign_in_checked(self):
        for says, want in (("AUTHENTICATED: ok", "CONNECTED"), ("NOT_AUTHENTICATED: x", "EXPIRED")):
            self.assertEqual(self.state("google_token.json", f'*--check*) echo "{says}" ;;\n'), [f"google|you|{want}", "done"])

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
                        stdin="y\nhttp://localhost:1/?code=abc\n", before=self.READY)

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


class GoogleRemove(Accounts):
    PICK = "choose_long(){ CHOICE=mum; }"

    def test_a_failed_removal_warns(self):
        r = self.act("google_remove mum", '*"remove --account mum"*) echo "ERROR disk full"; exit 1 ;;', "y\n", self.PICK)
        self.assertIn("[WARN]", r.text)
        self.assertIn("disk full", r.text)
        self.assertNotIn("[ OK ]", r.text)

    def test_a_removal_is_confirmed_and_no_keeps_the_account(self):
        r = self.act("google_remove mum", '*"remove --account mum"*) echo "REMOVED mum" ;;', "y\n", self.PICK)
        self.assertIn("[ OK ]", r.text)
        r = self.act("google_remove mum", "", "n\n", self.PICK + "\ncancelled(){ :; }")
        self.assertEqual([c for c in r.calls if "remove" in c], [])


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
