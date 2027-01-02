#!/usr/bin/env python3
# Purpose: setup-vm.sh: the setup plan, the resume after a restart, number questions and Change VM memory
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_setup_vm.py
# =============================================================================

import textwrap
import unittest

from harness import Script, TempCase

VM = "apps/setup-vm.sh"


class Numbers(unittest.TestCase):
    def test_a_wrong_answer_never_becomes_part_of_the_value(self):
        for path in (VM, "apps/vm-create.sh", "apps/vm-disk.sh"):
            with self.subTest(path):
                r = Script(path).run('v=$(asknum "GB" 1 100 7); printf "<%s>" "$v"', stdin="x\n400\n40\n",
                                     paths={"/dev/tty": "/nonexistent"})
                self.assertEqual(r.out, "<40>", r)

    def test_enter_and_no_terminal_give_the_default(self):
        r = Script(VM).run('asknum "GB" 1 100 7')
        self.assertEqual((r.rc, r.out), (0, "7\n"), r)


class Plan(TempCase):
    VARS = ("STATE_DIR", "COMPLETED_FILE", "VERIFY_NVIDIA_FLAG", "LOG_FILE", "RESUME_SERVICE", "RESUME_SCRIPT",
            "GITHUB_BASE")
    STUBS = {"systemctl": "", "reboot": "", "sleep": "", "usermod": ""}

    def run_vm(self, code, **kw):
        self.state = self.tmp / "state"
        self.state.mkdir(exist_ok=True)
        kw.setdefault("stubs", {}).update({k: v for k, v in self.STUBS.items() if k not in kw["stubs"]})
        return Script(VM).run(code, vars=self.VARS, paths={
            "/var/lib/setup-vm": self.state, "/etc/systemd/system": self.tmp, "/var/log": self.tmp}, **kw)

    def done(self):
        f = self.state / "completed"
        return f.read_text().split() if f.exists() else []

    def test_docker_step_passes_on_a_failure(self):
        for rc in (0, 1, 10):
            with self.subTest(rc):
                r = self.run_vm(f'run_remote() {{ return {rc}; }}; rc=0; dispatch_step docker || rc=$?; echo "rc=$rc"')
                self.assertIn(f"rc={rc}\n", r.out)

    def test_plan_stops_at_a_failed_docker_install(self):
        r = self.run_vm('run_remote() { echo "RAN $1"; [[ "$1" != setup-docker.sh ]]; }; run_plan docker nvidia')
        self.assertEqual(r.rc, 1, r)
        self.assertNotIn("RAN pve-gpu.sh", r.out)
        self.assertEqual(self.done(), [])

    def test_a_finished_step_is_recorded_once_and_skipped(self):
        r = self.run_vm('dispatch_step() { echo "RUN $1"; }; run_plan disk docker; mark_completed disk; run_plan disk')
        self.assertEqual(r.out.count("RUN disk"), 1, r)
        self.assertEqual(self.done(), ["disk", "docker"])

    def test_restart_needed_records_the_step_and_resumes(self):
        r = self.run_vm('dispatch_step() { return 10; }; run_plan nvidia virtiofs')
        self.assertEqual(r.rc, 0, r)
        self.assertEqual(r.calls.count("reboot"), 1)
        self.assertEqual(self.done(), ["nvidia"])
        self.assertTrue((self.state / "resume.sh").exists())

    def test_apps_install_without_their_menu(self):
        r = self.run_vm('run_remote() { echo "RAN $*"; }; dispatch_step kasm')
        self.assertIn("RAN setup-kasm.sh install\n", r.out)

    def test_resume_keeps_the_settings_and_waits_for_the_network(self):
        wget = 'n=$(cat "$T/n" 2>/dev/null || echo 0); echo $((n + 1)) > "$T/n"; (( n >= 2 )) || exit 4\n' \
               "echo 'echo \"RESUMED $VIRTIOFS_TAG|$MOUNT_POINT|$KASM_PORT\"'"
        r = self.run_vm('install_resume_hook; env -u VIRTIOFS_TAG -u MOUNT_POINT -u KASM_PORT bash "$RESUME_SCRIPT"',
                        stubs={"wget": wget}, env={"T": str(self.tmp), "VIRTIOFS_TAG": "data",
                                                   "MOUNT_POINT": "/mnt/my data", "KASM_PORT": "8443"})
        self.assertEqual(r.rc, 0, r)
        self.assertIn("RESUMED data|/mnt/my data|8443\n", r.out)

    def test_resume_without_a_download_fails_and_says_so_in_the_log(self):
        r = self.run_vm('install_resume_hook; bash "$RESUME_SCRIPT"', stubs={"wget": "exit 4"})
        self.assertNotEqual(r.rc, 0, r)
        self.assertIn("[FAIL]", (self.tmp / "setup-vm.log").read_text())
        self.assertTrue(all("-T 20 -t 1" in c for c in r.calls if c.startswith("wget")))


