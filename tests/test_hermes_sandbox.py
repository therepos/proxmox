#!/usr/bin/env python3
# Purpose: Tests for hermes-sandbox: removing it, its firewall, its addresses and its Chrome
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_hermes_sandbox.py
# =============================================================================

import subprocess
import unittest

from harness import Script, TempCase

SCRIPT = "apps/hermes-sandbox.sh"
VARS = ("VM_NAME", "BRIDGE", "HERMES_HOSTNAME", "HERMES_DATA", "HERMES_KEY", "HERMES_KEY_IN", "CDP_PORT", "IMG_RELEASE",
        "IMG_FILE", "HOST_IP", "CTID", "VMID", "SETTINGS_BACK")
NET = 'HOST_IP=192.168.222.2; PREFIX=24; GW=192.168.222.1; NET_CIDR=192.168.222.0/24; HERMES_IP=192.168.222.30; '
# Runs a command "in" the container on the temp files; docker is a stub of its own.
PCT = '''case "$1" in
  exec) shift 3; exec "$@" ;;
  status) echo "status: $(cat "$STATE/ct")" ;;
  start) echo running > "$STATE/ct" ;;
  config) cat "$STATE/ct.conf" ;;
  listsnapshot) cat "$STATE/snaps" 2>/dev/null ;;
esac'''
DOCKER = '''case "$1" in
  ps) [ "$(cat "$STATE/ct")/$(cat "$STATE/hermes")" != running/running ] || echo abc ;;
  start|restart) [ -e "$STATE/broken" ] || echo running > "$STATE/hermes" ;;
  exec) while [ "$1" != hermes ]; do shift; done ;;
esac'''
IP = '''case "$*" in
  *"addr show"*) echo "2: vmbr0 inet 192.168.222.2/24 scope global vmbr0" ;;
  *"route show default"*) echo "default via 192.168.222.1 dev vmbr0" ;;
  *"route get"*) echo "1.1.1.1 via 192.168.222.1 dev eth0 src 192.168.222.30 uid 0" ;;
esac'''


class SandboxCase(TempCase):
    def setUp(self):
        super().setUp()
        self.write("pve/.version")
        self.write("pve/lxc/101.conf", "hostname: hermes\n")
        self.vm = self.write("pve/qemu-server/220.conf",
                             "ciuser: toor\nipconfig0: ip=192.168.222.250/24,gw=192.168.222.1\nname: hermes-sb\n")
        (self.tmp / "pve/firewall").mkdir()
        (self.tmp / "ssh").mkdir()
        self.write("resolv.conf", "nameserver 192.168.222.53\n")
        self.config = self.write("data/config.yaml",
                                 "terminal:\n  backend: local\nbrowser:\n  cdp_url: http://192.168.222.250:9223\n")
        self.env = self.write("data/.env", "")
        self.write("state/ct", "running\n")
        self.write("state/hermes", "running\n")
        self.write("state/ct.conf", "net0: name=eth0,ip=192.168.222.30/24\n")
        self.tty = self.write("tty", "yes\n")

    def go(self, code, vars=VARS, **stubs):
        paths = {"/etc/pve": self.tmp / "pve", "/etc/resolv.conf": self.tmp / "resolv.conf", "/dev/tty": self.tty,
                 "/opt/hermes/data": self.tmp / "data", "/var/lib/vz": self.tmp / "vz", "/root/.ssh": self.tmp / "ssh"}
        stubs = {"pct": PCT, "docker": DOCKER, "ip": IP, "qm": "", "sleep": "", "ssh": "", "ssh-keygen": "", "pvesm": "",
                 "pve-firewall": "echo Status: enabled/running", "pveversion": "", **stubs}
        return Script(SCRIPT).run("LOG_FILE=log/t; " + code, vars=vars, stubs=stubs, paths=paths,
                                  env={"STATE": str(self.tmp / "state")})

    def assertGone(self, r, gone=True):
        self.assertEqual(any(c.startswith("qm destroy") for c in r.calls), gone, r)


