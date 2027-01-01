#!/usr/bin/env python3
# Purpose: Checks setup-claudeubuntu.sh: fixed VM address, saved settings, desktop port and stream modes
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_setup_claudeubuntu.py
# =============================================================================

import hashlib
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

    def go(self, try_, got=DHCP, ip="", gw="192.0.2.1", yes=0):
        """Answer the questions with ip (default: the current one) and gw; try_ is what `netplan try` does."""
        code = (f'ask(){{ case "$1" in "Static IP") echo "{ip}" | grep . || echo "$2" ;; Gateway) echo "{gw}" ;;'
                f' *) echo "$2" ;; esac; }}\nconfirm(){{ return {yes}; }}\ndo_static_ip')
        shown = ip or "192.0.2.50"
        stubs = {"netplan": f'case "$1" in get) cat <<"X"\n{got}X\n;; try) {try_} ;; apply) {self.apply} ;; esac', "ping": "exit 1",
                 "ip": 'case "$*" in "route show default") echo "default via 192.0.2.1 dev eth9 proto dhcp" ;;\n'
                       f' *) if [[ -e "{self.new}" ]]; then a={shown}; else a=192.0.2.50; fi\n'
                       '   echo "2: eth9    inet $a/24 brd 192.0.2.255 scope global dynamic eth9" ;; esac'}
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
        r = self.go(self.accept, ip="192.0.2.200")
        self.assertEqual(r.rc, 0, r)
        text = self.new.read_text()
        for part in ("addresses: [192.0.2.200/24]", "via: 192.0.2.1", "macaddress: aa:bb", "192.0.2.1, 1.1.1.1"):
            self.assertIn(part, text)
        self.assertEqual(stat.S_IMODE(self.new.stat().st_mode), 0o600)
        backup = next((self.tmp / "root").iterdir())
        self.assertEqual((backup / self.old.name).read_text(), DHCP)
        self.assertNotIn("netplan apply", r.calls)

    def test_reverted_with_the_current_address_puts_the_old_files_back(self):
        self.assertUndone(self.go(self.revert, gw="192.0.2.111"))

    def test_rejected_settings_put_the_old_files_back(self):
        self.assertUndone(self.go("exit 78", gw="192.0.2.111"))

    def test_a_lost_session_puts_the_old_files_back(self):
        self.assertUndone(self.go("kill -HUP $PPID; sleep 0.3"))

    def test_a_second_signal_does_not_stop_the_way_back(self):
        self.apply = f'kill -HUP $$ $PPID; kill -INT $PPID; touch "{self.tmp}/applied"'
        self.assertUndone(self.go("kill -HUP $PPID; sleep 0.3"))
        self.assertTrue((self.tmp / "applied").exists())

    def test_an_earlier_fixed_address_comes_back(self):
        old = self.write("netplan/01-static.yaml", "earlier\n")
        self.old.unlink()
        r = self.go(self.revert, ip="192.0.2.200")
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
            "RC_SERVICE_FILE", "CONF_FILE", "SLEEP_TARGETS", "SELKIES_REPO", "SELKIES_SERVICE", "SELKIES_SERVICE_FILE",
            "SELKIES_PW_FILE", "SELKIES_PORT", "SELKIES_MAX_KBPS"]

    def setUp(self):
        super().setUp()
        (self.tmp / "home").mkdir()
        (self.tmp / "systemd").mkdir()
        self.yaml = self.tmp / "home/.vnc/kasmvnc.yaml"

    def go(self, code, env=None, stubs=None):
        return Script(CLAUDE).run(
            f'user_home(){{ echo "{self.tmp}/home"; }}\nas_user(){{ return 1; }}\n' + code, vars=self.VARS, env=env,
            stubs={"systemctl": ":", "sleep": ":", "chown": ":", "getent": "exit 2", "hostname": "echo 10.0.0.9",
                   "dpkg-query": "exit 1", **(stubs or {})},
            paths={"/etc/systemd/system": self.tmp / "systemd", "/etc/claude-rc.conf": self.tmp / "rc.conf",
                   "/etc/claude-desktop": self.tmp / "claude-desktop"})

    def conf(self):
        self.write("rc.conf", 'CLAUDE_USER="bob"\nCLAUDE_WORKDIR="/"\nCLAUDE_STREAM="quality"\n')

    def service(self):
        self.write("systemd/claude-rc.service",
                   "[Service]\nUser=ann\nWorkingDirectory=/srv/x\nExecStart=/usr/bin/tmux new-session -d 'claude remote-control'\n")

    SHOW = 'load_conf; echo "${CLAUDE_USER:-}|${CLAUDE_WORKDIR:-}"'

    def test_settings_come_from_the_old_service_when_nothing_is_saved(self):
        self.service()
        self.assertEqual(self.go(self.SHOW).out, "ann|/srv/x\n")

    def test_saved_settings_win_over_the_service(self):
        self.service()
        self.conf()
        self.assertEqual(self.go(self.SHOW).out, "bob|/\n")

    def test_status_works_without_any_user_to_guess(self):
        r = self.go("do_status", env={"SUDO_USER": ""})
        self.assertEqual(r.rc, 0, r)
        self.assertIn("Settings        none", r.out)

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

    def test_the_main_menu_shows_the_port_in_use(self):
        self.conf()
        self.write("systemd/claude-desktop.service")
        self.write("home/.vnc/kasmvnc.yaml", "network:\n  websocket_port: 9444\n")
        self.assertIn("https://10.0.0.9:9444", self.go("desktop_summary").out)

    def test_a_first_install_uses_the_standard_port(self):
        self.conf()
        self.go("load_conf; write_kasm_config")
        self.assertIn("websocket_port: 8444", self.yaml.read_text())

    def test_stream_modes(self):
        self.conf()
        self.write("systemd/claude-desktop.service")
        # Balanced is the one mode without scroll detection, which makes moving pages choppy
        want = {"performance": (30, 3, 6, "false", "true"), "balanced": (30, 5, 7, "false", "false"),
                "quality": (60, 5, 6, "true", "true")}
        for mode, (fps, low, high, panel, scroll) in want.items():
            with self.subTest(mode):
                self.go(f"set_streaming {mode}")
                text = self.yaml.read_text()
                for part in (f"max_frame_rate: {fps}\n", f"min_quality: {low}\n", f"max_quality: {high}\n",
                             f"override_kasm_server_settings: {panel}\n",
                             f"detect_vertical_scrolling: {scroll}\n"):
                    self.assertIn(part, text)
                self.assertIn(f'CLAUDE_STREAM="{mode}"', (self.tmp / "rc.conf").read_text())


