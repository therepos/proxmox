#!/usr/bin/env python3
# Purpose: A long job shows every step, its count and that it still works, in a Webmin button and without any screen
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_steps.py
# =============================================================================

import re
import subprocess
import time
import unittest
import unittest.mock

from harness import ROOT, Script, TempCase

HERMES = Script("apps/setup-hermes.sh")
CLAUDE = Script("apps/setup-claudeubuntu.sh")
WEBMIN = Script("apps/setup-webmin.sh")
# a clock that runs 5 s per check, so waits take no real time
CLOCK = "sleep() { SECONDS=$(( SECONDS + 5 )); command sleep 0.02; }\n"


class Steps(TempCase):
    def run_code(self, code, env=None):
        return HERMES.run(CLOCK + code.replace("LOG", str(self.tmp / "steps.log")), env=env)

    def test_each_step_starts_with_its_count(self):
        r = self.run_code("steps 2 LOG; step One true; step Two true")
        self.assertIn("[INFO] 1 of 2  One\n", r.out)
        self.assertIn("[INFO] 2 of 2  Two\n", r.out)

    def test_a_long_step_says_it_still_works(self):
        r = self.run_code("steps 0 LOG; step Long command sleep 1")
        self.assertIn("[INFO] Long\n       still working  0:15\n       still working  0:30\n", r.out)

    def test_quiet_step_shows_its_start_only(self):
        r = self.run_code("steps 0 LOG; STEP_QUIET=1 step Quiet echo noise; step Loud echo sound")
        self.assertIn("[INFO] Quiet\n[INFO] Loud\n", r.out)
        self.assertNotIn("noise", r.out)
        self.assertIn("sound", r.out)

    def test_quiet_step_that_fails_shows_why(self):
        r = self.run_code("bad() { echo reason; return 3; }; steps 0 LOG; STEP_QUIET=1 step Quiet bad || echo rc=$?")
        self.assertIn("rc=3", r.out)
        self.assertRegex(r.text, r"\[FAIL\] Quiet")
        self.assertIn("reason", r.text)

    def test_part_of_a_longer_job_goes_on_counting_and_keeps_its_log(self):
        log = self.write("steps.log", "earlier\n")
        r = self.run_code("steps 3 LOG; step Part true", env={"STEPS_OF": "8", "STEPS_DONE": "5"})
        self.assertIn(" 6 of 8  Part\n", r.out)
        self.assertTrue(log.read_text().startswith("earlier\n"))


class Working(TempCase):
    def test_a_wait_ends_with_its_result_and_time(self):
        r = HERMES.run('working "Restarting Hermes..."; command sleep 1.1; ok "Hermes restarted"; ok Next')
        self.assertRegex(r.out, r"^\[INFO\] Restarting Hermes\n\[ OK \] Hermes restarted +0:0[12]\n\[ OK \] Next\n$")

    def test_times_line_up_whatever_the_address(self):
        code = ("steps 2 LOG; step 'Download Firefly' true; step 'Start Firefly' true\n"
                "working 'Waiting...'; ok 'Firefly started at http://255.255.255.255:65535'\n"
                "working 'Waiting...'; ok 'Firefly started at http://192.168.0.222:3600'\n")
        for script in (HERMES, CLAUDE, WEBMIN):
            with self.subTest(str(script)):
                r = script.run(CLOCK + code.replace("LOG", str(self.tmp / "steps.log")))
                done = [line for line in r.out.splitlines() if line.startswith("[ OK ]")]
                self.assertEqual(len(done), 4, r)
                cols = {re.search(r"\d+:\d\d$", line).start() for line in done}
                self.assertEqual(len(cols), 1, done)
                self.assertLessEqual(max(len(line) for line in done), 79)

    def test_a_long_wait_says_it_still_works(self):
        r = HERMES.run(CLOCK + 'working "Long..."; for i in 1 2 3 4; do command sleep 0.1; done; ok Done')
        self.assertIn("[INFO] Long\n       still working  0:15\n", r.out)

    def test_captured_output_stays_clean(self):
        r = HERMES.run('v="$(working "Looking..." >&2; echo value)"; printf "<%s>" "$v"')
        self.assertIn("<value>", r.out)

    def test_the_line_ends_with_the_script(self):
        # exec skips the script's own clean-up; the caller reads until every holder of the output is gone
        code = "\n".join([HERMES.block("admonition"), 'working "Long..."; exec true'])
        p = subprocess.run(["bash", "-c", code], text=True, capture_output=True, timeout=10)
        self.assertEqual((p.returncode, p.stdout), (0, "[INFO] Long\n"), p)

    def test_a_script_that_ignores_term_still_ends_its_wait(self):
        code = "\n".join([HERMES.block("admonition"), 'trap "" TERM; working "Long..."; ok Ready'])
        p = subprocess.run(["bash", "-c", code], text=True, capture_output=True, timeout=10)
        self.assertRegex(p.stdout, r"\[ OK \] Ready +0:0\d\n$")

    def test_nothing_draws_inside_a_step(self):
        r = HERMES.run(f'f() {{ working "Inner..."; ok "Inner done"; }}; steps 1 {self.tmp}/s.log; step Outer f')
        self.assertIn("1 of 1  Outer", r.out)
        self.assertNotIn("\033", r.out)


