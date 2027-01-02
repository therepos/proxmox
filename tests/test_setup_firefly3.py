#!/usr/bin/env python3
# Purpose: setup-firefly3.sh keeps finance data, bank statements and settings through install, restore and uninstall
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_setup_firefly3.py
# =============================================================================

import unittest

from harness import Script, TempCase

FIREFLY = Script("apps/setup-firefly3.sh")
VARS = ["STACK_URL", "BACKUP_TOOL_URL", "DEF_PORT", "CONTAINERS", "IMPORT", "IMPORT_SVC"]
WGET = 'while [ $# -gt 0 ]; do [ "$1" != -qO ] || echo "    container_name: firefly3" >"$2"; shift; done'


class Case(TempCase):
    def setUp(self):
        super().setUp()
        self.data, self.env = self.tmp / "data", self.tmp / "data/compose/.env"

    def kept(self, *lines, compose=False):
        """Firefly's data and .env from an earlier install."""
        self.write("data/compose/.env", "".join(f"{x}\n" for x in (f"FIREFLY_DATA='{self.data}'", *lines)), 0o600)
        self.write("data/secrets/app_key", "key")
        self.write("data/db/ibdata1", "money")
        if compose:
            self.write("data/compose/docker-compose.yml", "x")

    def files(self):
        return sorted(str(p.relative_to(self.tmp)) for p in self.tmp.rglob("*") if p.is_file() and p.name != "log")

    def go(self, code, stubs=None, answers=None, env=None):
        """answers: what the owner types, one line per question or menu (None: no terminal)."""
        pre = (f"DEF_DATA='{self.data}'; DEF_STATEMENTS='{self.tmp}/statements'; LOG='{self.tmp}/log'\n"
               "DATA_DIR=\"$DEF_DATA\"; set_paths; wait_account() { :; }\n"
               'menu() { IFS= read -r CHOICE; }; step() { shift; ( "$@" ); }\n')
        if answers is None:
            pre += "have_tty() { return 1; }\n"
        base = {"docker": 'case "$*" in inspect*) exit 1 ;; esac', "wget": WGET, "curl": "echo 200",
                "mountpoint": "exit 0", "ss": "exit 0", "timedatectl": "echo UTC", "hostname": "echo vm"}
        return FIREFLY.run(pre + code, vars=VARS, stubs={**base, **(stubs or {})}, env=env,
                           paths={"</dev/tty": "<&0"}, stdin="".join(f"{a}\n" for a in answers or []))


class Settings(Case):
    def test_full_disk_leaves_the_settings_alone(self):
        self.kept("TELEGRAM_BOT_TOKEN='1:x'")
        before = self.env.read_text()
        r = self.go("trap '' XFSZ; ulimit -f 0; f() { env_set TZ UTC; }; f || true; echo went on")
        self.assertEqual(self.env.read_text(), before, r)
        self.assertNotIn("went on", r.out)

    def test_the_statements_row_shows_the_short_path(self):
        self.kept("STATEMENTS_DIR='/mnt/sec/media/shared/@apphub/firefly3/statements'")
        r = self.go('menu() { echo "MENU $*"; CHOICE=Back; }; info() { echo "INFO $*"; }; settings_menu')
        self.assertIn("MENU Statements folder|@apphub/firefly3/statements Telegram|", r.out)
        self.assertNotIn("Statements:", r.out)

    def test_a_short_or_full_path_means_the_same_folder(self):
        r = self.go("full_path @apphub/x/; echo; full_path /srv/y/; echo; short_path /mnt/sec/media/shared/@apphub/x")
        self.assertEqual(r.out, "/mnt/sec/media/shared/@apphub/x\n/srv/y\n@apphub/x", r)

    def test_env_set_replaces_and_removes(self):
        self.kept("TZ='UTC'", "AI_MODEL='m $x'")
        r = self.go("env_set TZ Asia/Tokyo; env_get TZ; env_set TZ ''; env_get TZ; env_get AI_MODEL")
        self.assertEqual((r.rc, r.out), (0, "Asia/Tokyo\nm $x\n"), r)
        self.assertEqual(self.env.stat().st_mode & 0o777, 0o600)


