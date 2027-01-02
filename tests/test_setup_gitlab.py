#!/usr/bin/env python3
# Purpose: GitLab installer: versions, data folder, reinstall, upgrade, uninstall, secrets, status
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_setup_gitlab.py
# =============================================================================

import json
import re
import unittest

from harness import Script, TempCase

PATH = "apps/setup-gitlab.sh"
VARS = ("LOG", "PORT_WEB", "HUB_TAGS", "API_TOKEN")
IP = "192.0.2.10"

# Questions are answered from ANSWERS, menus from PICKS.
# A question while a live line still runs would be drawn over: that ends the script.
ASK = r"""
question() {
  [[ -z "$BUSY_PID" ]] || { echo "a question during a live line"; exit 99; }
  _BACK=0; printf -v "$1" '%s' "${ANSWERS[0]:-}"; ANSWERS=("${ANSWERS[@]:1}")
}
menu() { CHOICE="${PICKS[0]:-Back}"; PICKS=("${PICKS[@]:1}"); }
ANSWERS=(); PICKS=()
"""

# Docker with GitLab healthy once it was started by itself. FAIL_* make one call fail.
DOCKER = r"""
case "$*" in
  *" pull -q")            exit "${FAIL_PULL:-0}" ;;
  *" up -d gitlab")       touch "$STATE/up" ;;
  *" up -d")              [[ -e "$STATE/up" ]] || exit 1 ;;
  *" down")               exit "${FAIL_DOWN:-0}" ;;
  "rm -f "*)              [[ -z "${FAIL_RM:-}" ]] || exit 1; touch "$STATE/gone" ;;
  "ps -a "*)              [[ -e "$STATE/gone" ]] || printf 'gitlab\ngitlab-runner\n' ;;
  info)                   exit "${FAIL_INFO:-0}" ;;
  inspect*config_files*)  echo "${LABEL:-}" ;;
  inspect*Health*)        echo healthy ;;
  inspect*Running*)       echo true ;;
  *rails/VERSION)         echo "${RUNNING:-19.4.2}" ;;
  *BatchedMigration*)     [[ -n "${PENDING:-}" ]] || exit 137; echo "$PENDING" ;;
  *gitlab-rails*)         cat >/dev/null; env >> "$STATE/env" ;;
  *register*)             env >> "$STATE/env" ;;
esac
"""


def names(*tags):
    return json.dumps({"results": [{"name": t} for t in tags]}, separators=(",", ":"))


def hub(answers):
    """A curl stub: the tags Docker Hub lists for each name filter; no entry is a failed request."""
    cases = "\n".join(f"  *'name={k}') echo '{names(*v)}' ;;" for k, v in answers.items())
    return f'case "$*" in\n{cases}\n  *hub.docker.com*) exit 22 ;;\nesac'


class GitLab(TempCase):
    def setUp(self):
        super().setUp()
        self.data = self.tmp / "gitlab"
        self.compose = self.data / "compose/docker-compose.yml"
        self.removed = self.data / "compose/docker-compose.yml.removed"
        self.write("meminfo", "MemTotal:       16777216 kB\n")
        self.write("state/none")

    def gl(self, code, env=None, stubs=None, ip=IP, folder=None):
        folder = folder or self.data
        stubs = {"docker": DOCKER, "curl": hub({"-ce.0": ["20.3.1-ce.0"]}), "hostname": f"echo '{ip} 198.51.100.1 '",
                 "systemctl": "", "ss": "", "mountpoint": "", "wget": "exit 4", **(stubs or {})}
        env = {"STATE": str(self.tmp / "state"), **(env or {})}
        paths = {"/dev/tty": "/dev/null", "/etc/docker": self.tmp / "etc-docker", "/proc/meminfo": self.tmp / "meminfo"}
        start = (f"DATA_DIR='{folder}'; COMPOSE_FILE=$DATA_DIR/compose/docker-compose.yml; "
                 "RUNNER_CONF=$DATA_DIR/runner/config/config.toml\n")
        return Script(PATH).run(ASK + start + code, vars=VARS, stubs=stubs, env=env, paths=paths)

    def ran(self, folder=None, version="19.4.2"):
        """What a GitLab that ran leaves in its data folder."""
        base = (folder or self.data).relative_to(self.tmp)
        self.write(f"{base}/config/gitlab.rb")
        self.write(f"{base}/data/postgresql/data/PG_VERSION", "17\n")
        self.write(f"{base}/data/gitlab-rails/VERSION", f"{version}\n")
        self.write(f"{base}/runner/config/config.toml", "[[runners]]\n")

    def installed(self, tag="19.4.2-ce.0", host=IP, urls="", folder=None):
        r = self.gl(f"write_compose {tag} {host} {urls}", folder=folder)
        self.assertEqual(r.rc, 0, r)
        self.ran(folder)