class Installers(TempCase):
    """Whole installs against stub commands: each slow command is a counted step, and a failed one stops the run."""

    def docker(self, **stubs):
        docker = Script("apps/setup-docker.sh")
        text = docker.text.replace(docker.block("root"), "")   # it would start the published script through sudo
        with unittest.mock.patch.object(docker, "text", text):
            return docker.main(
            env={"UNIT_DIR": str(self.tmp), "WD_STATE_DIR": str(self.tmp / "wd"), "MAIL_CONF": str(self.tmp / "none")},
            paths={"/var/log": self.tmp / "log", "/etc/apt": self.tmp / "apt", "/var/lib/apt": self.tmp / "aptlib",
                   "command -v docker": f"test -f {self.tmp}/done", "[[ $EUID -eq 0 ]]": "true"},
            stubs={"apt-get": f'[[ "$*" != *docker-ce* ]] || touch {self.tmp}/done', "curl": "echo key", "gpg": 'cat >"${!#}"',
                   "docker": "echo Docker version 29.1, build x", "systemctl": "[[ $1 != is-enabled ]]", "chmod": "", **stubs})

    def test_docker_installs_in_four_steps(self):
        (self.tmp / "apt/sources.list.d").mkdir(parents=True)
        r = self.docker()
        self.assertEqual(r.rc, 0, r)
        for line in ("1 of 4  Updating the package lists", "2 of 4  Installing prerequisites",
                     "3 of 4  Adding Docker's repository", "4 of 4  Installing Docker"):
            self.assertIn(line, r.out)
        self.assertIn("[ OK ] Docker version 29.1 is running", r.out)
        self.assertIn("download.docker.com", (self.tmp / "apt/sources.list.d/docker.list").read_text())

    def test_docker_stops_when_its_repository_is_not_added(self):
        (self.tmp / "apt/sources.list.d").mkdir(parents=True)
        r = self.docker(gpg="cat >/dev/null; exit 2")
        self.assertNotEqual(r.rc, 0)
        self.assertIn("[FAIL] Docker's repository was not added", r.text)
        self.assertFalse([c for c in r.calls if "docker-ce" in c])
        self.assertFalse((self.tmp / "apt/keyrings/docker.gpg").exists())

    def test_kasm_passwords_stay_out_of_the_log(self):
        kasm = Script("apps/setup-kasm.sh")
        self.write("kasm_release/install.sh", 'echo "  password: s3cret"; echo "args $#"; exit 4')
        r = kasm.run(f"KASM_DL={self.tmp}; steps 1 {self.tmp}/k.log; "
                     'step Installing kasm_installer --admin-password s3cret || echo "rc=$?"')
        self.assertIn("rc=4", r.out)
        self.assertNotIn("s3cret", r.text + (self.tmp / "k.log").read_text())


class UpdateCommands(TempCase):
    def test_the_result_does_not_read_as_progress(self):
        for new, on, want in ((1, 9, "1 command updated, 8 already up to date"), (0, 9, "all 9 commands already up to date"),
                              (9, 9, "9 commands updated")):
            r = Script("apps/setup-webmin.sh").run(
                f"is_installed() {{ :; }}; refresh_buttons() {{ N_NEW={new}; N_ON={on}; }}; cmd_update")
            self.assertEqual(r.out, f"[ OK ] Completed: {want}\n")


