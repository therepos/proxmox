#!/usr/bin/env python3
# Purpose: Recovery freezes and restarts apps safely, notices missing data, and keeps restores apart from backups
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_setup_recovery.py
# =============================================================================

import json
import re
import signal
import time
import unittest

from harness import Script, TempCase

RECOVERY = Script("apps/setup-recovery.sh")
NO_WAIT = {"time.sleep(": "time.sleep(0 * "}
STOP_SELF = ('p=$PPID; while [ "$(cat /proc/$p/comm)" != python3 ]; do p=$(sed "s/.*) . //; s/ .*//" /proc/$p/stat); done; '
             'kill -{sig} $p; sleep 0.3')
# Ctrl+C reaches every process of the terminal's group: the shell, the engine and what it runs
CTRL_C = STOP_SELF.replace("kill -{sig} $p", 'kill -INT -- "-$(ps -o pgid= -p $p | tr -d " ")"')
signal.signal(signal.SIGINT, signal.default_int_handler)     # a run in the background starts with it ignored


class Engine(TempCase):
    """Runs engine actions against stub restic, docker, qm, pct and rsync."""

    def setUp(self):
        super().setUp()
        self.apps, self.state = self.tmp / "sec/apps", self.tmp / "state"
        for d in (self.apps, self.state, self.tmp / "usb/proxmox"):
            d.mkdir(parents=True)
        self.saved = []            # paths the stub repository holds a copy of
        self.docker = {}           # docker subcommand -> shell code
        self.containers = []       # "name|image|source;"
        self.stubs = {}
        self.paths = dict(NO_WAIT)
        self.env = {}

    def app(self, name, text="x"):
        return self.write(f"sec/apps/{name}/f", text).parent

    def stub_set(self):
        snaps = json.dumps([{"id": "aaaa1111", "time": "2026-12-01T03:00:00+08:00", "paths": [str(p)]} for p in self.saved])
        restic = f'''[ -z "$RESTIC_LOG" ] || echo "HOME=$HOME" >>"$RESTIC_LOG"
case " $* " in
  *" backup "*) echo '{{"message_type":"summary","data_added":1000000,"total_bytes_processed":5}}' ;;
  *" snapshots "*) printf '%s\\n' '{snaps}' ;;
  *" restore "*) while [ $# -gt 0 ]; do [ "$1" = --target ] && t=$2; shift; done
    mkdir -p "$t{self.apps}/a"; echo new >"$t{self.apps}/a/f" ;;
esac'''
        cases = {"ps": "echo 1" if self.containers else ":",
                 "inspect": f'''case "$*" in *State*) echo "false false" ;; *) printf '%s\\n' {" ".join(f"'{c}'" for c in self.containers) or "''"} ;; esac''',
                 **self.docker}
        docker = 'case "$1" in ' + " ".join(f"{k}) {v} ;;" for k, v in cases.items()) + " esac"
        rsync = 'echo "$*" >/dev/null; for a; do s=$d; d=$a; done; cp "$s"/* "$d"/'
        return {"restic": restic, "docker": docker, "rsync": rsync, "qm": "exit 0", "pct": "exit 0", "umount": "exit 0",
                "sync": "exit 0", "journalctl": "exit 0", **self.stubs}

    def run_code(self, code, **env):
        full = dict(APPS_DIR=self.apps, STATE_DIR=self.state, USB_MNT=self.tmp / "usb", REPO_NAME="proxmox",
                    SNAP_HOST="proxmox", MIRROR_DIR=self.apps / "github", GITHUB_API="http://127.0.0.1:9",
                    GITHUB_GIT="http://127.0.0.1:9", DESTS="usb", SCHEDULE_usb="off", IS_PVE="0", BACKUP_PASSWORD="p",
                    EXCLUDES=".cache", PVE_ROOT=self.tmp / "root")
        full.update(self.env, **env)
        return RECOVERY.run(code, stubs=self.stub_set(), env={k: str(v) for k, v in full.items()}, paths=self.paths)

    def dockers(self, r):
        return [c.split(" ", 1)[1] for c in r.calls if re.match(r"docker (?!ps|inspect)", c)]

    def result(self, dest="usb"):
        return json.loads((self.state / "state.json").read_text()).get(f"{dest}_result")

    def items(self):
        return json.loads((self.state / "history.jsonl").read_text().splitlines()[-1])["i"]