class Versions(GitLab):
    def next(self, cur, latest, answers):
        r = self.gl(f"next_tag {cur} {latest}; echo", stubs={"curl": hub(answers)})
        return r.rc, r.out.strip()

    def test_goes_to_the_first_required_stop(self):
        stops = {"19.5.": ["19.5.6-ce.0", "19.5.10-ce.0"], "19.8.": ["19.8.3-ce.0"], "19.11.": ["19.11.4-ce.0"]}
        for cur, latest, want in (("19.4.2", "20.3.1-ce.0", "19.5.10-ce.0"), ("19.5.6", "20.3.1-ce.0", "19.8.3-ce.0"),
                                  ("19.9.0", "20.3.1-ce.0", "19.11.4-ce.0"), ("19.11.4", "20.1.0-ce.0", "20.1.0-ce.0"),
                                  ("19.6.0", "19.7.1-ce.0", "19.7.1-ce.0"), ("19.4.2", "19.5.3-ce.0", "19.5.3-ce.0")):
            with self.subTest(cur=cur, latest=latest):
                self.assertEqual(self.next(cur, latest, stops), (0, want))

    def test_a_failed_or_empty_lookup_never_skips_the_stop(self):
        for answers in ({}, {"19.5.": []}):
            with self.subTest(answers):
                rc, tag = self.next("19.4.2", "20.3.1-ce.0", answers)
                self.assertNotEqual(rc, 0)
                self.assertEqual(tag, "")

    def test_newest_is_by_version_and_only_releases(self):
        tags = ["19.9.1-ce.0", "19.10.0-ce.0", "nightly", "19.11.0-rc42.ce.0", "19.2.0-ce.0"]
        self.assertEqual(self.gl("hub_tag", stubs={"curl": hub({"-ce.0": tags})}).out, "19.10.0-ce.0\n")
        tags = ["19.50.1-ce.0", "119.5.1-ce.0", "19.5.2-ce.0"]
        self.assertEqual(self.gl("hub_tag 19.5", stubs={"curl": hub({"19.5.": tags})}).out, "19.5.2-ce.0\n")


class Compose(GitLab):
    READ = 'echo "$(image_tag) $(gitlab_host) $(web_url) $(pages_url)"; has_domain && echo domain || echo local'

    def test_settings_come_back_from_the_file(self):
        self.installed(host="192.0.2.77")
        r = self.gl(self.READ)
        self.assertEqual(r.out, "19.4.2-ce.0 192.0.2.77 http://192.0.2.77:3028 http://192.0.2.77:8090\nlocal\n")
        self.installed(host="192.0.2.77", urls="https://git.example.com https://pages.example.com")
        r = self.gl(self.READ)
        self.assertEqual(r.out, "19.4.2-ce.0 192.0.2.77 https://git.example.com https://pages.example.com\ndomain\n")
        self.assertNotRegex(self.compose.read_text(), r"__[A-Z]+__")

    def test_host_name_entry(self):
        r = self.gl("ANSWERS=(https://Git.Example.com/x nope); ask_name GitLab d.example.com; echo $NAME\n"
                    "ask_name GitLab d.example.com || echo refused")
        self.assertEqual(r.out, "git.example.com\nrefused\n")


