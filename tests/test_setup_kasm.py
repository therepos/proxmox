#!/usr/bin/env python3
# Purpose: Checks setup-kasm.sh: updates that must not lose data, uninstall, logins and the token watchdog
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_setup_kasm.py
# =============================================================================

import os
import re
import stat
import subprocess
import unittest

from harness import Script, TempCase

KASM = "apps/setup-kasm.sh"
VARS = ["KASM_VERSION", "KASM_FALLBACK_VERSION", "KASM_BASE_URL", "KASM_TARBALL", "KASM_URL", "KASM_PORT_ASKED",
        "KASM_PORT", "KASM_SWAP_GB", "SKIP_QEMU_AGENT", "SKIP_PERSISTENT", "FORCE", "KASM_APP_DIR", "WD_CONF_DIR",
        "WD_CONF", "LOGINS", "PENDING", "WD_STATE_DIR", "MAIL_CONF", "UNIT_DIR", "WD_UNIT", "WD_COMPONENTS"]
RUN = "askyn(){ echo \"ASKED $1\"; [[ \"${ANS:-n}\" == y ]]; }; show_guide(){ :; }; wd_on(){ return 0; }\n"


class Kasm(TempCase):
    """A made-up Kasm in a temp folder: /opt/kasm/<version>, its download and stub commands."""

    installed, latest, db_ok, db_running = "1.17.0", "1.18.1", True, True
    port, upgrader, sessions = "443", "exit 0", ""

    def setUp(self):
        super().setUp()
        self.kasm = self.tmp / "opt/kasm"
        for d in ("opt/kasm", "data", "mnt", "run", "conf", "state", "units"):
            (self.tmp / d).mkdir(parents=True)
        self.version(self.installed)
        self.current(self.installed)

    def version(self, v):
        self.write(f"opt/kasm/{v}/bin/utils/db_backup",
                   f'echo "stopped-dump {v}" >"$2"; exit {0 if self.db_ok else 1}\n')
        self.write(f"opt/kasm/{v}/docker/docker-compose.yaml",
                   'services:\n  db:\n    container_name: kasm_db\n    ports:\n      - "5432:5432"\n'
                   '  proxy:\n    container_name: kasm_proxy\n    ports:\n      - "9443:9443"\n'
                   '    volumes:\n      - /opt/kasm/a:/b\n')

    def current(self, v):
        link = self.kasm / "current"
        link.unlink(missing_ok=True)
        link.symlink_to(self.kasm / v)

    def package(self):
        up = self.write("w/kasm_release/upgrade.sh", 'echo "UPGRADE $*"\n' + self.upgrader.replace("OPT", str(self.kasm)))
        self.write("w/kasm_release/install.sh", 'echo "INSTALL"\n' + self.upgrader.replace("OPT", str(self.kasm)))
        subprocess.run(["tar", "-czf", self.tmp / "k.tgz", "-C", up.parent.parent, "kasm_release"], check=True)

    def stubs(self):
        page = f"echo 'a kasm_release_1.16.1.abc123.tar.gz kasm_release_{self.latest}.tar.gz'" if self.latest else "exit 22"
        dump = "echo live-dump" if self.db_ok else "echo half; exit 1"
        ports = f'echo "443/tcp -> 0.0.0.0:{self.port}"' if self.port else "exit 1"
        return {
            "curl": f'out=""; while (( $# )); do case "$1" in -o) out="$2"; shift ;; -O) out=auto ;; esac; url="$1"; shift; done\n'
                    f'case "$url" in *list-type*) exit 22 ;; *downloads*) {page}; exit ;; esac\n'
                    f'[[ "$out" == auto ]] && out="${{url##*/}}"; cp "{self.tmp}/k.tgz" "$out"',
            "docker": f'case "$*" in "port kasm_proxy") {ports} ;; "inspect -f"*kasm_db) echo {str(self.db_running).lower()} ;;\n'
                      f' *pg_dump*) {dump} ;; *label=kasm.kasmid*) printf "%b" "{self.sessions}" ;;\n'
                      ' "ps -a --format"*) printf "kasm_db\\nother\\n" ;; esac',
            "apt-get": ":", "chown": ":", "hostname": "echo 10.0.0.9", "systemctl": ":", "fallocate": 'touch "$3"', "usermod": ":",
            "mkswap": ":", "swapon": ":", "swapoff": ":",
        }

    def go(self, code="detect_install; do_install", env=None, **kw):
        self.package()
        env = {"WD_CONF_DIR": str(self.tmp / "conf"), "WD_STATE_DIR": str(self.tmp / "state"),
               "UNIT_DIR": str(self.tmp / "units"), "MAIL_CONF": str(self.tmp / "mail.env"),
               "SKIP_QEMU_AGENT": "true", **(env or {})}
        paths = {"/opt/kasm": self.kasm, "cd /tmp": f"cd {self.tmp}/run", "/tmp/kasm_": f"{self.tmp}/run/kasm_",
                 '/tmp/"': f'{self.tmp}/run/"', "/data/": f"{self.tmp}/data/", '"/mnt/': f'"{self.tmp}/mnt/',
                 "/etc/fstab": self.tmp / "fstab"}
        return Script(KASM).run(RUN + code, vars=VARS, stubs=self.stubs(),
                                env=env, paths=paths, **kw)

    def backup(self, v="1.18.1"):
        f = self.kasm / f"backups/kasm_db_backup_pre_{v}.tar"
        return f.read_text() if f.exists() else None