class Freezing(Engine):
    def setUp(self):
        super().setUp()
        a = self.app("a")
        self.containers = [f"/db|postgres:16|{a}/db;", f"/web|web:1|{a};"]

    def test_apps_with_a_database_stop_and_start_in_order(self):
        r = self.run_code("engine run usb")
        self.assertEqual(r.rc, 0, r)
        self.assertEqual(self.dockers(r), ["stop -t 60 web", "stop -t 60 db", "start db", "start web"])

    def test_apps_without_a_database_are_paused(self):
        self.containers = self.containers[1:]
        r = self.run_code("engine run usb")
        self.assertEqual((r.rc, self.dockers(r)), (0, ["pause web", "unpause web"]), r)

    def test_a_failed_copy_still_starts_the_apps(self):
        self.stubs["restic"] = 'case " $* " in *" backup "*) echo "Fatal: disk full" >&2; exit 1;; esac'
        r = self.run_code("engine run usb")
        self.assertEqual((r.rc, self.dockers(r)[-2:]), (1, ["start db", "start web"]), r)

    def test_a_signal_while_stopping_leaves_nothing_down(self):
        for sig, rc in (("INT", (130, -2)), ("TERM", (143,))):
            with self.subTest(sig):
                self.docker["stop"] = f'[ "$4" != db ] || {{ {STOP_SELF.format(sig=sig)}; }}'
                r = self.run_code("engine run usb")
                self.assertIn(r.rc, rc, r)
                # db's stop was cut short and may still be under way, so start alone would do nothing
                self.assertEqual(self.dockers(r)[-2:], ["restart -t 60 db", "start web"], r)
                self.assertFalse([c for c in r.calls if " backup " in c], r)

    def test_a_signal_while_starting_waits_until_all_run(self):
        self.docker["start"] = f'[ "$2" != db ] || {{ {STOP_SELF.format(sig="TERM")}; }}'
        r = self.run_code("engine run usb")
        self.assertEqual((r.rc, self.dockers(r)[-2:]), (143, ["start db", "start web"]), r)

    def test_a_signal_during_a_restore_starts_the_apps(self):
        self.saved = [self.apps / "a"]
        self.docker["stop"] = f'[ "$4" != web ] || {{ {STOP_SELF.format(sig="TERM")}; }}'
        r = self.run_code(f"engine restore {self.apps}/a usb aaaa1111")
        self.assertEqual((r.rc, self.dockers(r)[-2:]), (143, ["restart -t 60 web", "start db"]), r)

    def test_ctrl_c_while_starting_does_not_stop_the_start_in_a_guest(self):
        self.env["IS_PVE"] = "1"
        self.stubs["pct"] = f'''case "$1" in list) printf "VMID Status Lock Name\\n101 running  docker\\n" ;; exec) case "${{!#}}" in
            *"docker start"*) {CTRL_C}; echo up >>{self.tmp}/up ;;
            *State*) echo "false false" ;;
            *"docker ps"*) echo "/db|postgres:16|{self.apps}/a;" ;; esac ;; esac'''
        self.containers = []
        r = self.run_code("engine run usb")
        self.assertEqual((self.tmp / "up").read_text() if (self.tmp / "up").exists() else "", "up\n", r)
        self.assertNotIn("[WARN]", r.err)

    def test_an_app_that_does_not_start_again_fails_the_run(self):
        self.docker["start"] = '[ "$2" != db ]'
        r = self.run_code("engine run usb")
        self.assertEqual((r.rc, self.result()), (1, "failed"), r)
        self.assertEqual(self.dockers(r).count("start db"), 2)
        self.assertIn(["!", "a"], [i[:2] for i in self.items()])
        self.assertIn("start web", self.dockers(r))

    def test_an_app_that_runs_after_all_is_no_failure(self):
        self.docker["start"] = "exit 1"
        self.docker["inspect"] = self.docker_inspect("true false")
        r = self.run_code("engine run usb")
        self.assertEqual((r.rc, self.result()), (0, "ok"), r)

    def test_a_database_that_does_not_stop_fails_the_run(self):
        self.docker["stop"] = '[ "$4" != db ]'
        self.docker["inspect"] = self.docker_inspect("true false")
        r = self.run_code("engine run usb")
        self.assertEqual((r.rc, self.result()), (1, "failed"), r)
        self.assertTrue([c for c in r.calls if " backup " in c], r)      # what can be saved still is

    def test_a_container_that_cannot_be_paused_is_as_before(self):
        self.containers = self.containers[1:]
        self.docker.update(pause="exit 1", unpause="exit 1")
        self.assertEqual(self.run_code("engine run usb").rc, 0)

    def test_an_app_removed_meanwhile_is_no_failure(self):
        self.docker.update(stop='[ "$4" != web ]', restart="exit 1")
        self.docker["inspect"] = self.docker_inspect("").replace('echo ""', "exit 1")
        r = self.run_code("engine run usb")
        self.assertEqual((r.rc, self.result(), self.dockers(r)[-2:]), (0, "ok", ["start db", "restart -t 60 web"]), r)

    def test_a_pause_that_cannot_be_checked_afterwards_is_reported(self):
        self.containers = self.containers[1:]
        self.docker.update(pause="exit 1", unpause="exit 1")
        self.docker["ps"] = f'[ ! -e {self.tmp}/asked ] || exit 1; : >{self.tmp}/asked; echo 1'
        self.docker["inspect"] = self.docker_inspect("").replace('echo ""', "exit 1")
        r = self.run_code("engine run usb")
        self.assertEqual((r.rc, self.result()), (1, "failed"), r)

    def docker_inspect(self, state):
        lines = " ".join(f"'{c}'" for c in self.containers)
        return f'''case "$*" in *State*) echo "{state}" ;; *) printf '%s\\n' {lines} ;; esac'''