class Uninstall(SandboxCase):
    def test_hermes_lets_go_of_the_sandbox_before_it_is_deleted(self):
        r = self.go("action_uninstall")
        self.assertEqual(r.rc, 0, r)
        self.assertGone(r)
        self.assertNotIn("cdp_url", self.config.read_text())
        self.assertLess(r.calls.index("docker restart hermes"), r.calls.index("qm destroy 220 --purge"))

    def test_a_stopped_hermes_is_started_and_lets_go_first(self):
        for ct in ("running", "stopped"):
            with self.subTest(container=ct):
                self.config.write_text("browser:\n  cdp_url: http://192.168.222.250:9223\n")
                self.write("state/ct", ct + "\n")
                self.write("state/hermes", "exited\n")
                r = self.go("action_uninstall")
                self.assertEqual(r.rc, 0, r)
                self.assertGone(r)
                self.assertNotIn("cdp_url", self.config.read_text())

    def test_the_sandbox_is_kept_when_hermes_does_not_start(self):
        self.write("state/hermes", "exited\n")
        self.write("state/broken")
        r = self.go("action_uninstall")
        self.assertNotEqual(r.rc, 0, r)
        self.assertGone(r, False)
        self.assertIn("cdp_url", self.config.read_text())

    def test_the_sandbox_is_kept_when_the_container_does_not_start(self):
        self.write("state/ct", "stopped\n")
        r = self.go("action_uninstall", pct=PCT.replace("start) echo running", "start) exit 1; echo running"))
        self.assertNotEqual(r.rc, 0, r)
        self.assertGone(r, False)

    def test_a_broken_hermes_that_does_not_use_it_does_not_keep_it(self):
        self.config.write_text("browser:\n  engine: auto\n")
        self.write("state/hermes", "exited\n")
        self.write("state/broken")
        r = self.go("action_uninstall")
        self.assertEqual(r.rc, 0, r)
        self.assertGone(r)

    def test_it_works_when_hermes_is_gone(self):
        (self.tmp / "pve/lxc/101.conf").unlink()
        r = self.go("action_uninstall")
        self.assertEqual(r.rc, 0, r)
        self.assertGone(r)

    def test_anything_but_yes_deletes_nothing(self):
        for answer in ("\n", "y\n", "no\n"):
            self.tty.write_text(answer)
            r = self.go("action_uninstall")
            self.assertEqual(r.rc, 0, r)
            self.assertGone(r, False)
            self.assertIn("cdp_url", self.config.read_text())