class Selkies(TempCase):
    """The same desktop at a second address."""
    VARS, go, conf = Settings.VARS, Settings.go, Settings.conf

    def setUp(self):
        super().setUp()
        (self.tmp / "home").mkdir()
        (self.tmp / "systemd").mkdir()
        self.yaml = self.tmp / "home/.vnc/kasmvnc.yaml"
        self.conf()
        self.unit = self.tmp / "systemd/claude-selkies.service"

    def test_it_shows_the_screen_of_the_desktop_service(self):
        r = self.go("load_conf; write_selkies_service")
        self.assertEqual(r.rc, 0, r)
        text = self.unit.read_text()
        for part in ("BindsTo=claude-desktop.service\n", "After=claude-desktop.service\n", "User=bob\n",
                     "Environment=DISPLAY=:1\n", " --https-port=8445 ", f" --basic-auth-password-file={self.tmp}/claude-desktop/selkies.pw ",
                     " --video-bitrate=6000,100-6000\n", "WantedBy=claude-desktop.service\n"):
            self.assertIn(part, text)
        self.assertNotIn("%", text)   # systemd reads % as its own
        self.assertIn("systemctl enable claude-selkies", r.calls)
        self.assertIn("systemctl restart claude-selkies", r.calls)

    def test_a_custom_port_stays(self):
        self.go("load_conf; write_selkies_service", env={"CLAUDE_SELKIES_PORT": "9445"})
        self.assertIn(" --https-port=9445 ", self.unit.read_text())
        self.assertEqual(self.go('load_conf; echo "$SELKIES_PORT"').out, "9445\n")

    def test_a_new_screen_starts_selkies_again(self):
        self.write("systemd/claude-desktop.service")
        self.write("systemd/claude-selkies.service", "ExecStart=/usr/bin/selkies --https-port=8445 x\n")
        r = self.go("set_streaming balanced")
        self.assertEqual(r.rc, 0, r)
        self.assertGreater(r.calls.index("systemctl restart claude-selkies"), r.calls.index("systemctl restart claude-desktop"))

    def test_the_main_menu_shows_its_address_while_it_runs(self):
        self.write("systemd/claude-desktop.service")
        self.write("systemd/claude-selkies.service", "ExecStart=/usr/bin/selkies --public --https-port=9445 --x\n")
        self.assertIn("https://10.0.0.9:9445", self.go("desktop_summary").out)

    def test_the_password_is_kept_for_its_user_only(self):
        r = self.go("CLAUDE_USER=bob; save_selkies_password 'a b$c'")
        self.assertEqual(r.rc, 0, r)
        f = self.tmp / "claude-desktop/selkies.pw"
        self.assertEqual(f.read_text(), "a b$c\n")
        self.assertEqual(stat.S_IMODE(f.stat().st_mode), 0o600)
        self.assertIn(f"chown bob: {f}", r.calls)

    # Selkies installed, and its address answers
    READY = {"dpkg-query": "printf 2.3.1-1", "curl": ":"}
    ALONE = "ExecStart=/usr/bin/selkies session --session xfce --public --https-port=9445 --x\n"

    def alone(self, unit=True):
        """Saved settings of an install where Selkies runs the desktop alone."""
        self.write("rc.conf", 'CLAUDE_USER="bob"\nCLAUDE_WORKDIR="/"\nCLAUDE_STREAM="quality"\nCLAUDE_SCREEN="selkies"\n')
        self.write("claude-desktop/selkies.pw", "secret\n")
        return self.write("systemd/claude-desktop.service", self.ALONE) if unit else None

    def saved(self):
        return (self.tmp / "rc.conf").read_text()

    def test_alone_selkies_is_the_desktop_service(self):
        self.alone(unit=False)
        self.write("systemd/claude-selkies.service", "old")
        r = self.go("load_conf; write_desktop", stubs=self.READY)
        self.assertEqual(r.rc, 0, r)
        desk = (self.tmp / "systemd/claude-desktop.service").read_text()
        # the account's own desktop settings: Selkies' separate copy hides the icon theme and the menu icons
        self.assertIn("ExecStart=/usr/bin/selkies session --session xfce --quarantine-xdg=off --public --https-port=8445 ", desk)
        self.assertIn(" --video-bitrate=6000,100-6000\n", desk)
        self.assertNotIn("vncserver", desk)
        self.assertNotIn("%", desk)
        self.assertFalse(self.unit.exists())   # it would show a screen that is gone
        self.assertGreater(r.calls.index("systemctl restart claude-desktop"), r.calls.index("systemctl stop claude-desktop"))

    def test_turning_kasmvnc_on_again_brings_both_addresses_back(self):
        self.alone()
        r = self.go("set_screen kasmvnc", stubs=self.READY)
        self.assertEqual(r.rc, 0, r)
        self.assertIn("ExecStart=/usr/bin/vncserver :1\n", (self.tmp / "systemd/claude-desktop.service").read_text())
        self.assertIn("ExecStart=/usr/bin/selkies --public ", self.unit.read_text())
        self.assertNotIn("quarantine", self.unit.read_text())   # there KasmVNC makes the desktop
        self.assertIn('CLAUDE_SCREEN="kasmvnc"', self.saved())

    def test_selkies_that_does_not_answer_alone_gives_kasmvnc_back(self):
        self.write("systemd/claude-desktop.service", "ExecStart=/usr/bin/vncserver :1\n")
        self.write("claude-desktop/selkies.pw", "secret\n")
        r = self.go("set_screen selkies", stubs={**self.READY, "curl": "exit 7"})
        self.assertNotEqual(r.rc, 0, r)
        self.assertIn("Going back to KasmVNC", r.err)
        self.assertIn("ExecStart=/usr/bin/vncserver :1\n", (self.tmp / "systemd/claude-desktop.service").read_text())
        self.assertTrue(self.unit.exists())
        self.assertIn('CLAUDE_SCREEN="kasmvnc"', self.saved())

    def test_the_switch_waits_for_selkies_to_be_set_up(self):
        unit = self.write("systemd/claude-desktop.service", "ExecStart=/usr/bin/vncserver :1\n")
        r = self.go("set_screen selkies", stubs=self.READY)   # no password saved for it yet
        self.assertNotEqual(r.rc, 0, r)
        self.assertIn("Run Install first", r.err)
        self.assertEqual(unit.read_text(), "ExecStart=/usr/bin/vncserver :1\n")
        self.assertFalse([c for c in r.calls if c.startswith("systemctl")], r.calls)

    def test_a_stream_mode_never_turns_kasmvnc_on(self):
        unit = self.alone()
        r = self.go("set_streaming balanced", stubs=self.READY)
        self.assertEqual(r.rc, 0, r)
        self.assertEqual(unit.read_text(), self.ALONE)
        self.assertIn('CLAUDE_STREAM="balanced"', self.saved())
        self.assertIn('CLAUDE_SCREEN="selkies"', self.saved())

    def test_alone_its_port_and_address_are_kept(self):
        self.alone()
        self.assertEqual(self.go('load_conf; echo "$SELKIES_PORT"').out, "9445\n")
        self.assertIn("https://10.0.0.9:9445", self.go("desktop_summary").out)

    def test_an_install_from_before_the_switch_keeps_kasmvnc(self):
        self.go("load_conf; save_conf")
        self.assertIn('CLAUDE_SCREEN="kasmvnc"', self.saved())

    CURL = r'''out=""; url=""
while (($#)); do case "$1" in -o|-fsSLo) out="$2"; shift ;; -w) shift ;; -*) ;; *) url="$1" ;; esac; shift; done
case "$url" in
    */releases/latest) printf 'https://github.com/selkies-project/selkies/releases/tag/9.9.9' ;;
    */9.9.9/SHA256SUMS) printf '%s *selkies-9.9.9-amd64.deb\n0000  selkies-9.9.9-arm64.deb\n' "$SUM" > "$out" ;;
    */9.9.9/selkies-9.9.9-amd64.deb) printf 'package' > "$out" ;;
    *) exit 22 ;;
esac'''
    def get(self, sum_, installed=""):
        stubs = {"curl": self.CURL, "apt-get": ":", "dpkg": "echo amd64",
                 "dpkg-query": f'[[ -n "{installed}" ]] && printf %s "{installed}" || exit 1'}
        return Script(CLAUDE).run("add_selkies", vars=self.VARS, stubs=stubs, env={"SUM": sum_})

    def test_the_package_the_release_lists_is_installed(self):
        r = self.get(hashlib.sha256(b"package").hexdigest())
        self.assertEqual(r.rc, 0, r)
        self.assertTrue([c for c in r.calls if c.startswith("apt-get install") and c.endswith("/selkies-9.9.9-amd64.deb")], r.calls)

    def test_another_file_is_never_installed(self):
        r = self.get("0" * 64)
        self.assertNotEqual(r.rc, 0, r)
        self.assertIn("not the file the release lists", r.out)
        self.assertFalse([c for c in r.calls if c.startswith("apt-get")], r.calls)

    def test_the_newest_release_is_not_downloaded_again(self):
        r = self.get("0" * 64, installed="9.9.9-1")
        self.assertEqual(r.rc, 0, r)
        self.assertFalse([c for c in r.calls if "SHA256SUMS" in c or c.startswith("apt-get")], r.calls)


if __name__ == "__main__":
    unittest.main()