class Unreadable(Engine):
    """The container list of this machine or a guest cannot be read."""

    def setUp(self):
        super().setUp()
        self.app("a", "old")
        self.saved = [self.apps / "a"]
        self.env["IS_PVE"] = "1"
        self.stubs["qm"] = 'case "$1" in list) printf "VMID NAME STATUS\\n101 docker running\\n";; *) exit 255;; esac'

    def test_a_backup_says_so_and_still_runs(self):
        r = self.run_code("engine run usb")
        self.assertEqual((r.rc, self.result()), (0, "ok"), r)
        self.assertIn("VM 101", r.err)
        self.assertIn(["!", "VM 101"], [i[:2] for i in self.items()])

    def test_a_restore_is_refused_with_nobody_to_ask(self):
        r = self.run_code(f"engine restore {self.apps}/a usb aaaa1111")
        self.assertEqual(r.rc, 1, r)
        self.assertEqual((self.apps / "a/f").read_text(), "old")

    def test_a_windows_vm_is_not_asked(self):
        self.write("root/etc/pve/qemu-server/101.conf", "name: pc\nostype: win11\n")
        r = self.run_code(f"engine restore {self.apps}/a usb aaaa1111")
        self.assertEqual(r.rc, 0, r)
        self.assertEqual((self.apps / "a/f").read_text(), "new\n")

    def test_docker_that_is_not_running_has_no_containers(self):
        self.env["IS_PVE"] = "0"
        self.docker["ps"] = "exit 1"
        self.paths["grep -qsx dockerd"] = "false"
        self.assertEqual(self.run_code(f"engine restore {self.apps}/a usb aaaa1111").rc, 0)

    def test_docker_that_does_not_answer_stops_a_restore(self):
        self.env["IS_PVE"] = "0"
        self.docker["ps"] = "exit 1"
        self.paths["grep -qsx dockerd"] = "true"
        self.assertEqual(self.run_code(f"engine restore {self.apps}/a usb aaaa1111").rc, 1)

    def test_a_container_that_just_ended_does_not_hide_the_others(self):
        self.env["IS_PVE"] = "0"
        self.docker["ps"] = "echo 1"
        self.docker["inspect"] = f'echo "/db|postgres:16|{self.apps}/a;"; exit 1'
        r = self.run_code("engine run usb")
        self.assertEqual((r.rc, self.dockers(r)), (0, ["stop -t 60 db", "start db"]), r)


