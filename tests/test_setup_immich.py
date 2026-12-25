#!/usr/bin/env python3
# Purpose: setup-immich.sh keeps photos, the database and its password through every install, restore and uninstall
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_setup_immich.py
# =============================================================================

import gzip
import os
import time
import unittest

from harness import Script, TempCase

IMMICH = Script("apps/setup-immich.sh")
VARS = ["STACK_URL", "BACKUP_TOOL_URL", "DEF_PORT", "DEF_STATUS_PORT", "DEF_BATCH", "PAUSE_UNIT", "CONTAINERS", "TOKEN"]

# nothing is installed or running; psql counts one account once a copy went in
DOCKER = '''case "$*" in
  "exec -i"*psql*) cat >/dev/null; touch "$HOME/loaded"; [ -z "${LOAD_ERR:-}" ] || echo "$LOAD_ERR" >&2; exit "${LOAD_RC:-0}" ;;
  "exec"*psql*) [ ! -e "$HOME/loaded" ] || echo 1 ;;
  inspect*) exit 1 ;;
esac'''
WGET = 'while [ $# -gt 0 ]; do [ "$1" != -qO ] || echo "    container_name: immich-mod" >"$2"; shift; done'
CURL = '''case "$*" in *ping*) echo pong ;; *config*) echo '{"isInitialized":true}' ;; *) cat >/dev/null; echo '{}' ;; esac'''


class Case(TempCase):
    def setUp(self):
        super().setUp()
        self.data, self.db = self.tmp / "data", self.tmp / "vm/postgres"
        self.env = self.data / "compose/.env"

    def kept(self, *lines, compose=False):
        """The .env an earlier install left in the data folder."""
        self.write("data/compose/.env", "".join(f"{x}\n" for x in (f"IMMICH_DATA='{self.data}'", *lines)), 0o600)
        if compose:
            self.write("data/compose/docker-compose.yml", "x")

    def dump(self, name="db.sql.gz", text="select 1;"):
        f = self.write(f"data/library/backups/{name}")
        f.write_bytes(gzip.compress(text.encode()))
        return f

    def files(self):
        return sorted(str(p.relative_to(self.tmp)) for p in self.tmp.rglob("*") if p.is_file())

    def go(self, code, stubs=None, answers=None, env=None, fs="virtiofs", real_step=False):
        """answers: what the owner types, one line per question or menu (None: no terminal)."""
        pre = (f"DEF_DATA='{self.data}'; DB_LOCAL='{self.db}'; PW_FILE='{self.tmp}/pw'; LOG='{self.tmp}/log'\n"
               f"DEF_PHOTOS='{self.tmp}/photos'; DATA_DIR=\"$DEF_DATA\"; set_paths\n"
               "menu() { IFS= read -r CHOICE; }\n")
        if not real_step:
            pre += 'step() { shift; ( "$@" ); }\n'
        if answers is None:
            pre += "have_tty() { return 1; }\n"
        base = {"docker": DOCKER, "wget": WGET, "curl": CURL, "findmnt": f"echo {fs}", "mountpoint": "exit 0",
                "ss": "exit 0", "nvidia-smi": "exit 1", "systemctl": "exit 1", "timedatectl": "echo UTC"}
        return IMMICH.run(pre + code, vars=VARS, stubs={**base, **(stubs or {})}, env=env,
                          paths={"</dev/tty": "<&0"}, stdin="".join(f"{a}\n" for a in answers or []))


class Settings(Case):
    def test_env_set_changes_one_key_only(self):
        self.kept("DB_PASSWORD='a$b #c'", "TZ='UTC'")
        r = self.go("env_set TZ Asia/Tokyo; env_set NEW 'x y'; env_set TZ ''; env_get DB_PASSWORD; echo; env_get NEW")
        self.assertEqual((r.rc, r.out.split("\n")), (0, ["a$b #c", "", "x y", ""]), r)
        self.assertNotIn("TZ=", self.env.read_text())
        self.assertEqual(self.env.stat().st_mode & 0o777, 0o600)
        self.assertEqual(os.listdir(self.env.parent), [".env"])

    def test_full_disk_leaves_the_settings_alone(self):
        self.kept("DB_PASSWORD='real'")
        before = self.env.read_text()
        r = self.go("trap '' XFSZ; ulimit -f 0; f() { env_set TZ UTC; }; f || true; echo went on")
        self.assertEqual(self.env.read_text(), before, r)
        self.assertNotIn("went on", r.out)