class WebminButton(TempCase):
    """A button as write_button writes it, run by sh as Webmin does."""

    def click(self, body, args="", stubs=None):
        job = self.write("job.sh", body if body.startswith("#!") else "\n".join(
            ["set -euo pipefail", HERMES.block("admonition"), HERMES.block("steps"), f"steps 2 {self.tmp}/steps.log", body]))
        r = WEBMIN.run(f"""WEBMIN_CUSTOM={self.tmp}/custom; button_params() {{ :; }}
            button_cmd() {{ echo 'bash {job} {args}'; }}; write_button "Update Commands"
            sh -c "$(head -1 "$(button_file "Update Commands")")" && echo rc=0 || echo rc=$?""", stubs=stubs)
        self.assertIn('<pre class="live">', r.out)
        return r.out

    def test_the_live_line_turns_and_counts(self):
        out = self.click('step "One <a>" sleep 1.2; step Two true')
        self.assertRegex(out, r"<s>\[ [|/\\-]  \] 1 of 2  One &lt;a&gt;  0:0\d</s>")
        self.assertGreater(len(set(re.findall(r"<s>\[ (.)  \] 1 of 2", out))), 1)
        self.assertRegex(out, r'<span><b style="color:#\w+">\[ OK \]</b> One &lt;a&gt;\s+0:0\d\n</span>')
        self.assertNotIn("still working", out)
        self.assertNotIn("\x1b", out)
        self.assertIn("rc=0", out)

    def test_a_failure_keeps_its_reason_and_exit_code(self):
        out = self.click('bad() { echo "no <net>"; return 3; }; step One bad || exit 7')
        self.assertIn("[FAIL]</b> One", out)
        self.assertIn("no &lt;net&gt;", out)
        self.assertIn("rc=7", out)

    def test_captured_and_saved_output_holds_no_live_line(self):
        out = self.click('x="$(busy Wait; sleep 0.6; busy_done; echo clean)"; echo "got:$x."; '
                         f'step One sleep 0.6 >{self.tmp}/saved; cat {self.tmp}/saved')
        self.assertIn("got:clean.", out)
        self.assertNotIn("<s>[", out)
        self.assertIn("1 of 2  One", out)

    def test_a_script_that_logs_keeps_its_live_line(self):
        out = self.click(f'log_to {self.tmp}/run.log; step One sleep 1.2; printf "a\\r\\n"; ok Last; exit 5')
        self.assertRegex(out, r"<s>\[ [|/\\-]  \] 1 of 2  One  0:0\d</s>")
        self.assertNotIn("still working", out)
        self.assertRegex(out, r"Last\n</span>(<s></s>)?</pre>")
        self.assertIn("rc=5", out)
        log = self.tmp / "run.log"          # its writer may end a moment after the page
        for _ in range(20):
            if "Last" in log.read_text():
                break
            time.sleep(0.1)
        self.assertRegex(log.read_text(), r"^\[ OK \] One +0:0\d\na\n\[ OK \] Last\n$")

    def test_a_wait_and_a_download_are_live(self):
        out = self.click('working "Restarting Hermes..."; sleep 1.2; ok "Hermes restarted"\n'
                         + Script("apps/setup-llama.sh").func("hf_get") + "\nHF_REPO=a/b\n"
                         + f'curl() {{ for i in 1 2 3; do printf 12345 >>{self.tmp}/part; sleep 0.6; done; }}\n'
                         + f'hf_get x.gguf {self.tmp}/part 15 "Downloading x.gguf"')
        self.assertRegex(out, r"<s>\[ .  \] Restarting Hermes  0:0\d</s>")
        self.assertRegex(out, r"\[ OK \]</b> Hermes restarted +0:0\d")
        self.assertRegex(out, r"<s>\[ .  \] Downloading x\.gguf  (33|66)%  0:0\d</s>")
        self.assertRegex(out, r"\[ OK \]</b> Downloading x\.gguf +0:0\d")

    def test_update_hermes_as_a_whole_script(self):
        # without the root block, which would start the published script again through sudo
        text = HERMES.text.replace(HERMES.block("root"), "").replace("/etc/pve", str(self.tmp / "pve")).replace('LOG_DIR="/var/log"', f'LOG_DIR="{self.tmp}"')
        self.write("pve/.version")
        self.write("pve/lxc/120.conf", "hostname: hermes\n")
        pct = """case "$*" in
            *"compose pull"*) sleep 1.2; echo "Image pulled" ;;
            *google_client_secret*) exit 1 ;;
            *"--format"*) echo "Up 1 second" ;;
            *"docker inspect -f"*Config.Image*) echo "sha256:1 img:latest true/false" ;;
            *"docker inspect -f"*) echo "true false 0" ;;
        esac"""
        llm = self.write("llm.sh", "\n".join(["set -euo pipefail", HERMES.block("admonition"), HERMES.block("steps"),
                                             f'steps 3 "{self.tmp}/x.steps"; step "Adding rules" sleep 1.2']))
        out = self.click(text, "update", {"pct": pct, "pveversion": "", "wget": f"cat {llm}", "sleep": 'command -p sleep "$(( ${1%.*} > 2 ? 0 : 1 ))"'})
        self.assertRegex(out, r"<s>\[ .  \] 1 of 7  Downloading the latest version  0:0\d</s>")
        self.assertRegex(out, r"<s>\[ .  \] 5 of 7  Adding rules  0:0\d</s>")
        self.assertRegex(out, r"\[ OK \]</b> Completed: updated in \d+:\d\d\n")
        self.assertNotIn("still working", out)
        self.assertNotIn("Image pulled", out)
        self.assertIn("rc=0", out)

    def test_lines_redrawn_by_other_programs_stay_one_line(self):
        out = self.click("printf 'Reading 5%%\\rReading 100%%\\r\\nend'")
        self.assertIn("<span>Reading 100%\n</span>", out)
        self.assertNotIn("<span>Reading 5%", out)
        self.assertIn("<s>end</s></pre>", out)


