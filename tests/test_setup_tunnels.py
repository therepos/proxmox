#!/usr/bin/env python3
# Purpose: Tests for setup-cloudflared.sh and setup-tailscale.sh, which may be the owner's only way in from outside
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_setup_tunnels.py
# =============================================================================

import json
import unittest

from harness import Script, TempCase

VARS = ("HOSTNAME", "CTID_DEFAULT", "MEMORY", "CORES", "DISK", "STORAGE", "TEMPLATE_STORAGE", "BRIDGE", "NEW_CTID")
OLD, NEW = "110", "111"
TOKEN = "eyJhIjoiMSJ9"

# A container is a file in $LXC. $FAIL is a pattern: a pct call that matches it prints $WHY and fails.
PCT = r"""
[[ -z "$FAIL" || "$*" != $FAIL ]] || { echo "$WHY" >&2; exit "${RC:-1}"; }
case "$1" in
    status)  [[ -f "$LXC/$2.conf" ]] || exit 2; echo "status: running" ;;
    create)  [[ ! -f "$LXC/$2.conf" ]] || exit 255; echo "hostname: x" > "$LXC/$2.conf" ;;
    destroy) rm "$LXC/$2.conf" ;;
    exec)    [[ -f "$LXC/$2.conf" ]] || exit 255
             case "$*" in
                 *"debug prefs"*)     echo "$PREFS" ;;
                 *"--peers=false"*)   echo "$MINE" ;;
                 *"status --json"*)   echo "$STATE" ;;
                 *"--version"*|*"tailscale version"*) cat "$LXC/version" ;;
                 *"--only-upgrade"*)  [[ -z "$NEWER" ]] || echo "$NEWER" > "$LXC/version" ;;
             esac ;;
esac
exit 0
"""
STUBS = {
    "pct": PCT,
    # 110 is taken in these tests (by a container or a VM), so asking for it fails
    "pvesh": f'case "$*" in *--vmid*) exit 1 ;; esac; echo {NEW}',
    "pveam": 'case "$1" in update) [[ -z "$OFFLINE" ]] ;; *) echo "local:vztmpl/x debian-12-standard_12.7-1_amd64" ;; esac',
    "ip": '[[ -n "$NO_SUBNET" ]] || echo "10.9.8.0/24 src 10.9.8.1"',
    "openssl": "echo secret", "sleep": ":", "timeout": 'shift; exec "$@"', "systemctl": ":", "apt-get": "exit 1",
}


class Tunnel(TempCase):
    script, answers = "", ""

    def setUp(self):
        super().setUp()
        (self.tmp / "root").mkdir()
        self.conf = self.write(f"lxc/{OLD}.conf", "arch: amd64\nhostname: x\n")
        self.write("lxc/version", "1.0\n")

    def go(self, code, answers=None, stubs=None, **env):
        self.write("answers", self.answers if answers is None else answers)
        base = {"LXC": str(self.tmp / "lxc"), "FAIL": "", "WHY": "", "OFFLINE": "", "NO_SUBNET": "", "NEWER": "",
                "PREFS": "", "STATE": "", "MINE": '"PrimaryRoutes": ["10.9.8.0/24"]'}
        color = ("CYAN", "RESET") if "tailscale" in self.script else ()
        return Script(self.script).run(
            f'exec 9<"{self.tmp}/answers"; export MAIN=$$; EXISTING_CTID={OLD}; {code}', vars=VARS + color,
            stubs={**STUBS, **(stubs or {})}, env={**base, **env},
            paths={"/etc/pve/lxc": self.tmp / "lxc", "/root/": f"{self.tmp}/root/", "</dev/tty": "<&9"})

    def there(self):
        return sorted(f.stem for f in (self.tmp / "lxc").glob("*.conf"))

    def assertUntouched(self, r):
        """The old container was never stopped, signed out or deleted, and nothing half-built is left."""
        self.assertNotEqual(r.rc, 0, r)
        self.assertEqual(self.there(), [OLD], r)
        for call in r.calls:
            self.assertNotRegex(call, rf"^pct (stop|destroy) {OLD}\b", r)
            self.assertNotRegex(call, rf"^pct exec {OLD} .*(uninstall|logout)", r)