class Install(Case):
    def test_failed_download_keeps_the_database_password(self):
        self.kept("DB_PASSWORD='real'", f"DB_DATA='{self.db}'")
        self.write("vm/postgres/PG_VERSION", "16")
        r = self.go("action_install", stubs={"wget": "exit 1"})
        self.assertEqual(r.rc, 1, r)
        self.assertIn("DB_PASSWORD='real'", self.env.read_text())
        r = self.go("action_install")
        self.assertEqual(r.rc, 0, r)
        text = self.env.read_text()
        self.assertIn("DB_PASSWORD='real'", text)
        self.assertIn(f"DB_DATA='{self.db}'", text)
        self.assertTrue((self.db / "PG_VERSION").exists())

    def test_reinstall_keeps_settings_set_by_hand(self):
        (self.tmp / "holiday").mkdir()
        (self.tmp / "photos").mkdir()
        self.kept("DB_PASSWORD='real'", "ADMIN_EMAIL='a@b.c'", "BATCH_SIZE='7'", "IMMICH_VERSION='v3'",
                  "COMPOSE_PROFILES='gpu'", f"PHOTOS_DIR='{self.tmp}/holiday'")
        self.write("data/postgres/PG_VERSION", "16")
        r = self.go("action_install", fs="ext4")
        self.assertEqual(r.rc, 0, r)
        text = self.env.read_text()
        for line in ("DB_PASSWORD='real'", "ADMIN_EMAIL='a@b.c'", "BATCH_SIZE='7'", "IMMICH_VERSION='v3'",
                     f"PHOTOS_DIR='{self.tmp}/holiday'"):
            self.assertIn(line, text)
        self.assertNotIn("COMPOSE_PROFILES", text)      # no GPU on this machine

    def test_photos_without_a_database_get_the_nightly_copy_back(self):
        self.kept("DB_PASSWORD='real'", f"DB_DATA='{self.db}'")
        self.write("data/library/upload/a.jpg")
        self.dump()
        r = self.go("action_install", answers=["y"])        # no Start fresh or Restore question
        self.assertEqual(r.rc, 0, r)
        self.assertTrue(any("exec -i immich-db psql" in c for c in r.calls), r)
        self.assertIn("DB_PASSWORD='real'", self.env.read_text())
        self.assertTrue((self.data / "library/upload/a.jpg").exists())

    def test_database_of_another_data_folder_is_moved_aside(self):
        self.write("vm/postgres/PG_VERSION", "other")
        r = self.go("action_install")
        self.assertEqual(r.rc, 0, r)
        self.assertFalse((self.db / "PG_VERSION").exists())
        kept = list(self.tmp.glob("vm/postgres.kept-*/PG_VERSION"))
        self.assertEqual([k.read_text() for k in kept], ["other"])
        self.assertIn(f"DB_DATA='{self.db}'", self.env.read_text())

    def test_status_page_takes_a_free_port(self):
        r = self.go("action_install", stubs={"ss": "echo a b c 0.0.0.0:3403; echo a b c '[::]:3404'"})
        self.assertEqual(r.rc, 0, r)
        self.assertIn("STATUS_PORT='3405'", self.env.read_text())
        self.assertIn("IMMICH_PORT='3402'", self.env.read_text())

    def test_status_port_is_never_the_port_chosen_for_immich(self):
        r = self.go("action_install", answers=["n", "Port", "3403", "Install", "Start fresh", "a@b.c", "secret"])
        self.assertEqual(r.rc, 0, r)
        self.assertIn("IMMICH_PORT='3403'", self.env.read_text())
        self.assertIn("STATUS_PORT='3404'", self.env.read_text())

    def test_busy_port_stops_the_install(self):
        r = self.go("action_install", stubs={"ss": "echo a b c 0.0.0.0:3402"})
        self.assertEqual(r.rc, 1, r)
        self.assertEqual(self.files(), [])


