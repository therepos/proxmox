#!/usr/bin/env python3
# Purpose: hermes-accounts.sh: Google and GitHub actions say when they failed
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_hermes_accounts.py
# =============================================================================

import unittest

from harness import Script, TempCase

SH = Script("apps/hermes-accounts.sh")
VARS = ["DATA_DIR", "GSETUP", "GO_HELPER", "GH_HELPER"]


class Accounts(TempCase):
    def act(self, call, pct, stdin="", before=""):
        """Run one action; the answers a person types come from stdin, and pct is the Hermes container."""
        code = f'EXISTING_CTID=100; HUID=10000; LOG_FILE="{self.tmp}/log"; _MENU_HOME=0\n{before}\n{call}'
        stub = 'case "$*" in\n"status 100") echo "status: running" ;;\n' + pct + "\nesac"
        return SH.run(code, vars=VARS, stubs={"pct": stub}, stdin=stdin, paths={"</dev/tty": ""})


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

    def test_a_failed_disconnect_is_not_called_removed(self):
        r = self.act("action_github_disconnect", "*disconnect) echo NameError >&2; exit 1 ;;", "y\n", self.READY)
        self.assertEqual(r.rc, 1)
        self.assertNotIn("[ OK ]", r.text)
        self.assertIn("NameError", (self.tmp / "log").read_text())

    def test_disconnect_warns_when_github_kept_the_app(self):
        for lines, warns in (("me-hermes", False), ("me-hermes\\nSTILL_INSTALLED", True)):
            with self.subTest(lines):
                r = self.act("action_github_disconnect", f"*disconnect) printf '{lines}\\n' ;;", "y\n", self.READY)
                self.assertEqual(r.rc, 0, r)
                self.assertIn("[ OK ]", r.text)
                self.assertEqual("[WARN]" in r.text, warns)
                self.assertIn("/settings/apps/me-hermes/advanced", r.text)

    def test_connect_stops_when_gh_cannot_be_installed(self):
        status = '*"hermes-github status") echo "CONNECTED: me-hermes[bot], 2 repos" ;;\n'
        r = self.act("action_github_connect", status + "*install-gh) exit 1 ;;", before=self.READY)
        self.assertEqual(r.rc, 1)
        r = self.act("action_github_connect", status, before=self.READY)
        self.assertEqual(r.rc, 0, r)
        self.assertIn("[ OK ]", r.text)


if __name__ == "__main__":
    unittest.main()