class Versions(TempCase):
    def run_code(self, code, page="", **kw):
        return Script(KASM).run(code, vars=["KASM_VERSION", "KASM_FALLBACK_VERSION", "KASM_BASE_URL"],
                                stubs={"curl": f'case "$*" in *downloads*) printf "{page}" ;; *) exit 22 ;; esac'}, **kw)

    def test_highest_version_wins_and_keeps_its_file_name(self):
        r = self.run_code("MODE=install; resolve_target; echo \"$KASM_VERSION $KASM_URL\"",
                          "kasm_release_1.9.0.fff.tar.gz x kasm_release_1.18.1.abc123.tar.gz y kasm_release_1.17.0.tar.gz")
        self.assertRegex(r.out, r"(?m)^1\.18\.1 https://\S+/kasm_release_1\.18\.1\.abc123\.tar\.gz$")

    def test_no_names_is_an_error(self):
        self.assertEqual(self.run_code("highest_tarball </dev/null").rc, 1)

    def test_fresh_install_offline_uses_the_fallback(self):
        r = self.run_code("MODE=install; resolve_target; echo \"got $KASM_VERSION of $KASM_FALLBACK_VERSION\"")
        got = re.search(r"got (\S+) of (\S+)", r.out)
        self.assertEqual(got[1], got[2])


class Update(Kasm):
    def test_update_runs_and_leaves_no_marker_or_download(self):
        r = self.go()
        self.assertEqual(r.rc, 0, r)
        self.assertIn("UPGRADE -L 443", r.out)
        self.assertEqual(self.backup(), "live-dump\n")
        self.assertIn("kasm_db_backup_pre_1.18.1.tar", r.out.split("Update > Completed")[1])
        self.assertEqual(list((self.tmp / "conf").iterdir()), [])
        self.assertEqual(list((self.tmp / "run").iterdir()), [])

    def test_already_latest_does_nothing(self):
        self.version("1.18.1")
        self.current("1.18.1")
        r = self.go()
        self.assertEqual(r.rc, 0, r)
        self.assertIn("Nothing to do", r.out)
        self.assertNotIn("UPGRADE", r.out)


class NoDowngrade(Kasm):
    installed = "1.19.0"

    def test_failed_lookup_stops_the_update(self):
        self.latest = ""
        r = self.go()
        self.assertNotIn("UPGRADE", r.out)
        self.assertNotEqual(r.rc, 0)
        self.assertIn("[FAIL]", r.err)

    def test_older_release_is_never_installed(self):
        for env in ({}, {"KASM_VERSION": "1.18.1"}):
            with self.subTest(env):
                r = self.go(env=env)
                self.assertNotIn("UPGRADE", r.out)
                self.assertFalse([c for c in r.calls if c.startswith("apt-get")])