class Install(Case):
    KEEP = ("TELEGRAM_BOT_TOKEN='1:x'", "TELEGRAM_CHAT_ID='42'", "AI_MODEL='m'", "MAIL_HOST='mail'")

    def test_reinstall_brings_every_setting_back(self):
        old = self.tmp / "my-statements"
        old.mkdir()
        self.kept(*self.KEEP, f"STATEMENTS_DIR='{old}'", compose=True)
        self.assertEqual(self.go("action_uninstall", answers=["y", ""]).rc, 0)
        r = self.go("action_install", answers=["Install"])
        self.assertEqual(r.rc, 0, r)
        for line in (*self.KEEP, f"STATEMENTS_DIR='{old}'"):
            self.assertIn(line, self.env.read_text())

    def test_restore_brings_every_setting_back(self):
        old = self.tmp / "my-statements"
        old.mkdir()
        tool = f'''backup_restore() {{ mkdir -p "$DATA_DIR/compose" "$DATA_DIR/secrets"; echo key >"$DATA_DIR/secrets/app_key"
            printf "%s\\n" "FIREFLY_DATA='/old'" "TELEGRAM_BOT_TOKEN='1:x'" "STATEMENTS_DIR='{old}'" >"$ENV_FILE"; }}
        '''
        r = self.go(tool + "action_install", answers=["Install", "Restore from backup"])
        self.assertEqual(r.rc, 0, r)
        for line in ("TELEGRAM_BOT_TOKEN='1:x'", f"STATEMENTS_DIR='{old}'", f"FIREFLY_DATA='{self.data}'"):
            self.assertIn(line, self.env.read_text())

    def test_a_backup_of_an_older_firefly3_is_not_started(self):
        tool = '''backup_restore() { mkdir -p "$DATA_DIR/db"; echo old >"$DATA_DIR/db/ibdata1"; }
        '''
        r = self.go(tool + "action_install", answers=["Install", "Restore from backup"])
        self.assertNotEqual(r.rc, 0, r)
        self.assertIn("another Firefly III", r.err)
        self.assertFalse(self.env.exists())

    # The main menu's choice just drew; each call of _menu_row finds the cursor further down.
    SCREEN = ('_menu_tty() { :; }; _menu_clear() { echo CLEAR; }; R=0; _menu_row() { R=$((R + 5)); _ROW=$R; }\n'
              '_MENU_PENDING=1; _MENU_FROM="Firefly III"; _MENU_ROW=5\n')

    def test_install_is_one_screen_and_the_next_title_is_install(self):
        code = ('_TOP="Firefly III"; menu() { echo "MENU $_MENU_TITLE|$*"; IFS= read -r CHOICE; }\n'
                '_menu_tty() { :; }; _menu_clear() { :; }; _menu_row() { _ROW=1; }\naction_install')
        r = self.go(code, answers=["Install", "Start fresh"])
        self.assertEqual(r.rc, 0, r)
        menus = [line[5:] for line in r.out.splitlines() if line.startswith("MENU ")]
        self.assertTrue(menus[0].startswith("Firefly III > Install|Install Statements folder|"), menus)
        self.assertTrue(menus[1].startswith("Firefly III > Install|Start fresh"), menus)
        self.assertNotIn("Use these", r.out + r.err)

    def test_install_asks_nothing_about_telegram(self):
        r = self.go("action_install", answers=["Install", "Start fresh"])
        self.assertEqual(r.rc, 0, r)
        self.assertNotIn("Telegram", r.out + r.err)
        self.assertNotIn("TELEGRAM", self.env.read_text())

    def test_a_chosen_statements_folder_wins_over_the_old_one(self):
        (self.tmp / "old").mkdir()
        self.kept(f"STATEMENTS_DIR='{self.tmp}/old'")
        r = self.go("action_install", answers=["Statements folder", f"{self.tmp}/new", "Install"])
        self.assertEqual(r.rc, 0, r)
        self.assertIn(f"STATEMENTS_DIR='{self.tmp}/new'", self.env.read_text())

    def test_failed_download_keeps_the_settings(self):
        self.kept(*self.KEEP)
        r = self.go("action_install", stubs={"wget": "exit 1"})
        self.assertEqual(r.rc, 1, r)
        self.assertIn("TELEGRAM_BOT_TOKEN='1:x'", self.env.read_text())
        self.assertTrue((self.data / "db/ibdata1").exists())