class DataFolder(Case):
    def check(self, path):
        return self.go(f"check_data '{path}'").rc == 0

    def test_only_new_empty_or_immich_folders_are_taken(self):
        self.assertTrue(self.check(self.tmp / "missing"))
        self.data.mkdir()
        self.assertTrue(self.check(self.data))
        self.write("data/library/upload/a.jpg")
        self.write("data/postgres/PG_VERSION")
        self.assertTrue(self.check(self.data))
        self.write("data/film.mkv")
        self.assertFalse(self.check(self.data))
        self.kept()                                         # an install that is there already keeps working
        self.assertTrue(self.check(self.data))
        self.write("books/library/novel.epub")              # not Immich's library
        self.assertFalse(self.check(self.tmp / "books"))
        self.assertFalse(self.check("relative"))
        self.assertFalse(self.check("/it's"))

    RESTORE = "backup_restore() { echo RESTORED; return 3; }; action_install"

    def test_restore_refuses_a_folder_with_other_files(self):
        self.write("data/film.mkv")
        r = self.go(self.RESTORE, answers=["y", "Restore from backup", "Back"])
        self.assertEqual(r.rc, 0, r)
        self.assertNotIn("RESTORED", r.out)

    def test_restore_over_photos_asks_first(self):
        self.write("data/library/upload/new.jpg")
        r = self.go(self.RESTORE, answers=["y", "Restore from backup", "", "Back"])
        self.assertNotIn("RESTORED", r.out)
        r = self.go(self.RESTORE, answers=["y", "Restore from backup", "y", "a@b.c", "secret"])
        self.assertIn("RESTORED", r.out)

    def test_restore_into_an_empty_folder_asks_nothing(self):
        r = self.go(self.RESTORE, answers=["y", "Restore from backup", "a@b.c", "secret"])
        self.assertIn("RESTORED", r.out)

    def test_restore_goes_to_the_chosen_folder(self):
        tool = {"wget": """echo 'echo "to=${RESTORE_TO-none} $*"; exit 21'"""}
        r = self.go("backup_restore || echo rc=$?", stubs=tool)
        self.assertEqual(r.out, f"to={self.data} restore immich\nrc=21\n")
        r = self.go("DATA_DIR=/other; backup_restore || echo rc=$?", stubs=tool)
        self.assertEqual(r.out, "to=/other restore immich\nrc=21\n")
        r = self.go("backup_restore || echo rc=$?", stubs={"wget": "exit 1"})
        self.assertEqual(r.out, "rc=2\n")

    def test_photo_folder_stays_outside_the_data_folder(self):
        (self.data / "pics").mkdir(parents=True)
        (self.tmp / "data2").mkdir()
        self.assertNotEqual(self.go(f"check_photos '{self.data}/pics'").rc, 0)
        self.assertNotEqual(self.go(f"check_photos '{self.tmp}/gone'").rc, 0)
        self.assertEqual(self.go(f"check_photos '{self.tmp}/data2'").rc, 0)


class Restore(Case):
    # setup-recovery puts back photos, a database copy and the .env of the day of the backup
    TOOL = '''backup_restore() {
        mkdir -p "$DATA_DIR/library/backups" "$DATA_DIR/compose"; echo x | gzip >"$DATA_DIR/library/backups/b.sql.gz"
        printf "%s\\n" "IMMICH_DATA='/old'" "DB_PASSWORD='backup'" "DB_DATA='$DB_LOCAL'" >"$ENV_FILE"; }
    '''

    def test_restore_loads_the_copy_and_keeps_this_vms_database_aside(self):
        self.write("vm/postgres/PG_VERSION", "stale")
        r = self.go(self.TOOL + "action_install", answers=["y", "Restore from backup"])
        self.assertEqual(r.rc, 0, r)
        self.assertTrue(any("exec -i immich-db psql" in c for c in r.calls), r)
        self.assertEqual([p.read_text() for p in self.tmp.glob("vm/postgres.*/PG_VERSION")], ["stale"])
        text = self.env.read_text()
        self.assertIn("DB_PASSWORD='backup'", text)
        self.assertIn(f"IMMICH_DATA='{self.data}'", text)

    def test_update_after_a_restore_from_another_folder(self):
        self.write("data/compose/docker-compose.yml", "x")
        self.write("data/compose/.env", f"IMMICH_DATA='/old'\nPHOTOS_DIR='/old/no-photos'\nDB_PASSWORD='p'\nDB_DATA='{self.db}'\n")
        self.write("vm/postgres/PG_VERSION", "stale")
        self.dump()
        r = self.go("action_update")
        self.assertEqual(r.rc, 0, r)
        self.assertIn(f"IMMICH_DATA='{self.data}'", self.env.read_text())
        self.assertIn(f"PHOTOS_DIR='{self.data}/no-photos'", self.env.read_text())
        self.assertEqual(len(list(self.tmp.glob("vm/postgres.pre-restore-*/PG_VERSION"))), 1)
        self.assertTrue(any("exec -i immich-db psql" in c for c in r.calls), r)