class Start(GitLab):
    def test_the_runner_waits_until_gitlab_is_healthy(self):
        # compose up of both blocks on GitLab's health check and gives up first: GitLab starts alone
        self.installed()
        for what in ("action_install", "apply_address"):
            with self.subTest(what):
                (self.tmp / "state/up").unlink(missing_ok=True)
                r = self.gl(what)
                self.assertEqual(r.rc, 0, r)
                ups = [c.split(" up ")[1] for c in r.calls if " up " in c]
                self.assertEqual(ups, ["-d gitlab", "-d"])


class Folder(GitLab):
    def status(self, env=None, stubs=None):
        paths = {"$EUID -ne 0": "0 -ne 0", "/mnt/sec/apps/gitlab": self.tmp / "default", "/dev/tty": "/dev/null",
                 "/etc/docker": self.tmp / "etc-docker", "/etc/pve": self.tmp / "pve"}
        stubs = {"docker": DOCKER, "curl": "", "hostname": f"echo {IP}", **(stubs or {})}
        return Script(PATH).main("status", paths=paths, stubs=stubs,
                                 env={"STATE": str(self.tmp / "state"), "LABEL": str(self.compose), **(env or {})})

    def test_a_chosen_folder_is_found_on_the_next_run(self):
        self.installed()
        self.assertIn(f"data in {self.data}\n", self.status().out)

    def test_another_gitlab_is_not_taken_over(self):
        self.write("gitlab/compose/docker-compose.yml", "services: {}\n")
        self.assertIn("not installed", self.status().out)

    def test_the_default_folder_and_the_variable_come_first(self):
        self.installed()
        self.installed(folder=self.tmp / "default")
        self.installed(folder=self.tmp / "third")
        self.assertIn(f"data in {self.tmp}/default\n", self.status().out)
        self.assertIn(f"data in {self.tmp}/third\n", self.status({"GITLAB_DATA_DIR": f"{self.tmp}/third"}).out)