class Disconnect(SandboxCase):
    def test_it_works_after_the_vm_is_gone(self):
        self.vm.unlink()
        self.tty.write_text("y\n")
        r = self.go("action_disconnect")
        self.assertEqual(r.rc, 0, r)
        self.assertNotIn("cdp_url", self.config.read_text())

    def test_a_terminal_folder_of_a_vm_that_is_gone_is_dropped(self):
        self.vm.unlink()
        self.config.write_text("terminal:\n  backend: ssh\n  cwd: /home/toor\nbrowser:\n  cdp_url: http://192.168.222.250:9223\n")
        self.env.write_text("TERMINAL_ENV=ssh\nTERMINAL_SSH_HOST=192.168.222.250\nTERMINAL_SSH_USER=toor\n")
        self.tty.write_text("y\n")
        r = self.go("action_disconnect")
        self.assertEqual(r.rc, 0, r)
        self.assertTrue([c for c in r.calls if c.endswith("config set terminal.cwd .")], r)

    def test_with_no_sandbox_at_all_it_says_so(self):
        self.vm.unlink()
        self.config.write_text("browser:\n  engine: auto\n")
        self.assertNotEqual(self.go("action_disconnect").rc, 0)

    def test_enter_changes_nothing(self):
        self.tty.write_text("\n")
        r = self.go("action_disconnect")
        self.assertEqual(r.rc, 0, r)
        self.assertIn("cdp_url", self.config.read_text())

    def test_a_terminal_elsewhere_is_left_alone(self):
        for backend, env in (("docker", ""), ("ssh", "TERMINAL_SSH_HOST=192.168.222.77\n")):
            with self.subTest(backend):
                self.config.write_text(f"terminal:\n  backend: {backend}\nbrowser:\n  cdp_url: http://192.168.222.250:9223\n")
                self.env.write_text(env)
                self.tty.write_text("y\n")
                r = self.go("action_disconnect")
                self.assertEqual(r.rc, 0, r)
                self.assertNotIn("cdp_url", self.config.read_text())
                self.assertFalse([c for c in r.calls if "terminal.backend" in c], r)

    def test_a_terminal_in_the_sandbox_moves_back(self):
        self.config.write_text("terminal:\n  backend: ssh\nbrowser:\n  cdp_url: http://192.168.222.250:9223\n")
        self.env.write_text("TERMINAL_ENV=ssh\nTERMINAL_SSH_HOST=192.168.222.250\n")
        self.tty.write_text("y\n")
        r = self.go("action_disconnect")
        self.assertEqual(r.rc, 0, r)
        self.assertTrue([c for c in r.calls if "config set terminal.backend local" in c], r)
        self.assertIn("TERMINAL_ENV=local", self.env.read_text())


class Reset(SandboxCase):
    def test_only_a_yes_rolls_back(self):
        qm = 'case "$1" in listsnapshot) echo "-> clean" ;; status) echo "status: running" ;; esac'
        for answer, back in (("\n", False), ("n\n", False), ("y\n", True)):
            with self.subTest(repr(answer)):
                self.tty.write_text(answer)
                r = self.go("action_reset", qm=qm)
                self.assertEqual(any(c.startswith("qm rollback") for c in r.calls), back, r)


class HandBuilt(SandboxCase):
    """A sandbox without cloud-init: its user and address come from Hermes' .env, which Hermes can write."""

    def load(self, user, ip):
        self.vm.write_text("name: hermes-sb\n")
        self.env.write_text(f"TERMINAL_SSH_HOST={ip}\nTERMINAL_SSH_USER={user}\n")
        return self.go(NET + "CTID=101; load_existing 220 || { echo \"no [$SB_IP] [$VM_USER]\"; exit 0; }; sb_ssh true")

    def test_plain_settings_are_used(self):
        r = self.load("hermes", "192.168.222.250")
        self.assertEqual((r.rc, r.out), (0, ""), r)
        call = next(c for c in r.calls if c.startswith("ssh "))
        self.assertTrue(call.endswith("-- hermes@192.168.222.250 true"), call)

    def test_a_user_that_is_an_option_never_reaches_ssh(self):
        for user in ("-oProxyCommand=touch /tmp/x #", "a b", "root", "$(id)", "a;b", "A", ""):
            with self.subTest(user):
                r = self.load(user, "192.168.222.250")
                self.assertTrue(r.out.startswith("no "), r)
                self.assertFalse([c for c in r.calls if c.startswith("ssh ")], r)

    def test_only_another_machine_on_the_lan_is_an_address(self):
        for ip in ("-oX", "example.com", "8.8.8.8", "192.168.222.2", "192.168.222.1", "192.168.222.30", "192.168.222.255",
                   "192.168.222.999", ""):
            with self.subTest(ip):
                r = self.load("hermes", ip)
                self.assertTrue(r.out.startswith("no []"), r)
                self.assertFalse([c for c in r.calls if c.startswith("ssh ")], r)