class LoadCopy(Case):
    # the container fills the database folder as soon as it starts
    PG = {"docker": f'case "$*" in *"up -d immich-db"*) mkdir -p "$DB"; echo half >"$DB/PG_VERSION" ;; esac\n{DOCKER}'}

    def setUp(self):
        super().setUp()
        self.kept("DB_PASSWORD='p'", f"DB_DATA='{self.db}'", compose=True)
        self.photo = self.write("data/library/upload/a.jpg")
        self.copy = self.dump()

    def load(self, **kw):
        kw["env"] = {"DB": str(self.db), **kw.get("env", {})}
        return self.go(f"load_copy '{self.copy}' && echo LOADED || echo FAILED", stubs={**self.PG, **kw.pop("stubs", {})}, **kw)

    def test_good_copy(self):
        r = self.load()
        self.assertIn("LOADED", r.out, r)
        self.assertEqual(self.go("has_db").rc, 0)

    def test_current_copy_is_all_or_nothing(self):
        call = next(c for c in self.load().calls if c.startswith("docker exec -i"))
        self.assertIn("--dbname=immich", call)
        self.assertIn("--single-transaction", call)
        self.assertIn("ON_ERROR_STOP=on", call)

    def test_immich_does_not_run_during_the_load(self):
        calls = self.load().calls
        self.assertLess(calls.index("docker stop immich"), next(i for i, c in enumerate(calls) if "up -d immich-db" in c))

    def test_failed_load_leaves_no_database(self):
        for env in ({"LOAD_RC": "3"}, {"LOAD_RC": "1", "LOAD_ERR": "ERROR:  no space left on device"}):
            r = self.load(env=env)
            self.assertIn("FAILED", r.out, r)
            self.assertEqual(list((self.tmp / "vm").iterdir()), [])
            self.assertTrue(self.photo.exists())

    def test_damaged_copy_fails(self):
        self.copy.write_bytes(self.copy.read_bytes()[:-9])
        self.assertIn("FAILED", self.load().out)

    def test_copy_of_every_database(self):
        self.copy = self.dump("all.sql.gz", "\\connect immich\nselect 1;\n")
        known = 'ERROR:  role "postgres" already exists\nERROR:  current user cannot be dropped'
        r = self.load(env={"LOAD_ERR": known})
        self.assertIn("LOADED", r.out, r)
        self.assertIn("--dbname=postgres", next(c for c in r.calls if c.startswith("docker exec -i")))
        r = self.load(env={"LOAD_ERR": known + "\nERROR:  invalid input syntax for type timestamp"})
        self.assertIn("FAILED", r.out, r)

    def test_interrupted_load_starts_over(self):
        cut = self.PG["docker"].replace('"exec -i"*psql*) ', '"exec -i"*psql*) kill -INT "$(cat "$HOME/pid")"; sleep 0.3; exit 1; ')
        r = self.go(f"echo $$ >\"$HOME/pid\"; load_copy '{self.copy}'; echo WENT ON", stubs={"docker": cut},
                    env={"DB": str(self.db)}, real_step=True)
        self.assertEqual(r.rc, 130, r)
        self.assertTrue((self.db / "PG_VERSION").exists())
        self.assertNotEqual(self.go("has_db").rc, 0, "a half-loaded database counts as the real one")
        r = self.go("action_update", stubs=self.PG, env={"DB": str(self.db)})
        self.assertEqual(r.rc, 0, r)
        self.assertTrue(any("exec -i immich-db psql" in c for c in r.calls), r)
        self.assertEqual(self.go("has_db").rc, 0)

    def test_fresh_start_does_not_use_a_half_loaded_database(self):
        self.copy.unlink()
        (self.data / "compose/docker-compose.yml").unlink()
        self.kept("DB_PASSWORD='p'")
        self.write("data/postgres/PG_VERSION", "half")
        self.write("data/postgres.loading")
        r = self.go("action_install; has_db || echo empty", fs="ext4")
        self.assertTrue(r.out.endswith("empty\n"), r)
        self.assertEqual([p.read_text() for p in self.data.glob("postgres.unfinished-*/PG_VERSION")], ["half"])
        self.assertFalse((self.data / "postgres.loading").exists())

    def test_never_over_a_database_with_accounts(self):
        r = self.go(f'touch "$HOME/loaded"; db_load \'{self.copy}\'')
        self.assertEqual(r.rc, 0, r)
        self.assertFalse(any("exec -i" in c for c in r.calls), r)

    def test_waits_for_the_final_server(self):
        # while the image sets the database up, only the socket answers: asking there says ready too early
        r = self.go("db_wait")
        self.assertEqual(r.rc, 0, r)
        self.assertTrue(any("pg_isready -h 127.0.0.1" in c for c in r.calls), r)

    def test_newest_copy_is_taken(self):
        old = self.dump("a.sql.gz")
        os.utime(old, (time.time() - 999,) * 2)
        self.write("data/library/backups/c.sql.gz.tmp")
        os.utime(self.copy, (time.time() + 9,) * 2)
        self.assertEqual(self.go("db_copy").out.strip(), str(self.copy))