class HalfDone(Kasm):
    # Kasm's own order: "current" moves to the new version before the database is restored
    upgrader = "mkdir -p OPT/1.18.1/bin/utils; rm -f OPT/current; ln -s OPT/1.18.1 OPT/current; exit 1"

    def test_rerun_after_a_failed_update_does_not_say_all_is_well(self):
        self.assertNotEqual(self.go().rc, 0)
        good = self.backup()
        r = self.go()
        self.assertNotEqual(r.rc, 0, r)
        self.assertNotIn("Nothing to do", r.text)
        self.assertNotIn("UPGRADE", r.out)
        self.assertIn(f"{self.kasm}/1.17.0", r.out)
        self.assertEqual(self.backup(), good, "the good backup must survive the rerun")

    def test_it_is_forgotten_once_the_owner_says_kasm_works(self):
        self.go()
        r = self.go(env={"ANS": "y"})
        self.assertEqual(r.rc, 0, r)
        self.assertIn("ASKED", r.out)
        r = self.go()
        self.assertEqual((r.rc, "ASKED" in r.out), (0, False), r)

    def test_back_on_the_old_version_the_update_runs_again(self):
        self.go()
        self.current("1.17.0")
        self.upgrader = "exit 0"
        r = self.go()
        self.assertEqual(r.rc, 0, r)
        self.assertIn("UPGRADE", r.out)
        self.assertNotIn("ASKED", r.out)

    def test_going_back_starts_the_old_version(self):
        self.go()
        off, start = "systemctl disable kasm.service", f"bash {self.kasm}/1.17.0/bin/start"
        r = self.go()               # 1.17 has nothing the new version's service can start
        self.assertIn(off, r.out)
        self.assertLess(r.out.index("ln -sfn"), r.out.index(start))
        self.write("opt/kasm/1.17.0/bin/start_network_plugin")
        r = self.go()
        self.assertNotIn(off, r.out)
        self.assertIn(start, r.out)

    def test_failed_fresh_install_points_to_uninstall(self):
        (self.kasm / "current").unlink()
        r = self.go()
        self.assertNotEqual(r.rc, 0)
        self.assertIn("INSTALL", r.out)
        r = self.go()
        self.assertNotEqual(r.rc, 0, r)
        self.assertRegex(r.err, r"\[FAIL\].*Uninstall")


class Download(Kasm):
    def test_a_partial_file_in_tmp_is_not_used(self):
        self.write("run/kasm_release_1.18.1.tar.gz", "partial")
        r = self.go()
        self.assertEqual(r.rc, 0, r)
        self.assertIn("UPGRADE", r.out)


class Backup(Kasm):
    db_ok = False

    def test_no_backup_no_update(self):
        (self.kasm / "backups").mkdir()
        old = self.write("opt/kasm/backups/kasm_db_backup_pre_1.18.1.tar", "older good copy")
        for running in (True, False):
            with self.subTest(running=running):
                self.db_running = running
                r = self.go()
                self.assertNotEqual(r.rc, 0, r)
                self.assertNotIn("UPGRADE", r.out)
                self.assertEqual(old.read_text(), "older good copy")
                self.assertEqual(len(list(old.parent.iterdir())), 1)

    def test_going_on_without_it_does_not_list_it(self):
        r = self.go(env={"ANS": "y"})
        self.assertEqual(r.rc, 0, r)
        self.assertIn("UPGRADE", r.out)
        self.assertNotIn("kasm_db_backup_pre", r.out)


class BackupSource(Kasm):
    def test_a_running_database_is_never_opened_twice(self):
        self.go()
        self.assertEqual(self.backup(), "live-dump\n")

    def test_stopped_kasm_uses_its_own_tool(self):
        self.db_running = False
        self.go()
        self.assertEqual(self.backup(), "stopped-dump 1.17.0\n")