class Dns(SandboxCase):
    def test_a_resolver_only_the_host_reaches_is_not_given_to_the_vm(self):
        for text, dns in (("nameserver 100.100.100.100\n", "192.168.222.1"), ("nameserver 127.0.0.53\n", "192.168.222.1"),
                          ("nameserver 192.168.222.53\n", "192.168.222.53"), ("nameserver 9.9.9.9\n", "9.9.9.9"),
                          ("", "192.168.222.1")):
            with self.subTest(text):
                self.write("resolv.conf", text)
                self.assertEqual(self.go('detect_host; echo "$DNS"').out.strip(), dns)

    def test_a_repair_lets_through_the_server_the_vm_asks(self):
        self.vm.write_text(self.vm.read_text() + "nameserver: 192.168.222.9\n")
        r = self.go("detect_host; CTID=101; HERMES_IP=192.168.222.30; load_existing 220; write_firewall")
        self.assertEqual(r.rc, 0, r)
        rules = (self.tmp / "pve/firewall/220.fw").read_text()
        self.assertIn("OUT ACCEPT -dest 192.168.222.9 -p udp -dport 53", rules)


class Firewall(SandboxCase):
    CHECK = NET + "VMID=220; firewall_precheck"

    def test_dormant_rules_of_another_guest_are_named_before_they_wake(self):
        self.write("pve/firewall/105.fw", "[OPTIONS]\nenable: 1\npolicy_in: DROP\n")
        self.tty.write_text("\n")
        r = self.go(self.CHECK)
        self.assertNotEqual(r.rc, 0, r)
        self.assertIn("105.fw", r.text)
        self.tty.write_text("y\n")
        self.assertEqual(self.go(self.CHECK).rc, 0)

    def test_nothing_is_asked_when_nothing_else_wakes(self):
        self.tty.write_text("n\n")
        self.write("pve/firewall/220.fw", "[OPTIONS]\nenable: 1\n")  # the sandbox's own
        self.write("pve/firewall/106.fw", "[OPTIONS]\nenable: 0\n")
        r = self.go(self.CHECK)
        self.assertEqual((r.rc, r.text), (0, ""), r)
        self.write("pve/firewall/105.fw", "[OPTIONS]\nenable: 1\n")
        self.write("pve/firewall/cluster.fw", "[OPTIONS]\nenable: 1\n")  # on already
        r = self.go(self.CHECK)
        self.assertEqual((r.rc, r.text), (0, ""), r)

    def test_a_new_firewall_lets_everything_in_but_to_the_sandbox(self):
        code = NET + "VMID=220; SB_IP=192.168.222.250; DNS=192.168.222.53; write_firewall"
        self.assertEqual(self.go(code).rc, 0)
        cluster, rules = (self.tmp / "pve/firewall/cluster.fw"), (self.tmp / "pve/firewall/220.fw")
        self.assertEqual(cluster.read_text().split("\n")[:4],
                         ["[OPTIONS]", "enable: 1", "policy_in: ACCEPT", "policy_out: ACCEPT"])
        lines = rules.read_text().splitlines()
        for net in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "192.168.222.0/24", "100.64.0.0/10", "169.254.0.0/16",
                    "::/0"):
            self.assertTrue([x for x in lines if x.startswith(f"OUT DROP -dest {net}")], net)
        self.assertLess(next(i for i, x in enumerate(lines) if "OUT ACCEPT -dest 192.168.222.53" in x),
                        next(i for i, x in enumerate(lines) if x.startswith("OUT DROP")))
        self.assertEqual([x for x in lines if x.startswith("IN ")],
                         ["IN ACCEPT -source 192.168.222.0/24 -p tcp -dport 22 # ssh from LAN (key only)",
                          "IN ACCEPT -source 192.168.222.30 -p tcp -dport 9223 # browser, Hermes only"])
        before = (cluster.read_text(), rules.read_text())
        r = self.go(code)
        self.assertEqual((cluster.read_text(), rules.read_text()), before)
        self.assertNotIn("pve-firewall restart", r.calls)

    def test_a_firewall_that_was_off_keeps_its_rules_and_policy(self):
        cluster = self.write("pve/firewall/cluster.fw", "[OPTIONS]\nenable: 0\npolicy_in: DROP\n\n[RULES]\nIN ACCEPT -p tcp\n")
        self.go(NET + "VMID=220; SB_IP=192.168.222.250; DNS=9.9.9.9; write_firewall")
        self.assertEqual(cluster.read_text(),
                         "[OPTIONS]\nenable: 1\npolicy_out: ACCEPT\npolicy_in: DROP\n\n[RULES]\nIN ACCEPT -p tcp\n")

    def test_addresses(self):
        r = self.go(NET + 'for i in 192.168.222.9 192.168.222.0 192.168.222.255 192.168.2.9; do in_subnet $i && echo 1 || echo 0; done\n'
                    'PREFIX=22; for i in 192.168.223.254 192.168.224.1; do in_subnet $i && echo 1 || echo 0; done\n'
                    'for i in 100.64.0.1 100.128.0.1 172.31.0.1 172.32.0.1 10.1.1.1 8.8.8.8; do is_private $i && echo 1 || echo 0; done\n'
                    'for i in 1.2.3.4 256.1.1.1 1.2.3 1.2.3.4.5 x -1.2.3.4; do valid_ip "$i" && echo 1 || echo 0; done\n'
                    'int2ip "$(ip2int 192.168.222.250)"')
        self.assertEqual(" ".join(r.out.split()), "1 0 0 0 1 0 1 0 1 0 1 0 1 0 0 0 0 0 192.168.222.250", r)