class Placement(Case):
    def test_database_goes_to_the_vm_only_for_shared_drives(self):
        for fs, moved in (("ext4", False), ("xfs", False), ("virtiofs", True), ("cifs", True), ("nfs4", True), ("fuseblk", True)):
            with self.subTest(fs):
                r = self.go("env_set TZ UTC; db_place; env_get DB_DATA", fs=fs)
                self.assertEqual(r.out.endswith(str(self.db) + "\n"), moved, r)
                self.env.unlink()

    def test_a_place_already_set_stays(self):
        self.kept("DB_DATA='/srv/pg'")
        self.write("vm/postgres/PG_VERSION")
        r = self.go("db_place; env_get DB_DATA")
        self.assertEqual(r.out, "/srv/pg\n", r)
        self.assertTrue((self.db / "PG_VERSION").exists())


class Uninstall(Case):
    def setUp(self):
        super().setUp()
        self.kept("DB_PASSWORD='p'", f"DB_DATA='{self.db}'", compose=True)
        self.write("data/library/upload/a.jpg")
        self.write("data/mod/history.json")
        self.write("vm/postgres/PG_VERSION")
        self.write("pw")

    def test_enter_keeps_everything(self):
        r = self.go("action_uninstall", answers=["y", ""])
        self.assertEqual(r.rc, 0, r)
        self.assertEqual([f for f in self.files() if f != "log"],
                         ["data/compose/.env", "data/library/upload/a.jpg", "data/mod/history.json", "pw", "vm/postgres/PG_VERSION"])

    def test_no_removes_nothing(self):
        before = self.files()
        self.go("action_uninstall", answers=[""])
        self.assertEqual(self.files(), before)

    def test_delete_takes_only_immichs_own_files(self):
        self.write("data/tax.pdf")
        self.write("data/compose/other.yml")
        r = self.go("action_uninstall", answers=["y", "DELETE"])
        self.assertEqual(r.rc, 0, r)
        self.assertEqual([f for f in self.files() if f != "log"], ["data/compose/other.yml", "data/tax.pdf"])

    def test_delete_leaves_no_folder_of_immich(self):
        self.go("action_uninstall", answers=["y", "DELETE"])
        self.assertFalse(self.data.exists())
        self.assertFalse(self.db.exists())


class Gpu(Case):
    def test_failed_download_leaves_it_off(self):
        self.kept("DB_PASSWORD='p'", compose=True)
        docker = f'case "$*" in info*) echo nvidia; exit 0 ;; *pull*) exit 1 ;; esac\n{DOCKER}'
        r = self.go("toggle_gpu; gpu_state", stubs={"nvidia-smi": "exit 0", "docker": docker})
        self.assertTrue(r.out.endswith("off"), r)
        self.assertNotIn("COMPOSE_PROFILES", self.env.read_text())
        r = self.go("toggle_gpu; gpu_state", stubs={"nvidia-smi": "exit 0", "docker": docker.replace("pull", "nothing")})
        self.assertTrue(r.out.endswith("on"), r)
        self.assertIn("COMPOSE_PROFILES='gpu'", self.env.read_text())


class Api(Case):
    def test_token_and_password_stay_out_of_the_command_line(self):
        r = self.go("TOKEN=tok123; api POST /x '{\"password\":\"pw456\"}'", stubs={"curl": "cat /dev/fd/3 -"})
        self.assertIn("Bearer tok123", r.out)
        self.assertIn('"pw456"', r.out)
        self.assertNotIn("tok123", " ".join(r.calls))
        self.assertNotIn("pw456", " ".join(r.calls))

    def test_jget(self):
        for text, want in (('{"a":"x"}', "x"), ('{"a":true}', "true"), ('{"a":null}', ""), ("{}", ""), ("<html>", "")):
            with self.subTest(text):
                r = self.go(f"jget a <<<'{text}'")
                self.assertEqual((r.rc, r.out.strip()), (0, want))


if __name__ == "__main__":
    unittest.main()