class Install(GitLab):
    # action_install stops after the download, before anything that needs a real GitLab
    INSTALL = "gl_start() { :; }; configure_gitlab() { :; }; action_guide() { :; }; PICKS+=(Install); action_install\n"

    def test_reinstall_keeps_version_address_and_domain(self):
        self.installed(host="198.51.100.1", urls="https://git.example.com https://pages.example.com")
        r = self.gl("ANSWERS=(y ''); action_uninstall; ! installed; " + self.INSTALL + Compose.READ)
        self.assertEqual(r.rc, 0, r)
        self.assertIn("\n19.4.2-ce.0 198.51.100.1 https://git.example.com https://pages.example.com\n", r.out)
        self.assertFalse(self.removed.exists())

    def test_data_from_an_older_uninstall_keeps_its_version(self):
        self.ran(version="19.1.3")
        r = self.gl(self.INSTALL + Compose.READ)
        self.assertIn(f"\n19.1.3-ce.0 {IP} http://{IP}:3028 ", r.out, r)

    def test_an_install_by_the_first_script_version_comes_back(self):
        # its compose file has no "Written by" line and says latest
        self.installed(tag="latest")
        self.compose.write_text(self.compose.read_text().split("\n", 1)[1])
        r = self.gl("ANSWERS=(y ''); action_uninstall; " + self.INSTALL + Compose.READ)
        self.assertIn(f"\n19.4.2-ce.0 {IP} http://{IP}:3028 ", r.out, r)

    def test_a_lost_address_is_not_kept(self):
        self.installed(host="192.0.2.1")
        r = self.gl("ANSWERS=(y ''); action_uninstall; " + self.INSTALL + Compose.READ)
        self.assertIn(f"\n19.4.2-ce.0 {IP} http://{IP}:3028 ", r.out, r)

    def test_data_without_a_version_is_refused(self):
        self.ran()
        (self.data / "data/gitlab-rails/VERSION").unlink()
        r = self.gl(self.INSTALL)
        self.assertEqual((r.rc, self.compose.exists()), (1, False), r)

    def test_a_new_install_gets_the_newest_version(self):
        r = self.gl(self.INSTALL + Compose.READ)
        self.assertIn(f"\n20.3.1-ce.0 {IP} ", r.out, r)
        r = self.gl("rm -rf \"$DATA_DIR\"; " + self.INSTALL + Compose.READ, stubs={"curl": "exit 6"})
        self.assertIn(f"\nlatest {IP} ", r.out, r)

    def test_a_failed_download_can_be_repeated(self):
        self.installed(urls="https://git.example.com https://pages.example.com")
        r = self.gl("ANSWERS=(y ''); action_uninstall; " + self.INSTALL, env={"FAIL_PULL": "1"})
        self.assertEqual((r.rc, self.compose.exists()), (1, False), r)
        r = self.gl(self.INSTALL + Compose.READ)
        self.assertIn(f"\n19.4.2-ce.0 {IP} https://git.example.com ", r.out, r)
        # also for a new install, whose folders exist by then
        new = self.tmp / "new"
        self.assertEqual(self.gl(self.INSTALL, env={"FAIL_PULL": "1"}, folder=new).rc, 1)
        self.assertEqual(self.gl(self.INSTALL, folder=new).rc, 0)

    def test_a_folder_of_other_apps_is_refused_and_untouched(self):
        photo = self.write("apps/immich/data/photo.jpg", "x")
        other = self.write("apps/immich/compose/docker-compose.yml", "services: {}\n")
        for bad in (self.tmp / "apps", self.tmp / "apps/immich"):
            with self.subTest(bad.name):
                pick = ("have_tty() { true; }; ANSWERS=('%s'); PICKS=('Data folder'); " % bad)
                r = self.gl(pick + self.INSTALL + "echo in $DATA_DIR")
                self.assertIn(f"in {self.data}\n", r.out, r)
        self.assertEqual((photo.read_text(), other.read_text()), ("x", "services: {}\n"))
        self.assertEqual([p.name for p in (self.tmp / "apps").iterdir()], ["immich"])

    def test_picking_a_folder_with_gitlab_brings_that_one_back(self):
        kept = self.tmp / "kept"
        self.installed(tag="19.4.2-ce.0", folder=kept, urls="https://git.example.com https://pages.example.com")
        pick = f"have_tty() {{ true; }}; ANSWERS=('{kept}'); PICKS=('Data folder'); "
        r = self.gl(pick + self.INSTALL + Compose.READ)
        self.assertIn(f"\n19.4.2-ce.0 {IP} https://git.example.com ", r.out, r)


class Screens(GitLab):
    # The main menu's choice just drew; each call of _menu_row finds the cursor further down.
    SCREEN = ('_menu_tty() { :; }; _menu_clear() { echo CLEAR; }; R=0; _menu_row() { R=$((R + 5)); _ROW=$R; }\n'
              '_MENU_PENDING=1; _MENU_FROM="GitLab"; _MENU_ROW=5; have_tty() { true; }\n')

    def cleared_before(self, out, title):
        lines = out.splitlines()
        at = next(i for i, line in enumerate(lines) if line.strip().endswith(title))
        return lines[at - 3] == "CLEAR"

    def test_install_is_one_screen_and_the_next_title_is_install(self):
        code = ('_TOP=GitLab; menu() { echo "MENU $_MENU_TITLE|$*"; CHOICE="${PICKS[0]:-Back}"; PICKS=("${PICKS[@]:1}"); }\n'
                'PICKS=(Install); gl_start() { :; }; configure_gitlab() { :; }; action_guide() { echo "AFTER $_MENU_TITLE"; }\n'
                'action_install')
        r = self.gl(self.SCREEN + code)
        menus = [line[5:] for line in r.out.splitlines() if line.startswith("MENU ")]
        self.assertTrue(menus[0].startswith("GitLab > Install|Install Address|"), menus)
        self.assertIn("AFTER GitLab > Install\n", r.out, r)
        self.assertNotIn("Use these", r.out + r.err)

    def test_the_addresses_replace_the_domain_screen(self):
        self.installed()
        # set_domain prints the addresses and asks first: the cursor has moved since the menu's choice
        r = self.gl(self.SCREEN + "_MENU_ROW=1; ANSWERS=(example.com n); PICKS=(Back); set_domain")
        self.assertTrue(self.cleared_before(r.out, "Domain > Addresses"), r)