class HermesUpdate(TempCase):
    def update(self, google, pull="exit 0", changed=True):
        """setup-hermes.sh's update with the parts it downloads taken from this repo's scripts, on stub commands."""
        sums = self.tmp / "installed"
        code = f"""
            EXISTING_CTID=120; DATA_DIR=/opt/hermes; HOST_DATA=/x; LOG_FILE={self.tmp}/log; CHAT_DEFAULTS_MARK=m; LINK_CARDS_MARK=m; QUICK_MARK=m
            ghb_remove() {{ :; }}; dash_migrate() {{ :; }}; google_deps() {{ echo pip; }}; run_data() {{ echo quiet; }}
            run_accounts() {{ bash {self.part("hermes-accounts", "google_update_tools 120")}; }}
            run_llm() {{ bash {self.part("hermes-llm", 'steps 3 "$LOG_FILE.steps"; step "Adding rules" true; step_skip "Restarting Hermes"; step "Rules ready" true')}; }}
            action_update"""
        pct = f"""case "$*" in
            *google_client_secret*) exit {0 if google else 1} ;;
            *"compose pull"*) echo "Image pulled"; {pull} ;;
            *"for c in gc"*) {"echo x >>" + str(sums) if changed else ":"}; echo "cmd /gc $(cat {sums} 2>/dev/null | wc -l)" ;;
            *"--format"*) echo "Up 1 second" ;;
            *"docker inspect -f"*Config.Image*) echo "sha256:1 img:latest true/false" ;;
            *"docker inspect -f"*) echo "true false 0" ;;
        esac"""
        return HERMES.run(CLOCK + code, stubs={"pct": pct})

    def part(self, name, call):
        """A file that runs call with the functions of a supporting script, as its own process."""
        s = Script(f"apps/{name}.sh")
        text = "\n".join(["set -euo pipefail", s.block("admonition"), s.block("steps"),
                          *(b[-1] for b in s.funcs.values()),
                          f"DATA_DIR=/opt/hermes; LOG_FILE={self.tmp}/log; GO_CMDS=gc; GO_SKILLS=s; GO_FRESH=0; GO_RESTART={self.tmp}/restart",
                          "google_helper_ready() { echo quiet; }", CLOCK, call])
        return self.write(f"{name}.sh", text)

    @staticmethod
    def counts(out):
        return [(int(a), int(b), c) for a, b, c in re.findall(r"^\[INFO\] (\d+) of (\d+)  (.*)$", out, re.M)]

    def test_one_bar_over_all_parts(self):
        r = self.update(google=True)
        self.assertEqual(r.rc, 0, r)
        self.assertEqual(self.counts(r.out), [
            (1, 9, "Downloading the latest version"), (2, 9, "Starting Hermes"), (3, 9, "Checking the Google libraries"),
            (4, 9, "Checking file permissions"), (5, 9, "Updating commands and skills"), (6, 9, "Restarting Hermes"),
            (7, 9, "Adding rules"), (9, 9, "Rules ready")], r)
        self.assertRegex(r.out.strip().splitlines()[-1], r"^\[ OK \] Completed: updated in \d+:\d\d$")

    def test_the_lines_add_up_to_the_total(self):
        for google, changed, total in ((True, True, 9), (True, False, 9), (False, True, 7)):
            with self.subTest(google=google, changed=changed):
                r = self.update(google, changed=changed)
                done = re.findall(r"^\[ OK \] (.*?)  +(?:\d+:\d\d|not needed)$", r.out, re.M)
                self.assertEqual(len(done), total, r)
                self.assertEqual(len(re.findall(r"^\[ OK \]", r.out, re.M)), total + 1, r)
                self.assertNotRegex(r.out, r"(?m)^(pip|quiet)$")

    def test_without_google(self):
        r = self.update(google=False)
        self.assertEqual([c[:2] for c in self.counts(r.out)], [(1, 7), (2, 7), (3, 7), (4, 7), (5, 7), (7, 7)], r)

    def test_failed_download_starts_the_old_version_again(self):
        r = self.update(google=True, pull="exit 1")
        self.assertNotEqual(r.rc, 0)
        self.assertTrue(any("docker compose up -d" in c for c in r.calls), r)
        self.assertNotIn("Completed", r.text)