class MissingData(Engine):
    def backed_up(self, r):
        return [c for c in r.calls if c.startswith("restic") and " backup " in c]

    def test_an_unmounted_apps_disk_fails_on_a_host_and_writes_nothing(self):
        self.write("root/etc/hosts", "x")
        self.saved = [self.apps / "a"]
        r = self.run_code("engine run usb", IS_PVE="1", GITHUB_BACKUP_TOKEN="t")
        self.assertEqual((r.rc, self.result(), self.backed_up(r)), (1, "failed", []), r)
        self.assertEqual(list(self.apps.iterdir()), [])
        self.assertNotIn("usb_last_ok", (self.state / "state.json").read_text())

    def test_a_disk_that_cannot_be_read_is_still_reported(self):
        self.app("a")
        self.paths["def items(dest):\n"] = "def items(dest):\n    raise OSError(5, 'Input/output error')\n"
        self.paths["here = ["] = "raise OSError(5, 'Input/output error'); here = ["
        r = self.run_code("engine run usb")
        self.assertEqual((r.rc, self.result()), (1, "failed"), r)
        self.assertIn("Input/output error", (self.state / "history.jsonl").read_text())

    def test_an_unmounted_apps_disk_fails_on_a_vm(self):
        self.saved = [self.apps / "a"]
        self.assertEqual(self.run_code("engine run usb", FOLDERS_usb=self.write("media/f").parent).rc, 1)

    def test_a_host_that_only_saves_its_settings_still_works(self):
        self.write("root/etc/hosts", "x")
        self.saved = [self.apps / "proxmox", self.apps / "old"]
        r = self.run_code("engine run usb", IS_PVE="1", SKIP_APPS_usb="old")
        self.assertEqual((r.rc, len(self.backed_up(r))), (0, 1), r)

    def test_a_missing_chosen_folder_fails_but_the_rest_is_saved(self):
        self.app("a")
        r = self.run_code("engine run usb", FOLDERS_usb=self.tmp / "photos")
        self.assertEqual((r.rc, len(self.backed_up(r))), (1, 1), r)
        self.assertIn(["!", "photos"], [i[:2] for i in self.items()])

    def test_an_empty_folder_is_skipped(self):
        self.app("a")
        (self.tmp / "photos").mkdir()
        r = self.run_code("engine run usb", FOLDERS_usb=self.tmp / "photos")
        self.assertEqual((r.rc, len(self.backed_up(r))), (0, 1), r)
        self.assertIn(["-", "photos"], [i[:2] for i in self.items()])

    def test_a_run_that_saves_nothing_fails_and_deletes_nothing(self):
        self.app("a")
        (self.tmp / "photos").mkdir()
        for env in ({}, {"FOLDERS_usb": self.tmp / "photos"}):
            r = self.run_code("engine run usb", SKIP_APPS_usb="a", **env)
            self.assertEqual((r.rc, self.result()), (1, "failed"), r)
            self.assertFalse([c for c in r.calls if " forget " in c], r)