class Upgrade(GitLab):
    UP = "have_tty() { true; }; ANSWERS=(y); action_upgrade\n"
    HUB = {"-ce.0": ["20.3.1-ce.0"], "19.5.": ["19.5.6-ce.0"]}

    def up(self, pending, answers=None):
        self.installed()
        return self.gl(self.UP, env={"PENDING": pending}, stubs={"curl": hub(answers or self.HUB)})

    def test_moves_one_stop_and_keeps_the_secrets(self):
        self.write("gitlab/config/gitlab-secrets.json", "{}")
        r = self.up("0")
        self.assertEqual(r.rc, 0, r)
        self.assertIn("image: gitlab/gitlab-ce:19.5.6-ce.0\n", self.compose.read_text())
        saved = {p.name for p in self.data.glob("backups/pre-upgrade-*/*")}
        self.assertEqual(saved, {"gitlab-secrets.json", "gitlab.rb", "docker-compose.yml"})

    def test_does_not_start_while_the_last_one_runs_or_is_unknown(self):
        for pending in ("3", ""):
            with self.subTest(pending=pending):
                r = self.up(pending)
                self.assertIn("gitlab-ce:19.4.2-ce.0\n", self.compose.read_text())
                self.assertFalse([c for c in r.calls if " pull " in c or " up " in c], r)

    def test_a_stop_that_cannot_be_looked_up_changes_nothing(self):
        r = self.up("0", {"-ce.0": ["20.3.1-ce.0"]})
        self.assertEqual(r.rc, 1, r)
        self.assertIn("gitlab-ce:19.4.2-ce.0\n", self.compose.read_text())

    def test_a_failed_download_puts_the_old_version_back(self):
        self.installed()
        r = self.gl(self.UP, env={"PENDING": "0", "FAIL_PULL": "1"}, stubs={"curl": hub(self.HUB)})
        self.assertEqual(r.rc, 1, r)
        self.assertIn("gitlab-ce:19.4.2-ce.0\n", self.compose.read_text())


class Uninstall(GitLab):
    DELETE = "ANSWERS=(y DELETE); action_uninstall\n"

    def test_delete_leaves_other_apps_alone(self):
        self.installed()
        other = self.write("gitlab/immich/photo.jpg", "x")
        self.write("gitlab/backups/pre-upgrade-20261225-010203/gitlab.rb")
        r = self.gl(self.DELETE)
        self.assertEqual(r.rc, 0, r)
        self.assertTrue(other.exists())
        self.assertEqual([p.name for p in self.data.iterdir()], ["immich"])

    def test_delete_removes_an_own_folder_whole(self):
        self.installed()
        self.assertEqual(self.gl(self.DELETE).rc, 0)
        self.assertFalse(self.data.exists())

    def test_enter_keeps_the_data(self):
        self.installed()
        self.gl("ANSWERS=(y ''); action_uninstall")
        self.assertTrue((self.data / "data/postgresql/data/PG_VERSION").exists())
        self.assertFalse(self.compose.exists())

    def test_containers_that_stay_mean_gitlab_stays(self):
        self.installed()
        for env in ({"FAIL_INFO": "1"}, {"FAIL_DOWN": "1", "FAIL_RM": "1"}):
            with self.subTest(env):
                r = self.gl(self.DELETE, env=env)
                self.assertEqual((r.rc, self.compose.exists()), (1, True), r)
                self.assertTrue((self.data / "data/postgresql/data/PG_VERSION").exists())

    def test_containers_compose_cannot_remove_are_removed_directly(self):
        self.installed()
        r = self.gl("ANSWERS=(y ''); action_uninstall", env={"FAIL_DOWN": "1"})
        self.assertEqual((r.rc, self.compose.exists()), (0, False), r)
        self.assertIn("docker rm -f gitlab gitlab-runner", r.calls)