class DataFolder(Case):
    RESTORE = "backup_restore() { echo RESTORED; return 3; }; action_install"

    def test_restore_goes_to_the_chosen_folder(self):
        tool = {"wget": """echo 'echo "to=${RESTORE_TO-none} $*"; exit 20'"""}
        r = self.go("backup_restore || echo rc=$?", stubs=tool)
        self.assertEqual(r.out, f"to={self.data} restore firefly3\nrc=20\n")
        r = self.go("DATA_DIR=/other; backup_restore || echo rc=$?", stubs=tool)
        self.assertEqual(r.out, "to=/other restore firefly3\nrc=20\n")

    def test_restore_refuses_a_folder_with_other_files(self):
        self.write("data/tax.pdf")
        r = self.go(self.RESTORE, answers=["Install", "Restore from backup", "Back"])
        self.assertEqual(r.rc, 0, r)
        self.assertNotIn("RESTORED", r.out)

    def test_restore_over_attachments_asks_first(self):
        self.write("data/upload/receipt.pdf")
        r = self.go(self.RESTORE, answers=["Install", "Restore from backup", "", "Back"])
        self.assertNotIn("RESTORED", r.out)

    def test_restore_into_a_new_folder_asks_nothing(self):
        r = self.go(self.RESTORE, answers=["Install", "Restore from backup"])
        self.assertIn("RESTORED", r.out)

    def test_only_new_empty_or_firefly_folders_are_taken(self):
        check = lambda p: self.go(f"check_data '{p}'").rc == 0
        self.assertTrue(check(self.tmp / "missing"))
        self.write("data/tax.pdf")
        self.assertFalse(check(self.data))
        self.kept()
        self.assertTrue(check(self.data))
        self.assertFalse(check("relative"))

    def test_an_older_firefly3_folder_is_never_taken(self):
        # An older Portainer stack's folder: a database and uploads, but none of this stack's secrets.
        self.write("data/db/ibdata1", "old")
        self.write("data/upload/receipt.png")
        r = self.go(f"check_data '{self.data}'")
        self.assertNotEqual(r.rc, 0, r)
        self.assertIn("another Firefly III's database", r.err)
        r = self.go("action_install")
        self.assertNotEqual(r.rc, 0, r)
        self.assertEqual(self.files(), ["data/db/ibdata1", "data/upload/receipt.png"])

    def test_an_older_firefly3_stack_is_never_taken_over(self):
        # Containers of the same names and project, from another compose file (a Portainer stack).
        docker = ('case "$*" in *config_files*) echo /data/compose/7/firefly3-compose.yml ;; '
                  '"ps -aq"*) echo abc123 ;; esac')
        r = self.go("precheck_install 3033", stubs={"docker": docker})
        self.assertNotEqual(r.rc, 0, r)
        self.assertIn("firefly3", r.err)
        ours = f'case "$*" in *config_files*) echo {self.data}/compose/docker-compose.yml ;; esac'
        self.assertEqual(self.go("precheck_install 3033", stubs={"docker": ours}).rc, 0)

    def test_statements_stay_outside_the_data_folder(self):
        self.kept(f"STATEMENTS_DIR='{self.data}/mine'")
        self.assertNotEqual(self.go(f"check_folder '{self.data}/statements'").rc, 0)
        self.assertFalse((self.data / "statements").exists())
        self.assertEqual(self.go(f"check_folder '{self.data}/mine'").rc, 0)        # an older install's
        self.assertEqual(self.go(f"check_folder '{self.tmp}/data-statements'").rc, 0)


class Uninstall(Case):
    def test_enter_keeps_data_and_settings(self):
        self.kept(compose=True)
        r = self.go("action_uninstall", answers=["y", ""])
        self.assertEqual(r.rc, 0, r)
        self.assertEqual(self.files(), ["data/compose/.env", "data/db/ibdata1", "data/secrets/app_key"])

    def test_delete_takes_only_fireflys_own_files(self):
        self.kept(f"STATEMENTS_DIR='{self.data}/statements'", compose=True)
        self.write("data/statements/2026-01.pdf")
        r = self.go("action_uninstall", answers=["y", "DELETE"])
        self.assertEqual(r.rc, 0, r)
        self.assertEqual(self.files(), ["data/statements/2026-01.pdf"])

    def test_delete_leaves_no_folder_of_firefly(self):
        self.kept(compose=True)
        self.go("action_uninstall", answers=["y", "DELETE"])
        self.assertFalse(self.data.exists())


class Telegram(Case):
    def test_token_stays_out_of_the_command_line(self):
        r = self.go("tg_send 123:SECRET 42 'hello there'", stubs={"curl": "cat"})
        self.assertEqual(r.rc, 0, r)
        self.assertIn("https://api.telegram.org/bot123:SECRET/sendMessage", r.out)
        self.assertNotIn("SECRET", " ".join(r.calls))
        self.assertIn("chat_id=42", " ".join(r.calls))
        r = self.go("tg_send '1\"2' 42 x")
        self.assertEqual((r.rc, r.calls), (1, []), r)


class Checks(Case):
    def test_web_up(self):
        for code, up in (("200", True), ("302", True), ("500", False), ("000", False)):
            with self.subTest(code):
                self.assertEqual(self.go("web_up", stubs={"curl": f"echo {code}"}).rc == 0, up)

    def test_last_import_line(self):
        r = self.go("last_line", stubs={"docker": "echo '2026-12-01 08:00|a-very-long-statement-file-name.pdf|12'"})
        self.assertIn("a-very-long-statement-fil..., 12 added", r.out)
        self.assertIn("none yet", self.go("last_line").out)


if __name__ == "__main__":
    unittest.main()