class Restore(Engine):
    def setUp(self):
        super().setUp()
        self.app("a", "old")
        self.saved = [self.apps / "a"]
        self.containers = [f"/db|postgres:16|{self.apps}/a;"]
        self.restore = f"{self.apps}/a usb aaaa1111"

    def content(self):
        return (self.apps / "a/f").read_text().strip()

    def test_restores_with_the_apps_stopped(self):
        r = self.run_code(f"engine_alone restore {self.restore}")
        self.assertEqual((r.rc, self.content()), (0, "new"), r)
        names = [c.split()[0] + " " + c.split()[1] for c in r.calls if re.match("docker st|rsync", c)]
        self.assertEqual([n.split(" -")[0] for n in names], ["docker stop", "rsync", "docker start"])

    def test_nothing_is_overwritten_under_a_running_app(self):
        self.docker["stop"] = "exit 1"
        self.docker["inspect"] = f'''case "$*" in *State*) echo "true false" ;; *) echo "{self.containers[0]}" ;; esac'''
        r = self.run_code(f"engine restore {self.restore}")
        self.assertEqual((r.rc, self.content()), (1, "old"), r)
        self.assertEqual(self.dockers(r)[-1], "restart -t 60 db")       # its stop may still be under way

    def test_a_failed_download_leaves_the_data_alone(self):
        self.stubs["restic"] = f'''case " $* " in *" snapshots "*) echo '[{{"id":"aaaa1111","time":"2026-12-01T03:00:00"}}]';;
            *" restore "*) echo "Fatal: broken" >&2; exit 1;; esac'''
        r = self.run_code(f"engine restore {self.restore}")
        self.assertEqual((r.rc, self.content(), self.dockers(r)[-1]), (1, "old", "start db"), r)
        self.assertEqual([p.name for p in self.apps.iterdir()], ["a"])

    def test_ctrl_c_while_starting_the_apps_ends_the_whole_restore(self):
        self.docker["start"] = CTRL_C
        r = self.run_code(f"for i in 1 2; do engine_alone restore {self.restore} || true; done; echo NEXT")
        self.assertEqual((self.dockers(r), "NEXT" in r.out), (["stop -t 60 db", "start db"], False), r)

    def test_no_backup_and_a_copy_that_is_gone_differ(self):
        # 3 tells an installer to start the app empty
        self.assertEqual(self.run_code(f"engine restore {self.apps}/a usb bbbb2222").rc, 1)
        self.saved = []
        self.assertEqual(self.run_code("engine restore a").rc, 3)

    def test_waits_for_a_running_backup(self):
        log = self.tmp / "order"
        self.stubs["rsync"] = f"echo rsync >>{log}"
        self.docker["start"] = f"echo start >>{log}"
        code = f'''mkdir -p "$STATE_DIR"
( flock 9; : >{self.tmp}/held; sleep 0.6; echo backup-done >>{log} ) 9>"$STATE_DIR/lock" &
while [ ! -e {self.tmp}/held ]; do sleep 0.02; done
RESTORE_TO={self.apps}/a engine_alone restore {self.restore}; wait'''
        r = self.run_code(code)
        self.assertEqual((r.rc, log.read_text().split()), (0, ["backup-done", "rsync", "start"]), r)

    def test_a_password_change_does_not_start_beside_a_backup(self):
        menu = ('banner(){ :; }; shortcut_info(){ :; }; n=0; menu(){ n=$((n+1)); CHOICE=Back; (( n > 1 )) || CHOICE="Backup password"; }; '
                'ask_new_secret(){ echo new; }; save_conf(){ echo SAVED; }; engine(){ echo k1; }; mkdir -p "$STATE_DIR"\n')
        busy = self.run_code(menu + '( flock 9; menu_settings 9>&- ) 9>"$STATE_DIR/lock"')
        self.assertEqual((busy.rc, "SAVED" in busy.out), (0, False), busy)
        free = self.run_code(menu + 'menu_settings; flock -n "$STATE_DIR/lock" echo released')
        self.assertIn("SAVED", free.out, free)
        self.assertIn("released", free.out, free)

    def test_every_restore_takes_the_lock(self):
        for name in ("restore_app", "restore_to", "run_action"):
            self.assertNotRegex(RECOVERY.func(name), r"engine (restore|save) ")

    def test_restore_to_reaches_the_engine_through_the_lock(self):
        r = self.run_code(f"RESTORE_TO={self.tmp}/other engine_alone restore {self.restore}")
        self.assertEqual((r.rc, (self.tmp / "other/f").read_text(), self.content()), (0, "new\n", "old"), r)