class Secrets(GitLab):
    CURL = r"""
printf '%s\n' "$*" >> "$STATE/curl"; cat >> "$STATE/headers"
[[ "$*" != *user/runners* ]] || echo '{"id":1,"token":"RUNNERSECRET"}'"""

    def test_setup_keeps_tokens_off_the_command_line(self):
        r = self.gl("random_str() { echo ADMINSECRET; }; configure_gitlab", stubs={"curl": self.CURL})
        self.assertEqual(r.rc, 0, r)
        self.assertFalse([c for c in r.calls if "SECRET" in c], r)
        env = (self.tmp / "state/env").read_text()
        self.assertRegex(env, r"(?m)^SETUP_TOKEN=ADMINSECRET$")
        self.assertRegex(env, r"(?m)^CI_SERVER_TOKEN=RUNNERSECRET$")
        heads = (self.tmp / "state/headers").read_text().splitlines()
        self.assertEqual(set(heads), {"PRIVATE-TOKEN: ADMINSECRET"})

    def test_the_admin_token_is_revoked_even_when_stopped(self):
        stop = "random_str() { echo T; }; lan_url() { kill -TERM $$; }; trap 'exit 143' TERM; configure_gitlab"
        for code in ("random_str() { echo T; }; configure_gitlab", stop):
            with self.subTest(code[-40:]):
                r = self.gl(code, stubs={"curl": self.CURL})
                deletes = [c for c in r.calls if re.search(r"-X DELETE .*personal_access_tokens/self", c)]
                self.assertEqual(len(deletes), 1, r)

    def test_new_password_is_shown_but_not_on_the_command_line(self):
        self.installed()
        r = self.gl("random_str() { echo NEWSECRET; }; PICKS=('Reset password' Back); ANSWERS=(y); admin_menu")
        self.assertIn("NEWSECRET", r.out)
        self.assertFalse([c for c in r.calls if "NEWSECRET" in c], r)
        self.assertRegex((self.tmp / "state/env").read_text(), r"(?m)^NEW_PW=NEWSECRET$")


class Status(GitLab):
    def test_address_check(self):
        for host, now, good in ((IP, IP, True), ("192.0.2.1", IP, False), ("git.lan", IP, True)):
            with self.subTest(host=host):
                self.installed(host=host)
                r = self.gl("action_status", ip=now)
                self.assertEqual("still has the address" in r.out, good, r)
                self.assertEqual("address changed" in r.out, not good, r)


class Registry(GitLab):
    def test_docker_trusts_the_registry_once(self):
        conf = self.write("etc-docker/daemon.json", '{"runtimes": {"nvidia": {"path": "x"}}}')
        r = self.gl(f"trust_registry {IP}; trust_registry {IP}")
        self.assertEqual(json.loads(conf.read_text()),
                         {"runtimes": {"nvidia": {"path": "x"}}, "insecure-registries": [f"{IP}:5050"]})
        self.assertEqual(r.calls.count("systemctl restart docker"), 1)

    def test_a_broken_file_is_left_alone(self):
        conf = self.write("etc-docker/daemon.json", "{broken")
        r = self.gl(f"trust_registry {IP}")
        self.assertEqual((r.rc, conf.read_text()), (0, "{broken"), r)
        self.assertNotIn("systemctl restart docker", r.calls)


if __name__ == "__main__":
    unittest.main()
