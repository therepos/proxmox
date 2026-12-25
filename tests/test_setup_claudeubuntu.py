#!/usr/bin/env python3
# Purpose: Checks setup-claudeubuntu.sh: fixed VM address, saved settings, desktop port and stream modes
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_setup_claudeubuntu.py
# =============================================================================

import stat
import unittest

from harness import Script, TempCase

CLAUDE = "apps/setup-claudeubuntu.sh"
DHCP = "network:\n  version: 2\n  ethernets:\n    eth9:\n      dhcp4: true\n"


class StaticIp(TempCase):
    accept = 'echo "Configuration accepted."'
    # netplan exits 0 after a revert too
    revert = 'echo "Reverting."; exit 0'

    def setUp(self):
        super().setUp()
        self.old = self.write("netplan/50-cloud-init.yaml", DHCP)
        self.write("net/eth9/address", "aa:bb\n")
        self.new = self.tmp / "netplan/01-static.yaml"
        for d in ("root", "cloud"):
            (self.tmp / d).mkdir()

    apply = ":"

    def go(self, try_, got=DHCP, ip="", gw="192.168.77.1", yes=0):
        """Answer the questions with ip (default: the current one) and gw; try_ is what `netplan try` does."""
        code = (f'ask(){{ case "$1" in "Static IP") echo "{ip}" | grep . || echo "$2" ;; Gateway) echo "{gw}" ;;'
                f' *) echo "$2" ;; esac; }}\nconfirm(){{ return {yes}; }}\ndo_static_ip')
        shown = ip or "192.168.77.50"
        stubs = {"netplan": f'case "$1" in get) cat <<"X"\n{got}X\n;; try) {try_} ;; apply) {self.apply} ;; esac', "ping": "exit 1",
                 "ip": 'case "$*" in "route show default") echo "default via 192.168.77.1 dev eth9 proto dhcp" ;;\n'
                       f' *) if [[ -e "{self.new}" ]]; then a={shown}; else a=192.168.77.50; fi\n'
                       '   echo "2: eth9    inet $a/24 brd 192.168.77.255 scope global dynamic eth9" ;; esac'}
        paths = {"/etc/netplan": self.tmp / "netplan", "/root/netplan": f"{self.tmp}/root/netplan",
                 "/sys/class/net": self.tmp / "net", "/etc/cloud/cloud.cfg.d": self.tmp / "cloud",
                 "</dev/tty": "</dev/null"}
        return Script(CLAUDE).run(code, stubs=stubs, paths=paths)

    def assertUndone(self, r):
        self.assertNotEqual(r.rc, 0, r)
        self.assertNotIn("Static IP 192", r.out)
        self.assertEqual([f.name for f in (self.tmp / "netplan").iterdir()], [self.old.name], r)
        self.assertEqual(self.old.read_text(), DHCP)
        self.assertEqual(r.calls[-1], "netplan apply")

    def test_accepted_address_is_kept(self):
        r = self.go(self.accept, ip="192.168.77.200")
        self.assertEqual(r.rc, 0, r)
        text = self.new.read_text()
        for part in ("addresses: [192.168.77.200/24]", "via: 192.168.77.1", "macaddress: aa:bb", "192.168.77.1, 1.1.1.1"):
            self.assertIn(part, text)
        self.assertEqual(stat.S_IMODE(self.new.stat().st_mode), 0o600)
        backup = next((self.tmp / "root").iterdir())
        self.assertEqual((backup / self.old.name).read_text(), DHCP)
        self.assertNotIn("netplan apply", r.calls)

    def test_reverted_with_the_current_address_puts_the_old_files_back(self):
        self.assertUndone(self.go(self.revert, gw="192.168.77.111"))

    def test_rejected_settings_put_the_old_files_back(self):
        self.assertUndone(self.go("exit 78", gw="192.168.77.111"))

    def test_a_lost_session_puts_the_old_files_back(self):
        self.assertUndone(self.go("kill -HUP $PPID; sleep 0.3"))

    def test_a_second_signal_does_not_stop_the_way_back(self):
        self.apply = f'kill -HUP $$ $PPID; kill -INT $PPID; touch "{self.tmp}/applied"'
        self.assertUndone(self.go("kill -HUP $PPID; sleep 0.3"))
        self.assertTrue((self.tmp / "applied").exists())

    def test_an_earlier_fixed_address_comes_back(self):
        old = self.write("netplan/01-static.yaml", "earlier\n")
        self.old.unlink()
        r = self.go(self.revert, ip="192.168.77.200")
        self.assertNotEqual(r.rc, 0, r)
        self.assertEqual(old.read_text(), "earlier\n")

    def test_no_answer_changes_nothing(self):
        r = self.go(self.accept, yes=1)
        self.assertEqual(r.rc, 0, r)
        self.assertEqual(list((self.tmp / "root").iterdir()), [])
        self.assertTrue(self.old.exists())

    def test_a_second_network_is_never_dropped(self):
        second = self.write("netplan/60-nic2.yaml", "second\n")
        for extra in ("    eth10:\n      dhcp4: true\n", "  bridges:\n    br0:\n      interfaces: [eth9]\n"):
            with self.subTest(extra):
                r = self.go(self.accept, got=DHCP + extra)
                self.assertNotEqual(r.rc, 0, r)
                self.assertTrue(self.old.exists() and second.exists())
                self.assertFalse(self.new.exists())