class RunSub(unittest.TestCase):
    def test_exit_codes(self):
        for rc, shown in ((0, ""), (20, ""), (10, "Restart the VM"), (5, "vm-disk stopped (exit 5)")):
            with self.subTest(rc):
                r = Script(VM).run(f"run_remote() {{ return {rc}; }}; run_sub vm-disk.sh; echo back")
                self.assertEqual((r.rc, r.out), (0, "back\n"), r)
                self.assertIn(shown, r.err)


class Memory(TempCase):
    # Applies Proxmox's own rule: no memory below the balloon floor
    QM = r"""
get() { sed -n "s/^$1: //p" "$T/conf"; }
case "$1" in
  status)   echo "status: $(cat "$T/state")" ;;
  config)   cat "$T/conf" ;;
  shutdown) [ -e "$T/stuck" ] || echo stopped > "$T/state" ;;
  start)    echo running > "$T/state" ;;
  set)      [ ! -e "$T/refuse" ] || exit 1
            mem=$(get memory); bal=$(get balloon); shift 2
            while (( $# )); do case "$1" in --memory) mem=$2 ;; --balloon) bal=$2 ;; esac; shift 2; done
            (( ${bal:-0} <= mem )) || exit 1
            echo "$mem ${bal:-0}" > "$T/set" ;;
esac"""

    def change(self, gb, conf, refuse=False, stuck=False):
        self.write("conf", conf)
        self.write("state", "running\n")
        for name, on in (("refuse", refuse), ("stuck", stuck)):
            if on:
                self.write(name)
        text = Script(VM).text.split("    adjust_memory() {\n", 1)[1].split("\n    }\n", 1)[0]
        code = "adjust_memory() {\n" + textwrap.dedent(text) + "\n}\n"
        return Script(VM).run(f'{code}pick_vm() {{ PICKED=200; }}; asknum() {{ echo {gb}; }}; adjust_memory',
                              stubs={"qm": self.QM, "sleep": "", "free": "echo 'Mem: 65536 0 0'"},
                              paths={"/dev/tty": self.write("tty", "y\n")},
                              env={"T": str(self.tmp)})

    def state(self):
        return (self.tmp / "state").read_text().strip()

    def test_below_the_balloon_floor(self):
        r = self.change(12, "memory: 32768\nballoon: 16384\n")
        self.assertEqual(r.rc, 0, r)
        self.assertEqual((self.tmp / "set").read_text(), "12288 12288\n")
        self.assertEqual(self.state(), "running")

    def test_above_the_floor_keeps_the_floor(self):
        r = self.change(24, "memory: 32768\nballoon: 16384\n")
        self.assertEqual((r.rc, (self.tmp / "set").read_text()), (0, "24576 16384\n"), r)

    def test_passthrough_turns_ballooning_off(self):
        r = self.change(12, "memory: 32768\nballoon: 16384\nhostpci0: 01:00.0\n")
        self.assertEqual((r.rc, (self.tmp / "set").read_text()), (0, "12288 0\n"), r)

    def test_a_refused_change_starts_the_vm_again(self):
        r = self.change(12, "memory: 32768\n", refuse=True)
        self.assertEqual(r.rc, 1, r)
        self.assertEqual(self.state(), "running")
        self.assertIn("qm start 200", r.calls)

    def test_a_passthrough_vm_is_never_stopped_by_force(self):
        r = self.change(12, "memory: 32768\nhostpci0: 01:00.0\n", stuck=True)
        self.assertEqual(r.rc, 1, r)
        self.assertNotIn("qm stop 200", r.calls)
        self.assertFalse((self.tmp / "set").exists())


if __name__ == "__main__":
    unittest.main()
