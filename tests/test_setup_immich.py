#!/usr/bin/env python3
# Purpose: setup-immich.sh keeps photos, the database and its password through every install, restore and uninstall
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_setup_immich.py
# =============================================================================

import gzip
import os
import shutil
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
        self.data, self.db = self.tmp / "data", self.tmp / "vm/postgres"        # db: as older versions placed it
        self.own = self.own_db(self.data)
        self.env = self.data / "compose/.env"

    def own_db(self, data):
        return self.tmp / f"vm/postgres-{str(data)[1:].replace('/', '-')}"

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
        pre = (f"DEF_DATA='{self.data}'; DB_LOCAL='{self.db}'; PW_FILE='{self.tmp}/pw'; LOG='{self.tmp}/log'; SCRIPT_URL=x\n"
               f"GPU_WAIT='{self.tmp}/gpu-wait'; GPU_UNIT='{self.tmp}/immich-gpu.service'\n"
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
        r = self.go("action_install", answers=["Install"])        # no Start fresh or Restore question
        self.assertEqual(r.rc, 0, r)
        self.assertTrue(any("exec -i immich-db psql" in c for c in r.calls), r)
        self.assertIn("DB_PASSWORD='real'", self.env.read_text())
        self.assertTrue((self.data / "library/upload/a.jpg").exists())

    def test_a_leftover_database_of_this_folder_is_moved_aside(self):
        (self.own).mkdir(parents=True)
        (self.own / "PG_VERSION").write_text("before")
        r = self.go("action_install")
        self.assertEqual(r.rc, 0, r)
        self.assertFalse((self.own / "PG_VERSION").exists())
        kept = list(self.tmp.glob("vm/postgres-*.kept-*/PG_VERSION"))
        self.assertEqual([k.read_text() for k in kept], ["before"])
        self.assertIn(f"DB_DATA='{self.own}'", self.env.read_text())

    def test_raw_database_on_a_shared_drive_gives_way_to_the_copy(self):
        self.kept("DB_PASSWORD='real'")
        self.write("data/postgres/PG_VERSION", "raw")
        self.dump()
        r = self.go("action_install")
        self.assertEqual(r.rc, 0, r)
        self.assertTrue(any("exec -i immich-db psql" in c for c in r.calls), r)

    def test_status_page_takes_a_free_port(self):
        r = self.go("action_install", stubs={"ss": "echo a b c 0.0.0.0:3403; echo a b c '[::]:3404'"})
        self.assertEqual(r.rc, 0, r)
        self.assertIn("STATUS_PORT='3405'", self.env.read_text())
        self.assertIn("IMMICH_PORT='3402'", self.env.read_text())

    def test_status_port_is_never_the_port_chosen_for_immich(self):
        r = self.go("action_install", answers=["Port", "3403", "Install", "Start fresh", "a@b.c", "secret"])
        self.assertEqual(r.rc, 0, r)
        self.assertIn("IMMICH_PORT='3403'", self.env.read_text())
        self.assertIn("STATUS_PORT='3404'", self.env.read_text())

    def test_install_is_one_screen_and_the_next_title_is_install(self):
        code = ('_TOP="Immich"; menu() { echo "MENU $_MENU_TITLE|$*"; IFS= read -r CHOICE; }\n'
                '_menu_tty() { :; }; _menu_clear() { :; }; _menu_row() { _ROW=1; }\naction_install')
        r = self.go(code, answers=["Install", "Back"])
        menus = [line[5:] for line in r.out.splitlines() if line.startswith("MENU ")]
        self.assertTrue(menus[0].startswith("Immich > Install|Install Photo folder|"), menus)
        self.assertTrue(menus[1].startswith("Immich > Install|Start fresh"), menus)
        self.assertNotIn("Use these", r.out + r.err)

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
        r = self.go(self.RESTORE, answers=["Install", "Restore from backup", "Back"])
        self.assertEqual(r.rc, 0, r)
        self.assertNotIn("RESTORED", r.out)

    def test_restore_over_photos_asks_first(self):
        self.write("data/library/upload/new.jpg")
        r = self.go(self.RESTORE, answers=["Install", "Restore from backup", "", "Back"])
        self.assertNotIn("RESTORED", r.out)
        r = self.go(self.RESTORE, answers=["Install", "Restore from backup", "y", "a@b.c", "secret"])
        self.assertIn("RESTORED", r.out)

    def test_restore_into_an_empty_folder_asks_nothing(self):
        r = self.go(self.RESTORE, answers=["Install", "Restore from backup", "a@b.c", "secret"])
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
        r = self.go(self.TOOL + "action_install", answers=["Install", "Restore from backup"])
        self.assertEqual(r.rc, 0, r)
        self.assertTrue(any("exec -i immich-db psql" in c for c in r.calls), r)
        self.assertEqual((self.db / "PG_VERSION").read_text(), "stale")
        text = self.env.read_text()
        self.assertIn(f"DB_DATA='{self.own}'", text)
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
        self.assertEqual((self.db / "PG_VERSION").read_text(), "stale")
        self.assertIn(f"DB_DATA='{self.own}'", self.env.read_text())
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
                self.assertEqual(r.out.endswith(str(self.own) + "\n"), moved, r)
                self.env.unlink()

    def test_a_place_already_set_stays(self):
        self.kept("DB_DATA='/srv/pg'")
        self.write("vm/postgres/PG_VERSION")
        r = self.go("db_place; env_get DB_DATA")
        self.assertEqual(r.out, "/srv/pg\n", r)
        self.assertTrue((self.db / "PG_VERSION").exists())


class TwoFolders(Case):
    """Two data folders on a shared drive: each keeps its own database, whatever is done in the other."""
    # the container writes the database password into the database folder that its .env names
    PG = {"docker": 'case "$*" in *" up -d"*) db=$(sed -n "s/^DB_DATA=\'\\(.*\\)\'$/\\1/p" "$5"); mkdir -p "$db"\n'
                    '[ -e "$db/PG_VERSION" ] || grep DB_PASSWORD= "$5" >"$db/PG_VERSION" ;; esac\n' + DOCKER}

    def install(self, data, *answers, before=""):
        # The stub's "copy loaded" flag lives in a new HOME each time, so no account is counted beforehand.
        r = self.go(before + "action_install", stubs=self.PG, answers=["Data folder", data, "Install", *answers])
        self.assertEqual(r.rc, 0, r)
        return r

    def db_of(self, data):
        env = (data / "compose/.env").read_text()
        line = next(x for x in env.split("\n") if x.startswith("DB_DATA="))
        pw = next(x for x in env.split("\n") if x.startswith("DB_PASSWORD="))
        db = self.tmp / line[9:-1]
        self.assertEqual((db / "PG_VERSION").read_text().strip(), pw)
        return db

    def uninstall(self, data, answer):
        r = self.go(f"DATA_DIR='{data}'; set_paths; action_uninstall", answers=["y", answer])
        self.assertEqual(r.rc, 0, r)
        return r

    def test_back_to_the_first_folder(self):
        a, b = self.tmp / "a", self.tmp / "b"
        for data in (a, b):
            self.install(data, "Start fresh", "a@b.c", "secret")
            self.uninstall(data, "")
        self.install(a)
        self.assertNotEqual(self.db_of(a), self.db_of(b))
        self.uninstall(a, "DELETE")
        self.assertFalse(self.own_db(a).exists())
        self.db_of(b)

    def test_an_install_of_an_older_version_keeps_its_database(self):
        self.kept("DB_PASSWORD='old'", f"DB_DATA='{self.db}'")
        self.write("vm/postgres/PG_VERSION", "DB_PASSWORD='old'")
        b = self.tmp / "b"
        self.install(b, "Start fresh", "a@b.c", "secret")
        self.uninstall(b, "DELETE")
        self.assertEqual(self.go("action_install", stubs=self.PG).rc, 0)
        self.assertEqual(self.db_of(self.data), self.db)

    def test_a_backup_restored_into_a_second_folder(self):
        self.kept("DB_PASSWORD='old'", f"DB_DATA='{self.db}'")
        self.write("vm/postgres/PG_VERSION", "DB_PASSWORD='old'")
        b = self.tmp / "b"
        tool = f'''backup_restore() {{ mkdir -p "$DATA_DIR/library/backups" "$DATA_DIR/compose"
            echo x | gzip >"$DATA_DIR/library/backups/b.sql.gz"; cp '{self.env}' "$ENV_FILE"; }}
        '''
        self.install(b, "Restore from backup", before=tool)
        self.assertEqual((self.db_of(self.data), self.db_of(b)), (self.db, self.own_db(b)))
        self.uninstall(b, "DELETE")
        self.db_of(self.data)

    def test_a_folder_copied_by_hand(self):
        self.kept("DB_PASSWORD='old'", f"DB_DATA='{self.db}'")
        self.write("vm/postgres/PG_VERSION", "DB_PASSWORD='old'")
        self.dump()
        b = self.tmp / "b"
        shutil.copytree(self.data, b)
        r = self.install(b)
        self.assertTrue(any("exec -i immich-db psql" in c for c in r.calls), r)
        self.assertEqual((self.db_of(self.data), self.db_of(b)), (self.db, self.own_db(b)))

    def test_a_folder_that_was_moved_keeps_its_database(self):
        self.kept("DB_PASSWORD='old'", f"DB_DATA='{self.db}'")
        self.write("vm/postgres/PG_VERSION", "DB_PASSWORD='old'")
        self.dump()
        b = self.tmp / "b"
        self.data.rename(b)
        r = self.install(b)
        self.assertFalse(any("exec -i immich-db psql" in c for c in r.calls), r)
        self.assertEqual(self.db_of(b), self.db)

    def test_delete_spares_a_database_that_older_versions_shared(self):
        self.kept("DB_PASSWORD='old'", f"DB_DATA='{self.db}'")
        self.write("vm/postgres/PG_VERSION", "DB_PASSWORD='old'")
        self.write("b/compose/.env", f"IMMICH_DATA='{self.tmp}/b'\nDB_PASSWORD='b'\nDB_DATA='{self.db}'\n")
        self.write("b/compose/docker-compose.yml", "x")
        r = self.uninstall(self.tmp / "b", "DELETE")
        self.assertIn("Database kept", r.out)
        self.db_of(self.data)


class HealthyInstall(Case):
    """An install made by an older version: Update, Install and a restart of the script leave its files as they are."""

    def test_nothing_changes(self):
        for fs, db in (("virtiofs", self.db), ("ext4", self.data / "postgres")):
            with self.subTest(fs):
                self.kept("DB_PASSWORD='p'", *([f"DB_DATA='{db}'"] if fs == "virtiofs" else []), compose=True)
                db.mkdir(parents=True)
                (db / "PG_VERSION").write_text("16")
                self.dump()
                before = self.env.read_text()
                for code in ("action_update", "action_install"):
                    r = self.go(code, fs=fs)
                    self.assertEqual(r.rc, 0, r)
                    self.assertFalse(any("exec" in c or "stop" in c or "down" in c for c in r.calls), r)
                    self.assertEqual(self.env.read_text(), before)
                    self.assertEqual((db / "PG_VERSION").read_text(), "16")
                    self.assertEqual([p for p in self.files() if "loading" in p or "kept" in p], [])

    def test_a_slash_after_the_folder_is_not_another_folder(self):
        self.kept("DB_PASSWORD='p'", f"DB_DATA='{self.db}'", compose=True)
        self.env.write_text(self.env.read_text().replace(f"'{self.data}'", f"'{self.data}/'"))
        self.write("vm/postgres/PG_VERSION", "16")
        self.dump()
        r = self.go("DEF_DATA+=/; locate; echo \"$DATA_DIR\"; moved_copy || echo same")
        self.assertEqual(r.out, f"{self.data}\nsame\n", r)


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


class GpuOut(Case):
    """An updated driver works only after a restart; Immich runs on the CPU until then."""
    OLD = "echo 'Failed to initialize NVML: Driver/library version mismatch'; exit 18"
    # each start is noted with the GPU settings it got; BAD_GPU: the GPU part cannot start, BAD: nothing can
    DOCKER = f'''case "$*" in info*) echo nvidia; exit 0 ;; *" up -d"*)
      echo "up ${{GPU_ENABLED-env}} ${{COMPOSE_PROFILES-env}}" >>"$UPS"
      [ -z "${{BAD_GPU:-}}" ] || [ "${{GPU_ENABLED-env}}" = 0 ] || exit 1; [ -z "${{BAD:-}}" ] || exit 1 ;; esac\n{DOCKER}'''

    def setUp(self):
        super().setUp()
        self.kept("DB_PASSWORD='p'", "GPU_ENABLED='1'", "COMPOSE_PROFILES='gpu'", compose=True)
        self.write("data/postgres/PG_VERSION", "19")
        self.wait, self.unit = self.tmp / "gpu-wait", self.tmp / "immich-gpu.service"

    def run_it(self, code, smi, **env):
        (self.tmp / "ups").unlink(missing_ok=True)
        r = self.go(code, stubs={"nvidia-smi": smi, "docker": self.DOCKER, "systemctl": "exit 0"}, env={"UPS": self.tmp / "ups", **env}, fs="ext4")
        ups = self.tmp / "ups"
        return r, ups.read_text().splitlines() if ups.exists() else []

    def test_update_starts_on_the_cpu_and_says_what_to_do_last(self):
        for code in ("action_update", "action_install"):
            with self.subTest(code):
                r, ups = self.run_it(code, self.OLD)
                self.assertEqual((r.rc, ups), (0, ["up 0 "]), r)
                lines = r.out.strip().splitlines()
                self.assertEqual(lines[-2:], ["       To fix:", "         1. Restart VM (GPU driver was updated)."], r)
                self.assertIn("[INFO] GPU not available. Photo analysis will use CPU.", lines)
                self.assertIn("COMPOSE_PROFILES='gpu'", self.env.read_text())
                self.assertIn(f"IMMICH_DATA_DIR={self.data}", self.unit.read_text())
        r, _ = self.run_it("action_update", self.OLD)
        self.assertTrue(any("--profile gpu pull" in c for c in r.calls), r)

    def test_the_gpu_part_comes_back_after_the_restart(self):
        self.run_it("action_update", self.OLD)
        r, ups = self.run_it("action_gpu", self.OLD)
        self.assertEqual((r.rc, ups, self.wait.exists()), (1, [], True), r)
        r, ups = self.run_it("action_gpu", "exit 0")
        self.assertEqual((r.rc, ups), (0, ["up env env"]), r)
        self.assertFalse(self.wait.exists() or self.unit.exists())
        self.assertEqual(self.run_it("action_gpu", "exit 0")[1], [])

    def test_a_working_gpu_changes_nothing(self):
        r, ups = self.run_it("action_update", "exit 0")
        self.assertEqual((r.rc, ups), (0, ["up env env"]), r)
        self.assertNotIn("To fix", r.out)
        self.assertFalse(self.wait.exists())

    def test_an_unknown_gpu_fault_does_not_keep_immich_down(self):
        r, ups = self.run_it("action_update", "exit 0", BAD_GPU="1")
        self.assertEqual((r.rc, ups), (0, ["up env env", "up 0 "]), r)
        self.assertIn("setup-vm.sh > NVIDIA driver", r.out)
        self.assertTrue(self.wait.exists())

    def test_another_fault_is_not_blamed_on_the_gpu(self):
        r, ups = self.run_it("action_update", "exit 0", BAD="1")
        self.assertEqual((r.rc, len(ups)), (1, 2), r)
        self.assertFalse(self.wait.exists())

    def test_status_names_the_cause(self):
        r, _ = self.run_it("action_status", self.OLD)
        self.assertIn("[FAIL] NVIDIA driver: updated, but the old one is still loaded", r.out)
        self.assertIn("Restart VM (GPU driver was updated).", r.out)

    def test_switched_off_stays_off(self):
        self.run_it("action_update", self.OLD)
        self.env.write_text(self.env.read_text().replace("GPU_ENABLED='1'", "GPU_ENABLED='0'"))
        r, ups = self.run_it("action_update", self.OLD)
        self.assertEqual((r.rc, ups, self.wait.exists()), (0, ["up env env"], False), r)
        self.assertNotIn("GPU not available", r.out)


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