class Settings(TempCase):
    VARS = ["DESKTOP_PORT", "DESKTOP_SERVICE", "DESKTOP_SERVICE_FILE", "STREAM_DEFAULT", "CONN_LOG", "DESKTOP_DISPLAY",
            "SERVICE_NAME", "SERVICE_FILE", "CONF_FILE", "SLEEP_TARGETS"]

    def setUp(self):
        super().setUp()
        (self.tmp / "home").mkdir()
        (self.tmp / "systemd").mkdir()
        self.yaml = self.tmp / "home/.vnc/kasmvnc.yaml"

    def go(self, code, env=None):
        return Script(CLAUDE).run(
            f'user_home(){{ echo "{self.tmp}/home"; }}\nas_user(){{ return 1; }}\n' + code, vars=self.VARS, env=env,
            stubs={"systemctl": ":", "sleep": ":", "chown": ":", "getent": "exit 2", "hostname": "echo 10.0.0.9",
                   "dpkg-query": "exit 1"},
            paths={"/etc/systemd/system": self.tmp / "systemd", "/etc/claude-rc.conf": self.tmp / "rc.conf"})

    def conf(self):
        self.write("rc.conf", 'CLAUDE_USER="bob"\nCLAUDE_WORKDIR="/"\nCLAUDE_RC_NAME="Srv"\nCLAUDE_STREAM="quality"\n')

    def service(self, command="claude remote-control --name Box; true"):
        self.write("systemd/claude-rc.service",
                   f"[Service]\nUser=ann\nWorkingDirectory=/srv/x\nExecStart=/usr/bin/tmux new-session -d '{command}'\n")

    SHOW = 'load_conf; echo "${CLAUDE_USER:-}|${CLAUDE_WORKDIR:-}|${CLAUDE_RC_NAME:-}"'

    def test_settings_come_from_the_service_when_nothing_is_saved(self):
        self.service()
        self.assertEqual(self.go(self.SHOW).out, "ann|/srv/x|Box\n")

    def test_saved_settings_win_over_the_service(self):
        self.service()
        self.conf()
        self.assertEqual(self.go(self.SHOW).out, "bob|/|Srv\n")

    def test_a_service_without_a_name_does_not_end_the_script(self):
        self.service("claude remote-control")
        r = self.go(self.SHOW)
        self.assertEqual((r.rc, r.out), (0, "ann|/srv/x|\n"), r)

    def test_status_works_without_any_user_to_guess(self):
        r = self.go("do_status", env={"SUDO_USER": ""})
        self.assertEqual(r.rc, 0, r)
        self.assertIn("not set up", r.out)

    def test_a_custom_port_survives_a_new_stream_mode(self):
        self.conf()
        self.go("load_conf; write_kasm_config", env={"CLAUDE_DESKTOP_PORT": "9444"})
        self.assertIn("websocket_port: 9444", self.yaml.read_text())
        self.write("systemd/claude-desktop.service")
        r = self.go("set_streaming balanced")
        self.assertEqual(r.rc, 0, r)
        self.assertIn("websocket_port: 9444", self.yaml.read_text())
        self.go("load_conf; write_kasm_config", env={"CLAUDE_DESKTOP_PORT": "9555"})
        self.assertIn("websocket_port: 9555", self.yaml.read_text())

    def test_a_first_install_uses_the_standard_port(self):
        self.conf()
        self.go("load_conf; write_kasm_config")
        self.assertIn("websocket_port: 8444", self.yaml.read_text())

    def test_stream_modes(self):
        self.conf()
        self.write("systemd/claude-desktop.service")
        want = {"performance": (30, 3, 6, "false"), "balanced": (30, 5, 7, "false"), "quality": (60, 5, 6, "true")}
        for mode, (fps, low, high, panel) in want.items():
            with self.subTest(mode):
                self.go(f"set_streaming {mode}")
                text = self.yaml.read_text()
                for part in (f"max_frame_rate: {fps}\n", f"min_quality: {low}\n", f"max_quality: {high}\n",
                             f"override_kasm_server_settings: {panel}\n"):
                    self.assertIn(part, text)
                self.assertIn(f'CLAUDE_STREAM="{mode}"', (self.tmp / "rc.conf").read_text())


class RemoteControlState(unittest.TestCase):
    def state(self, pane, session=0):
        return Script(CLAUDE).run('as_user(){ shift; "$@"; }; rc_state bob', vars=["TMUX_SESSION"], stubs={
            "tmux": f'case "$1" in has-session) exit {session} ;; capture-pane) printf "{pane}" ;; esac'}).out.strip()

    def test_the_last_line_decides(self):
        for pane, want in (("Connected", "connected"), ("Connected\\nReconnecting", "not-connected"),
                           ("Disconnected", "not-connected"), ("Reconnecting\\nConnected", "connected")):
            with self.subTest(pane):
                self.assertEqual(self.state(pane), want)

    def test_no_session(self):
        self.assertEqual(self.state("", 1), "not-running")


if __name__ == "__main__":
    unittest.main()