class Snapshot(SandboxCase):
    def test_no_restore_point_is_tried_for_a_container_with_a_host_folder(self):
        for conf, tried in (("mp0: /mnt/pool/hermes,mp=/opt/hermes/data\n", False), ("rootfs: local-lvm:x\n", True)):
            with self.subTest(conf):
                self.write("state/ct.conf", conf)
                r = self.go("CTID=101; snapshot_hermes")
                self.assertEqual(r.rc, 0, r)
                self.assertEqual(any(c.startswith("pct snapshot") for c in r.calls), tried, r)
                self.assertEqual("[WARN]" in r.text, False, r)


class Provision(SandboxCase):
    """What Install and its repair run inside the sandbox."""

    def test_chrome_is_updated_on_every_run(self):
        etc = self.tmp / "etc"
        for d in ("etc/systemd/system", "etc/apt/apt.conf.d", "etc/ssh/sshd_config.d"):
            (self.tmp / d).mkdir(parents=True)
        paths = {"/etc/systemd": etc / "systemd", "/etc/apt": etc / "apt", "/etc/ssh": etc / "ssh"}
        stubs = {"ssh": 'eval "${@: -1}"', "sudo": 'exec "$@"', "google-chrome": "", "curl": "echo '\"Browser\"'",
                 **{n: "" for n in ("apt-get", "systemctl", "cloud-init", "usermod", "sshd", "sleep", "wget")}}
        r = Script(SCRIPT).run("LOG_FILE=log/t; VM_USER=toor; SB_IP=192.168.222.250; provision", vars=("CDP_PORT",),
                               stubs=stubs, paths=paths)
        self.assertEqual(r.rc, 0, r)
        self.assertTrue([c for c in r.calls if c.startswith("apt-get") and c.endswith("google-chrome-stable")], r)
        self.assertFalse([c for c in r.calls if c.startswith("wget")], r)
        conf = (etc / "apt/apt.conf.d/52hermes-chrome").read_text()
        self.assertIn('Unattended-Upgrade::Allowed-Origins { "Google LLC:stable"; };', conf)
        # apt stops when this command fails, so it must end well with no Chrome running too
        hook = conf.split('Post-Invoke { "', 1)[1].split('"; };', 1)[0]
        for pid in ("0", ""):
            p = subprocess.run(["bash", "-c", f"systemctl() {{ echo '{pid}'; }}; {hook}"], capture_output=True)
            self.assertEqual(p.returncode, 0)


if __name__ == "__main__":
    unittest.main()