class Unplug(Engine):
    def setUp(self):
        super().setUp()
        self.app("a")
        self.env.update(NIGHTLY="1", PLUGGED="1", SCHEDULE_usb="plugged")
        # the mail lands in a file instead of on a server
        self.paths["return False\n    m = EmailMessage()"] = "pass\n    m = EmailMessage()"
        self.paths["    m.set_content(body)\n"] = f"    m.set_content(body); open('{self.tmp}/mail', 'w').write(subject + chr(10) + body); return True\n"
        self.env["ALERT_TO"] = self.env["SMTP_USERNAME"] = "a@example.com"
        self.paths["/proc/self/mounts"] = self.write("mounts", f"/dev/sdb1 {self.tmp}/usb ext4 rw 0 0\n")

    def mail(self):
        r = self.run_code("engine run usb")
        return r, (self.tmp / "mail").read_text()

    def test_unmounted_is_safe(self):
        r, mail = self.mail()
        self.assertIn("safe to unplug", mail.splitlines()[0])
        self.assertIn("umount " + str(self.tmp / "usb"), r.calls)

    def test_a_drive_still_in_use_is_not_called_safe(self):
        self.stubs["umount"] = "exit 32"
        r, mail = self.mail()
        self.assertNotIn("safe to unplug", mail)
        self.assertIn("do not unplug", mail.splitlines()[0])
        self.assertGreater(len([c for c in r.calls if c.startswith("umount")]), 1)

    def test_a_failed_run_does_not_call_it_safe_either(self):
        self.stubs["umount"] = "exit 32"
        _, mail = self.mail_failed()
        self.assertNotIn("safe to unplug", mail)

    def mail_failed(self):
        self.env["FOLDERS_usb"] = self.tmp / "gone"
        return self.mail()

    def test_an_automount_entry_alone_is_safe(self):
        self.stubs["umount"] = "exit 32"
        self.write("mounts", f"systemd-1 {self.tmp}/usb autofs rw 0 0\n")
        self.assertIn("safe to unplug", self.mail()[1])

    def test_only_a_due_backup_runs(self):
        for sched, hours, runs in (("plugged", 0.5, False), ("plugged", 2, True), ("daily 03:00", 19, False),
                                   ("daily 03:00", 21, True), ("weekly 03:00", 150, False), ("weekly 03:00", 160, True)):
            with self.subTest((sched, hours)):
                self.write("state/state.json", json.dumps({"usb_last_ok": time.time() - hours * 3600}))
                r = self.run_code("engine run usb", SCHEDULE_usb=sched)
                self.assertEqual(any(" backup " in c for c in r.calls), runs, r)