class Port(Kasm):
    port = "8443"

    def test_update_keeps_the_port_in_use(self):
        r = self.go()
        self.assertIn("UPGRADE -L 8443", r.out)
        self.assertIn("https://10.0.0.9:8443", r.out)

    def test_while_stopped_it_comes_from_the_compose_file(self):
        self.port = ""
        self.assertIn("UPGRADE -L 9443", self.go().out)

    def test_a_port_that_was_asked_for_wins(self):
        self.assertIn("UPGRADE -L 7443", self.go(env={"KASM_PORT": "7443"}).out)


class Uninstall(Kasm):
    sessions = "bob_brave_1a2b\\n"

    def test_sessions_go_too_and_other_containers_and_data_stay(self):
        (self.tmp / "data/kasm-profiles").mkdir()
        r = self.go("uninstall_kasm", env={"FORCE": "true"})
        self.assertEqual(r.rc, 0, r)
        gone = [c for c in r.calls if c.startswith("docker rm -f")]
        self.assertEqual(gone, ["docker rm -f bob_brave_1a2b kasm_db"])
        self.assertFalse(self.kasm.exists())
        self.assertTrue((self.tmp / "data/kasm-profiles").exists())

    def test_a_failed_removal_is_not_reported_as_done(self):
        stubs = self.stubs()
        stubs["docker"] = '[[ "$1 $2" != "rm -f" ]] || exit 1\n' + stubs["docker"]
        self.stubs = lambda: stubs
        r = self.go("uninstall_kasm", env={"FORCE": "true"})
        self.assertNotRegex(r.out, r"Removed \d+ container")
        self.assertIn("[WARN]", r.err)


class Logins(Kasm):
    def test_env_file_round_trip(self):
        value = "it's a $HOME \"x\" `id` \\ end"
        r = self.go('write_env "$F" "A=$V" "B=2"; unset A; load_env "$F"; printf "%s|%s" "$A" "$B"',
                    env={"F": str(self.tmp / "e/x.env"), "V": value})
        self.assertEqual(r.out, value + "|2")
        self.assertEqual(stat.S_IMODE(os.stat(self.tmp / "e/x.env").st_mode), 0o600)

    def test_generated_passwords(self):
        a, b = self.go("gen_pass; gen_pass").out.split()
        self.assertRegex(a, r"^[A-Za-z0-9]{20}$")
        self.assertNotEqual(a, b)

    def test_saved_password_is_not_printed_into_a_log(self):
        r = self.go('login_lines "Admin login" admin@kasm.local s3cretpass')
        self.assertNotIn("s3cretpass", r.text)
        self.assertIn(str(self.tmp / "conf/logins"), r.out)


class Watchdog(Kasm):
    def check(self, logs, extra=""):
        self.write("conf/watchdog.env", "KASM_REGISTRATION_TOKEN='tok'\n")
        for c in ("rdp_gateway", "rdp_https_gateway"):
            (self.kasm / f"1.17.0/conf/app/{c}").mkdir(parents=True, exist_ok=True)
        stubs = self.stubs()
        stubs["docker"] = f'case "$1" in inspect) [[ "$2" == kasm_rdp_gateway ]] ;; logs) echo "{logs}" ;; esac'
        self.stubs = lambda: stubs
        return self.go("send_mail(){ echo MAIL; }\n" + extra + "wd_check")

    def test_expired_token_is_replaced_then_reported_once(self):
        token = self.kasm / "1.17.0/conf/app/rdp_gateway/registration_token.txt"
        r = self.check("JWT token has expired")
        self.assertEqual(token.read_text(), "tok\n")
        self.assertEqual(stat.S_IMODE(token.stat().st_mode), 0o600)
        self.assertNotIn("MAIL", r.out)
        token.unlink()                    # Kasm read it, but the token still fails
        self.assertIn("MAIL", self.check("JWT token has expired").out)
        self.assertNotIn("MAIL", self.check("JWT token has expired").out)
        self.write("state/mailed_kasm_rdp_gateway", "1000")
        self.assertIn("MAIL", self.check("JWT token has expired").out)
        self.check("registration successful")
        self.assertEqual(list((self.tmp / "state").iterdir()), [])


if __name__ == "__main__":
    unittest.main()