def counts(out):
    return [(int(a), int(b), c) for a, b, c in re.findall(r"^\[INFO\] (\d+) of (\d+)  (.*)$", out, re.M)]


class ClaudeUbuntu(TempCase):
    VARS = ("BROWSER_KEY_FILE", "BROWSER_KEY_URL", "BROWSER_KEY_FPR", "BROWSER_REPO_LINE")
    BRAVE_REPO = "deb https://brave-browser-apt-release.s3.brave.com stable main\n"

    def setup_code(self, desktop="1.0", brave="1.1", kasm="1", claude=True, repo=True, default="brave-browser", selkies=""):
        """Settings and package versions as files, so a stub apt-get can change them."""
        for name, ver in (("claude-desktop", desktop), ("brave-browser", brave), ("kasmvncserver", kasm), ("selkies", selkies)):
            self.write(f"pkg/{name}", ver)
        if claude:
            self.write(".local/bin/claude", "#!/bin/bash\necho '2.1.0 (Claude Code)'\n").chmod(0o755)
        t = self.tmp
        self.write("apt/brave.list" if repo else "apt/other.list", self.BRAVE_REPO if repo else "")
        self.write(".config/xfce4/helpers.rc", f"WebBrowser={default}\n" if default else "")
        return f"""
            CLAUDE_USER=u; CLAUDE_WORKDIR={t}; STREAM_DEFAULT=s; CONF_FILE={t}/conf; WEBMIN_CUSTOM={t}/custom
            RC_SERVICE_FILE={t}/claude-rc.service; DESKTOP_SERVICE_FILE={t}/claude-desktop.service; STEPS_FILE={t}/steps.log
            APT_SOURCES={t}/apt; BROWSER_REPO_FILE={t}/apt/new.list; BROWSER_KEY_FILE={t}/key
            SELKIES_SERVICE=claude-selkies; SELKIES_SERVICE_FILE={t}/claude-selkies.service; SELKIES_PORT=2
            load_conf() {{ :; }}; user_home() {{ echo {t}; }}; as_user() {{ shift; "$@"; }}; chown() {{ :; }}
            brave_installed() {{ [[ -s {t}/pkg/brave-browser ]]; }}
            pkg_ver() {{ cat {t}/pkg/$1 2>/dev/null || true; }}
            """

    @staticmethod
    def fpr():
        return CLAUDE.var("BROWSER_KEY_FPR").split('"')[1]

    def update(self, apt="", more="", **kw):
        code = self.setup_code(**kw) + more
        stubs = {"apt-get": f'echo "Reading database ... 5%"\n{apt}', "systemctl": "exit 0", "update-alternatives": "exit 0",
                 "xdg-mime": "exit 0", "curl": "exit 0", "gpg": f"echo 'fpr:::::::::{self.fpr()}:'"}
        return CLAUDE.run(CLOCK + code + "do_update", vars=self.VARS, stubs=stubs)

    def test_one_bar_and_an_end(self):
        r = self.update(apt=f'case "$*" in *claude-desktop*) printf 2.0 >{self.tmp}/pkg/claude-desktop ;; esac')
        self.assertEqual(r.rc, 0, r)
        self.assertEqual(counts(r.out), [
            (1, 4, "Updating Claude Code"), (2, 4, "Updating package lists"),
            (3, 4, "Updating Claude Desktop"), (4, 4, "Updating Brave")], r)
        self.assertNotIn("Reading database", r.text)
        self.assertIn("[ OK ] Claude Code 2.1.0, Desktop 2.0, Brave 1.1\n", r.out)
        self.assertRegex(r.out.strip().splitlines()[-1],
                         r"^\[ OK \] Completed: updated in \d+:\d\d\. Restart Claude Desktop to use it\.$")

    def test_brave_already_there_is_only_updated(self):
        r = self.update()
        brave = [c for c in r.calls if "brave" in c]
        self.assertEqual(brave, ["apt-get install -y -qq --only-upgrade brave-browser"], r)
        self.assertFalse([c for c in r.calls if c.startswith(("curl", "xdg-mime", "update-alternatives"))], r)
        self.assertNotIn("default browser", r.out)

    def test_missing_brave_is_installed_and_made_the_default(self):
        for old in ("", "firefox"):
            with self.subTest(old=old):
                r = self.update(brave="", repo=False, default=old)
                self.assertEqual(counts(r.out)[-1], (4, 4, "Installing Brave"), r)
                self.assertIn("apt-get install -y -qq brave-browser xdg-utils", r.calls)
                self.assertIn("brave-browser-apt-release", (self.tmp / "apt/new.list").read_text())
                self.assertEqual((self.tmp / ".config/xfce4/helpers.rc").read_text(), "WebBrowser=brave-browser\n")
                self.assertFalse([c for c in r.calls if "firefox" in c], r)
                (self.tmp / "apt/new.list").unlink()

    def test_a_browser_the_user_chose_stays(self):
        self.update(brave="", default="google-chrome")
        self.assertEqual((self.tmp / ".config/xfce4/helpers.rc").read_text(), "WebBrowser=google-chrome\n")

    def test_a_wrong_key_stops_brave(self):
        with unittest.mock.patch.object(ClaudeUbuntu, "fpr", staticmethod(lambda: "BAD")):
            r = self.update(brave="", repo=False)
        self.assertIn("Brave key fingerprint mismatch", r.text)
        self.assertFalse((self.tmp / "apt/new.list").exists())
        self.assertIn(", 1 step failed.", r.err)

    def test_selkies_is_updated_and_started_again(self):
        self.write("claude-selkies.service", "x")
        r = self.update(selkies="2.3", more=f"add_selkies() {{ printf 2.4 >{self.tmp}/pkg/selkies; }}\n")
        self.assertEqual(r.rc, 0, r)
        self.assertEqual(counts(r.out)[-1], (5, 5, "Updating Selkies"), r)
        self.assertIn("systemctl restart claude-selkies", r.calls)
        self.assertIn(", Selkies 2.4\n", r.out)

    def test_selkies_unchanged_keeps_running(self):
        self.write("claude-selkies.service", "x")
        r = self.update(selkies="2.3", more="add_selkies() { :; }\n")
        self.assertNotIn("systemctl restart claude-selkies", r.calls)

    ALONE = 'CLAUDE_SCREEN=selkies; DESKTOP_SERVICE=claude-desktop; SELKIES_MAX_KBPS=6000; SELKIES_PW_FILE=/x/selkies.pw\n'

    def alone(self, answer="", old="ExecStart=/usr/bin/selkies session --session xfce --public\n", **kw):
        """Update where Selkies runs the desktop alone, its service written by an older version."""
        unit = self.write("claude-desktop.service", old)
        more = self.ALONE + 'findmnt() { :; }\n' + (f'confirm() {{ echo "ASK $1"; {answer}; }}\n' if answer else "")
        return unit, self.update(selkies="2.3", more=more + "add_selkies() { :; }\n", **kw)

    def test_an_older_selkies_desktop_gets_the_new_service_at_the_next_restart(self):
        unit, r = self.alone()   # no terminal: nothing restarts without a yes
        self.assertEqual(r.rc, 0, r)
        self.assertIn("ExecStart=/usr/bin/selkies session --session xfce --quarantine-xdg=off --public ", unit.read_text())
        self.assertIn("systemctl daemon-reload", r.calls)
        self.assertNotIn("systemctl restart claude-desktop", r.calls)
        self.assertRegex(r.out.strip().splitlines()[-1], r"Completed: updated in \d+:\d\d\. Restart the VM for the new desktop settings\.$")

    def test_a_yes_restarts_the_desktop_with_the_new_service(self):
        unit, r = self.alone(answer="true", apt=f'case "$*" in *claude-desktop*) printf 2.0 >{self.tmp}/pkg/claude-desktop ;; esac')
        self.assertEqual(r.rc, 0, r)
        self.assertIn("ASK Desktop settings changed. Restart it now? Open apps close.", r.out)
        self.assertIn(" --quarantine-xdg=off ", unit.read_text())
        self.assertIn("systemctl restart claude-desktop", r.calls)
        self.assertRegex(r.out.strip().splitlines()[-1], r"Completed: updated in \d+:\d\d\.$")   # the app restarted too

    def test_a_current_selkies_desktop_is_left_running(self):
        unit, r = self.alone()
        now = unit.read_text()
        unit2, r = self.alone(answer="false", old=now)
        self.assertNotIn("ASK", r.out)
        self.assertEqual(unit2.read_text(), now)
        self.assertNotIn("systemctl daemon-reload", r.calls)
        self.assertNotIn("Restart the VM", r.out)

    def test_the_kasmvnc_desktop_is_not_touched(self):
        unit = self.write("claude-desktop.service", "ExecStart=/usr/bin/vncserver :1\n")
        r = self.update(selkies="2.3", more="add_selkies() { :; }\n")
        self.assertEqual(unit.read_text(), "ExecStart=/usr/bin/vncserver :1\n")
        self.assertNotIn("Restart the VM", r.out)

    def test_without_the_desktop(self):
        r = self.update(desktop="")
        self.assertEqual([c[:2] for c in counts(r.out)], [(1, 1)], r)

    def test_a_failed_step_goes_on_and_is_named(self):
        r = self.update(apt='case "$*" in *claude-desktop*) echo "E: held packages"; exit 100 ;; esac')
        self.assertEqual(len(counts(r.out)), 4, r)
        self.assertRegex(r.text, r"\[FAIL\] Updating Claude Desktop")
        self.assertIn("E: held packages", r.text)
        self.assertRegex(r.err, r"\[WARN\] Completed: updated in \d+:\d\d, 1 step failed\.")

    def old_service(self, **kw):
        self.write("claude-rc.service", "x")
        button = self.write("custom/1790200009.cmd", f"if [ -f {self.tmp}/claude-rc.service ]; then update; fi\n")
        return self.update(**kw), button

    def test_update_removes_the_old_remote_control_service(self):
        r, button = self.old_service()
        self.assertEqual(r.rc, 0, r)
        self.assertFalse((self.tmp / "claude-rc.service").exists())
        self.assertIn("systemctl disable --now claude-rc", r.calls)
        self.assertEqual(button.read_text(), f"if [ -f {self.tmp}/claude-desktop.service ]; then update; fi\n")
        self.assertIn('CLAUDE_USER="u"', (self.tmp / "conf").read_text())

    def test_without_the_app_that_service_stays(self):
        r, _ = self.old_service(desktop="")
        self.assertTrue((self.tmp / "claude-rc.service").exists(), r)

    def test_install_counts_every_step(self):
        for new, total in ((True, 8), (False, 4)):
            with self.subTest(new=new):
                have = {"selkies": "2.3"} if not new else {"desktop": "", "brave": "", "kasm": ""}
                (self.tmp / ".local/bin/claude").unlink(missing_ok=True)
                code = self.setup_code(claude=not new, **have) + """
                    declared=$(install_steps)
                    ran=0; step() { ran=$(( ran + 1 )); [[ "$1" != *"Claude Code"* ]] || { mkdir -p "$(dirname "$(claude_bin u)")"; printf '#!/bin/bash\\n' >"$(claude_bin u)"; chmod +x "$(claude_bin u)"; }; }
                    remove_autologin() { :; }; ok() { :; }; info() { :; }
                    systemctl() { :; }; usermod() { :; }; update-alternatives() { :; }; fail() { :; }
                    DESKTOP_PORT=1; DESKTOP_PKGS=x; SLEEP_TARGETS=x; INSTALL_URL=x
                    install_packages; install_claude; install_desktop
                    echo "declared=$declared ran=$ran"
                    """
                r = CLAUDE.run(code, vars=self.VARS)
                self.assertIn(f"declared={total} ran={total}", r.out, r)