class SmallThings(Engine):
    def test_restic_has_a_home_for_its_cache(self):
        self.app("a")
        log = self.tmp / "restic.log"
        r = self.run_code("unset HOME; engine run usb", RESTIC_LOG=log)
        self.assertEqual(r.rc, 0, r)
        self.assertNotIn("HOME=", log.read_text().split("\n"))
        self.assertIn("HOME=/", log.read_text())

    def test_an_app_folder_with_a_space_is_one_item(self):
        self.app("My App")
        self.app("b")
        self.app(".hidden")
        r = self.run_code("all_items", MEDIA_DIR=self.tmp / "none")
        self.assertEqual((r.rc, r.out.splitlines()), (0, ["app|My App", "app|b"]), r)
        self.assertEqual(self.run_code("all_items", APPS_DIR=self.tmp / "none", MEDIA_DIR=self.tmp / "none").rc, 0)

    def test_a_repository_that_starts_with_a_dot_is_listed(self):
        names = ["me/.github", "me/site", "me/..", "me/.", "../x", "me/-x", "deleted/x"]
        self.paths['got = gh_api(f"/user/repos'] = f'got = [{{"full_name": n}} for n in {names}] or (f"'
        self.paths['elif a[0] == "github-check": a_github_check()'] = 'elif a[0] == "github-check": print(*gh_repos())'
        r = self.run_code("engine github-check")
        self.assertEqual(r.out.split(), ["me/.github", "me/site"], r)

    def test_unreachable_onedrive_is_not_called_empty(self):
        ask = ('setup_onedrive(){ return 0; }; need_password(){ echo ASKED; }; rc=0; prepare_dest onedrive || rc=$?; echo "rc=$rc"')
        for stub, created in (('echo "dial tcp: i/o timeout" >&2; exit 1', False),
                              ('echo "directory not found" >&2; exit 3', True)):
            with self.subTest(stub):
                self.stubs["rclone"] = stub
                r = self.run_code(ask, BACKUP_PASSWORD="", DESTS="")
                self.assertEqual(("ASKED" in r.out, any(" init" in c for c in r.calls)), (created, created), r)

    def test_the_onedrive_token_never_shows_in_arguments(self):
        conf = self.tmp / "conf/rclone.conf"
        self.stubs["rclone"] = 'case "$*" in *" about "*) grep -qs drive_id "$2";; esac'
        self.stubs["python3"] = ('case "$*" in *graph.microsoft*) case "$TOK" in *SECRET*) echo "abc!1 personal";; esac;; '
                                 '*) exec /usr/bin/env -u PYTHONPATH PATH=/usr/local/bin:/usr/bin:/bin python3 "$@";; esac')
        r = self.run_code('''need_rclone(){ :; }; _menu_drain(){ :; }; ask(){ echo '{"access_token":"SECRET","expiry":"x"}'; }
setup_onedrive''', RCLONE_CONFIG=conf, CONF_DIR=conf.parent)
        self.assertEqual(r.rc, 0, r)
        self.assertNotIn("SECRET", "\n".join(r.calls))
        text = conf.read_text()
        self.assertEqual(json.loads(re.search(r"(?m)^token = (.*)$", text)[1])["access_token"], "SECRET")
        self.assertRegex(text, r"(?m)^\[onedrive\]\ntype = onedrive\n")
        self.assertRegex(text, r"(?m)^drive_id = abc!1\ndrive_type = personal$")
        self.assertEqual(conf.stat().st_mode & 0o777, 0o600)

    def test_settings_survive_odd_characters(self):
        f = self.tmp / "c/x.env"
        value = "a'b $HOME `id` \"q\" \\ z"
        r = self.run_code('write_env "$F" "K=$V"; unset K; load_env "$F"; printf %s "$K"', F=f, V=value)
        self.assertEqual((r.out, f.stat().st_mode & 0o777), (value, 0o600), r)

    def test_lists_and_retention(self):
        r = self.run_code('L=""; list_add L app; list_add L app2; list_del L app; echo "$L"; list_del L app2; echo "[$L]"\n'
                          'RETAIN_DEFAULT="7 4 12 3"; for v in "1 0 0 0" "" "0 0 0 0" "7 4 12" "x 1 1 1"; do RETAIN_usb="$v"; retain_of usb; echo; done')
        self.assertEqual(r.out.splitlines(), ["app2", "[]", "1 0 0 0"] + ["7 4 12 3"] * 4, r)

    def test_retention_reaches_restic(self):
        self.app("a")
        r = self.run_code("engine run usb", RETAIN_usb="7 4 0 3")
        forget = next(c for c in r.calls if " forget " in c)
        self.assertIn("--host proxmox --keep-daily 7 --keep-weekly 4 --keep-yearly 3", forget)


class Switches(TempCase):
    """A switch or a setting goes straight back to its menu (_MENU_BACK), and never opens a menu of its own."""

    def go(self, code, answer):
        return Script("apps/setup-recovery.sh").run(
            f'save_conf(){{ echo SAVED; }}; yesno(){{ echo "ASKED $1"; {answer}; }}; have_tty(){{ return 0; }}\n'
            'menu(){ echo OWN-MENU; exit 9; }; schedule_apply(){ :; }; mail_set(){ return 0; }; other_backups(){ :; }\n'
            f'GITHUB_BACKUP_TOKEN=t; DESTS=usb; SCHEDULE_usb="daily 03:00"\n{code}\n'
            'echo "BACK=$_MENU_BACK TOKEN=$GITHUB_BACKUP_TOKEN SCHEDULE=$SCHEDULE_usb"')

    def test_github_repositories_flips_in_place(self):
        self.assertIn("SAVED\nBACK=1 TOKEN= ", self.go("github_toggle", "true").out)
        r = self.go("github_toggle", "false")
        self.assertIn("BACK=1 TOKEN=t ", r.out)
        self.assertNotIn("SAVED", r.out)

    def test_a_schedule_goes_back_to_its_menu(self):
        self.assertIn("SCHEDULE=weekly 04:00", self.go('set_schedule usb "weekly 04:00"', "true").out)
        self.assertIn("BACK=1", self.go("set_schedule usb off", "true").out)


if __name__ == "__main__":
    unittest.main()