class Shared:
    """What both scripts must do."""

    def test_reinstall_deletes_the_old_one_last(self):
        r = self.go("action_reinstall")
        self.assertEqual((r.rc, self.there()), (0, [NEW]), r)
        first = next(i for i, c in enumerate(r.calls) if c.startswith((f"pct stop {OLD}", f"pct destroy {OLD}")))
        self.assertLess(next(i for i, c in enumerate(r.calls) if self.up in c), first, r)

    def test_reinstall_offline_keeps_the_old_one(self):
        r = self.go("action_reinstall", OFFLINE="1")
        self.assertUntouched(r)
        self.assertIn("[FAIL]", r.err)

    def test_reinstall_that_fails_halfway_keeps_the_old_one(self):
        for step in ("start*", "*getent*", "*install -y*", f"*{self.up}*"):
            with self.subTest(step):
                self.assertUntouched(self.go("action_reinstall", FAIL=step, WHY="no"))

    def test_reinstall_never_deletes_a_container_it_did_not_create(self):
        self.write(f"lxc/{NEW}.conf", "hostname: other\n")
        r = self.go("action_reinstall")
        self.assertNotEqual(r.rc, 0, r)
        self.assertEqual(self.there(), [OLD, NEW], r)

    def test_a_stopped_or_cut_off_reinstall_keeps_the_old_one(self):
        # The script itself gets the signal while the new container installs
        pct = 'case "$*" in *"install -y"*) kill -$SIG $MAIN ;; esac\n' + PCT
        for sig in ("INT", "HUP", "TERM"):
            with self.subTest(sig):
                self.assertUntouched(self.go("action_reinstall", stubs={"pct": pct}, SIG=sig, FAIL="*install -y*"))
            with self.subTest(sig, at="clean-up"):   # the build failed and the signal comes as the clean-up starts
                r = self.go(f'NEW_CTID={NEW}; echo x > "$LXC/{NEW}.conf"; undo_on\n'
                            f'local() {{ unset -f local; : > "$LXC/hit"; kill -{sig} $$; }}\n'
                            'false')
                (self.tmp / "lxc/hit").unlink()
                self.assertUntouched(r)

    def test_a_session_cut_off_while_pct_creates_leaves_nothing_behind(self):
        # pct finishes the container on its own; the script must live on to know about it
        pct = 'case "$1" in create) kill -HUP $MAIN ;; esac\n' + PCT
        self.assertUntouched(self.go("action_reinstall", stubs={"pct": pct}, FAIL="start*"))

    def test_deleting_the_old_one_survives_a_cut_off_session(self):
        pct = f'case "$*" in "stop {OLD}") kill -HUP $MAIN ;; esac\n' + PCT
        r = self.go("action_reinstall", stubs={"pct": pct})
        self.assertEqual((r.rc, self.there()), (0, [NEW]), r)

    def test_protected_or_locked_is_refused_before_anything_stops(self):
        for line in ("protection: 1", "lock: backup"):
            for action in ("action_reinstall", "action_uninstall"):
                with self.subTest(line, action=action):
                    self.conf.write_text(f"hostname: x\n{line}\n")
                    r = self.go(action)
                    self.assertUntouched(r)
                    self.assertIn("[FAIL]", r.err)

    def test_a_snapshot_section_is_no_lock(self):
        self.conf.write_text("hostname: x\nprotection: 0\n\n[before]\nprotection: 1\nlock: backup\n")
        r = self.go(f"check_removable {OLD}")
        self.assertEqual(r.rc, 0, r)

    def test_uninstall_shows_why_it_could_not_delete(self):
        r = self.go("action_uninstall", FAIL="destroy*", WHY="storage is busy")
        self.assertNotEqual(r.rc, 0)
        self.assertIn("storage is busy", r.err)
        self.assertIn("[FAIL]", r.err)

    def test_uninstall_deletes_and_no_answer_does_not(self):
        r = self.go("action_uninstall", answers="n\n")
        self.assertEqual((r.rc, self.there()), (0, [OLD]), r)
        r = self.go("action_uninstall", answers="y\n")
        self.assertEqual((r.rc, self.there()), (0, []), r)

    def test_update_that_cannot_read_the_packages_fails(self):
        inside = {"pct": 'if [[ "$*" == *"bash -c"* ]]; then shift 3; exec "$@"; fi\n' + PCT,
                  "apt": 'case "$*" in *update*) exit 100 ;; esac',
                  "apt-get": 'case "$*" in *update*) exit 100 ;; esac'}
        r = self.go("action_update", stubs=inside)
        self.assertNotEqual(r.rc, 0, r)
        self.assertIn("[FAIL]", r.err)
        self.assertNotIn("[ OK ]", r.out)

    def test_update_tells_newer_from_nothing_newer(self):
        self.assertIn("lready the newest", self.go("action_update").out)
        out = self.go("action_update", NEWER="2.0").out
        self.assertNotIn("lready the newest", out)
        self.assertIn("2.0", out)