class Screen(unittest.TestCase):
    """Titles and messages share one width: 79, or a narrower window's."""
    LONG = "Claude Code 2.1.358, Claude Desktop 20.12914.0, Brave 1.101.68, Selkies 2.3.2-1"

    def test_a_message_of_72_characters_stays_on_one_line(self):
        self.assertEqual(CLAUDE.run(f'info "{"x" * 72}"').out, "[INFO] " + "x" * 72 + "\n")

    def test_a_longer_message_goes_on_under_its_text(self):
        r = CLAUDE.run(f'ok "{self.LONG}"; warn "{self.LONG}"')
        rest = "Claude Code 2.1.358, Claude Desktop 20.12914.0, Brave 1.101.68, Selkies\n       2.3.2-1\n"
        self.assertEqual(r.out, "[ OK ] " + rest)
        self.assertEqual(r.err, "[WARN] " + rest)

    def test_a_word_wider_than_the_screen_is_cut(self):
        self.assertEqual(CLAUDE.run(f'info "{"y" * 100}"').out, "[INFO] " + "y" * 72 + "\n       " + "y" * 28 + "\n")

    def test_a_line_that_goes_on_sits_under_the_message(self):
        r = CLAUDE.run(f'ok "3 disks found"; cont "Largest: sda"; cont "  - {self.LONG}"; cont "1. {self.LONG}"; '
                       f'cont --whole "{self.LONG}"; printf "a\\n  b\\n" | cont; info "Log:\n  one"')
        self.assertEqual(r.out.splitlines(), [
            "[ OK ] 3 disks found",
            "       Largest: sda",
            "         - Claude Code 2.1.358, Claude Desktop 20.12914.0, Brave 1.101.68,",
            "           Selkies 2.3.2-1",
            "       1. Claude Code 2.1.358, Claude Desktop 20.12914.0, Brave 1.101.68,",
            "          Selkies 2.3.2-1",
            "       " + self.LONG, "       a", "         b", "[INFO] Log:", "         one"], r)

    def test_text_of_spaces_only_ends(self):
        self.assertEqual(CLAUDE.run('cont "$(printf "%200s" "")x"; echo end', timeout=20).out.splitlines()[-1], "end")

    def test_the_title_is_as_wide_as_a_full_message(self):
        lines = CLAUDE.run('_banner "Title"').out.splitlines()
        self.assertEqual([lines[1], lines[3]], ["=" * 79] * 2, lines)

    def test_a_narrow_window_narrows_the_title_and_the_messages(self):
        r = CLAUDE.run(f'_banner "Title"; info "{self.LONG}"', stubs={"stty": "echo 24 50"}, paths={"</dev/tty": "</dev/null"})
        lines = r.out.splitlines()
        self.assertEqual(lines[1], "=" * 49, r)
        self.assertEqual(lines[4:], ["[INFO] Claude Code 2.1.358, Claude Desktop", "       20.12914.0, Brave 1.101.68, Selkies",
                                     "       2.3.2-1"], r)

    def test_a_window_the_size_cannot_be_read_of_counts_as_wide(self):
        r = CLAUDE.run('_banner "Title"', stubs={"stty": "exit 1"}, paths={"</dev/tty": "</dev/null"})
        self.assertEqual(r.out.splitlines()[1], "=" * 79, r)


class Convention(unittest.TestCase):
    def test_no_step_of_an_update_is_sent_to_dev_null(self):
        body = Script("apps/hermes-accounts.sh").func("google_update_tools")
        self.assertNotRegex(body, r"\bstep .*>\s*/dev/null", f"hides the step's start, see {ROOT.name}/AGENTS.md")


if __name__ == "__main__":
    unittest.main()