class Cloudflared(Shared, Tunnel):
    script, answers, up = "apps/setup-cloudflared.sh", f"y\n{TOKEN}\n", "cloudflared service install"

    def test_reinstall_with_a_bad_token_keeps_the_old_one(self):
        self.assertUntouched(self.go("action_reinstall", answers="y\nhello\n"))

    def test_reinstall_without_a_token_is_cancelled(self):
        r = self.go("action_reinstall", answers="y\n\n")
        self.assertEqual(r.rc, 0, r.text)
        self.assertIn("No token given", r.text)
        self.assertEqual(self.there(), [OLD])

    def test_refused_token_says_why_without_showing_it(self):
        r = self.go("EXISTING_CTID=; action_install", FAIL="*service install*", CF_TOKEN=TOKEN,
                    WHY=f"Provided Tunnel token is not valid: {TOKEN}")
        self.assertNotEqual(r.rc, 0)
        self.assertIn("token is not valid", r.text)
        self.assertIn("[FAIL]", r.err)
        self.assertNotIn(TOKEN, r.text)

    def test_install_says_when_there_is_no_network_or_package(self):
        for step in ("*getent*", "*install -y*"):
            with self.subTest(step):
                (self.tmp / "lxc" / f"{NEW}.conf").unlink(missing_ok=True)
                r = self.go("EXISTING_CTID=; action_install", FAIL=step, RC="100", CF_TOKEN=TOKEN)
                self.assertNotEqual(r.rc, 0)
                self.assertIn("[FAIL]", r.err)

    def test_the_whole_dashboard_command_is_a_token(self):
        for text in (f"sudo cloudflared service install {TOKEN}", f"cloudflared tunnel run --token {TOKEN} ", TOKEN):
            with self.subTest(text):
                (self.tmp / "lxc" / f"{NEW}.conf").unlink(missing_ok=True)
                r = self.go("EXISTING_CTID=; action_install", CF_TOKEN=text)
                self.assertEqual(r.rc, 0, r)
                self.assertIn(f"pct exec {NEW} -- cloudflared service install {TOKEN}", r.calls)

    def test_install_skips_an_id_that_a_vm_uses(self):
        self.conf.unlink()          # 110 is a VM now: pct does not know it, pvesh does
        r = self.go("EXISTING_CTID=; action_install", CF_TOKEN=TOKEN)
        self.assertEqual((r.rc, self.there()), (0, [NEW]), r)


def status(state="Running", allowed=(), primary=()):
    me = "100.64.0.5/32"
    return json.dumps({"BackendState": state, "Self": {"TailscaleIPs": ["100.64.0.5"], "AllowedIPs": [me, *allowed],
                                                       "PrimaryRoutes": list(primary)}}, indent=1)


class Tailscale(Shared, Tunnel):
    script, answers, up = "apps/setup-tailscale.sh", "y\n\n", "tailscale up"
    route = "10.9.8.0/24"

    def test_reinstall_without_a_subnet_keeps_the_old_one(self):
        self.assertUntouched(self.go("action_reinstall", NO_SUBNET="1"))

    def test_reinstall_waits_until_the_route_is_saved(self):
        self.assertUntouched(self.go("action_reinstall", answers="y\n"))

    def test_reinstall_keeps_the_old_one_while_the_new_route_is_not_approved(self):
        mine = '"AllowedIPs": ["100.64.0.6/32"]'
        r = self.go("action_reinstall", answers="y\n\n\ny\n", MINE=mine)     # Enter, Enter, y, then cut off
        self.assertUntouched(r)
        self.assertEqual(r.err.count("Not approved yet"), 3, r)
        r = self.go("action_reinstall", answers="y\n\nDELETE\n", MINE=mine)
        self.assertEqual((r.rc, self.there()), (0, [NEW]), r)

    def test_main_menu_status_follows_the_sign_in(self):
        for state, good in (("Running", True), ("NeedsLogin", False), ("Stopped", False), ("", False)):
            with self.subTest(state):
                r = self.go("menu_status", STATE=status(state) if state else "")
                self.assertEqual(r.rc, 0, r)
                self.assertEqual("[ OK ]" in r.out, good, r)

    def test_a_route_that_waits_for_approval_is_shown(self):
        r = self.go("action_status", STATE=status(), PREFS=json.dumps({"AdvertiseRoutes": [self.route]}))
        self.assertIn(f"{self.route} advertised but NOT approved", r.err)
        self.assertIn("Edit route settings", r.out)

    def test_an_approved_route_is_shown(self):
        for prefs in (json.dumps({"AdvertiseRoutes": [self.route]}), ""):   # "": debug prefs gave nothing
            for primary in ((self.route,), ()):
                with self.subTest(prefs=prefs, primary=primary):
                    r = self.go("action_status", STATE=status(allowed=[self.route], primary=primary), PREFS=prefs)
                    self.assertIn(f"{self.route} (approved)", r.out)
                    self.assertNotIn("NOT approved", r.err)

    def test_no_route_at_all(self):
        r = self.go("action_status", STATE=status(), PREFS=json.dumps({"AdvertiseRoutes": None}))
        self.assertEqual(r.rc, 0, r)
        self.assertIn("No subnet routes", r.out)


if __name__ == "__main__":
    unittest.main()
