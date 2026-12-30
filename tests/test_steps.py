#!/usr/bin/env python3
# Purpose: Without a terminal (a Webmin button) a long job shows every step's start, its count, and that it still works
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_steps.py
# =============================================================================

import re
import unittest
import unittest.mock

from harness import ROOT, Script, TempCase

HERMES = Script("apps/setup-hermes.sh")
CLAUDE = Script("apps/setup-claudeubuntu.sh")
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


class HermesUpdate(TempCase):
    def update(self, google, pull="exit 0"):
        """setup-hermes.sh's update with the parts it downloads taken from this repo's scripts, on stub commands."""
        sums = self.tmp / "installed"
        code = f"""
            EXISTING_CTID=120; DATA_DIR=/opt/hermes; HOST_DATA=/x; LOG_FILE={self.tmp}/log; CHAT_DEFAULTS_MARK=m; LINK_CARDS_MARK=m
            ghb_remove() {{ :; }}; dash_migrate() {{ :; }}; google_deps() {{ echo pip; }}
            run_accounts() {{ bash {self.part("hermes-accounts", "google_update_tools 120")}; }}
            run_llm() {{ bash {self.part("hermes-llm", 'steps 3 "$LOG_FILE.steps"; step "Adding rules" true; step "Rules ready" true')}; }}
            action_update"""
        pct = f"""case "$*" in
            *google_client_secret*) exit {0 if google else 1} ;;
            *"compose pull"*) echo "Image pulled"; {pull} ;;
            *"for c in gc"*) echo x >>{sums}; echo "cmd /gc $(wc -l <{sums})" ;;
            *"--format"*) echo "Up 1 second" ;;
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
            (1, 8, "Downloading the latest version"), (2, 8, "Starting Hermes"), (3, 8, "Checking the Google libraries"),
            (4, 8, "Updating commands and Google skills"), (5, 8, "Restarting Hermes"),
            (6, 8, "Adding rules"), (7, 8, "Rules ready")], r)
        self.assertRegex(r.out.strip().splitlines()[-1], r"^\[ OK \] Update finished in \d+:\d\d\.")

    def test_without_google(self):
        r = self.update(google=False)
        self.assertEqual([c[:2] for c in self.counts(r.out)], [(1, 6), (2, 6), (3, 6), (4, 6), (5, 6)], r)

    def test_failed_download_starts_the_old_version_again(self):
        r = self.update(google=True, pull="exit 1")
        self.assertNotEqual(r.rc, 0)
        self.assertTrue(any("docker compose up -d" in c for c in r.calls), r)
        self.assertNotIn("Update finished", r.text)


def counts(out):
    return [(int(a), int(b), c) for a, b, c in re.findall(r"^\[INFO\] (\d+) of (\d+)  (.*)$", out, re.M)]


class ClaudeUbuntu(TempCase):
    VARS = ("SERVICE_NAME", "BROWSER_KEY_FILE", "BROWSER_KEY_URL", "BROWSER_KEY_FPR", "BROWSER_REPO_LINE")
    BRAVE_REPO = "deb https://brave-browser-apt-release.s3.brave.com stable main\n"

    def setup_code(self, desktop="1.0", brave="1.1", kasm="1", claude=True, repo=True, default="brave-browser"):
        """Settings and package versions as files, so a stub apt-get can change them."""
        for name, ver in (("claude-desktop", desktop), ("brave-browser", brave), ("kasmvncserver", kasm)):
            self.write(f"pkg/{name}", ver)
        if claude:
            self.write(".local/bin/claude", "#!/bin/bash\necho '2.1.0 (Claude Code)'\n").chmod(0o755)
        t = self.tmp
        self.write("apt/brave.list" if repo else "apt/other.list", self.BRAVE_REPO if repo else "")
        self.write(".config/xfce4/helpers.rc", f"WebBrowser={default}\n" if default else "")
        return f"""
            CLAUDE_USER=u; CLAUDE_WORKDIR={t}; CLAUDE_RC_NAME=s; SERVICE_FILE={t}/none; STEPS_FILE={t}/steps.log
            APT_SOURCES={t}/apt; BROWSER_REPO_FILE={t}/apt/new.list; BROWSER_KEY_FILE={t}/key
            load_conf() {{ :; }}; user_home() {{ echo {t}; }}; as_user() {{ shift; "$@"; }}; chown() {{ :; }}
            brave_installed() {{ [[ -s {t}/pkg/brave-browser ]]; }}
            pkg_ver() {{ cat {t}/pkg/$1 2>/dev/null || true; }}
            """

    @staticmethod
    def fpr():
        return CLAUDE.var("BROWSER_KEY_FPR").split('"')[1]

    def update(self, apt="", **kw):
        code = self.setup_code(**kw)
        stubs = {"apt-get": f'echo "Reading database ... 5%"\n{apt}', "systemctl": "exit 0", "update-alternatives": "exit 0",
                 "xdg-mime": "exit 0", "curl": "exit 0", "gpg": f"echo 'fpr:::::::::{self.fpr()}:'"}
        return CLAUDE.run(CLOCK + code + "do_update", vars=self.VARS, stubs=stubs)

    def test_one_bar_and_an_end(self):
        r = self.update(apt=f'case "$*" in *claude-desktop*) printf 2.0 >{self.tmp}/pkg/claude-desktop ;; esac')
        self.assertEqual(r.rc, 0, r)
        self.assertEqual(counts(r.out), [
            (1, 5, "Updating Claude Code"), (2, 5, "Restarting Remote Control"), (3, 5, "Updating package lists"),
            (4, 5, "Updating Claude Desktop"), (5, 5, "Updating Brave")], r)
        self.assertNotIn("Reading database", r.text)
        self.assertIn("[ OK ] Claude Code 2.1.0, Claude Desktop 2.0, Brave 1.1\n", r.out)
        self.assertRegex(r.out.strip().splitlines()[-1],
                         r"^\[ OK \] Update finished in \d+:\d\d\. Restart Claude Desktop to use it\.$")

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
                self.assertEqual(counts(r.out)[-1], (5, 5, "Installing Brave"), r)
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
        self.assertIn("failed steps: 1.", r.err)

    def test_without_the_desktop(self):
        r = self.update(desktop="")
        self.assertEqual([c[:2] for c in counts(r.out)], [(1, 2), (2, 2)], r)

    def test_a_failed_step_goes_on_and_is_named(self):
        r = self.update(apt='case "$*" in *claude-desktop*) echo "E: held packages"; exit 100 ;; esac')
        self.assertEqual(len(counts(r.out)), 5, r)
        self.assertRegex(r.text, r"\[FAIL\] Updating Claude Desktop")
        self.assertIn("E: held packages", r.text)
        self.assertRegex(r.err, r"\[WARN\] Update finished in \d+:\d\d, failed steps: 1\.")

    def restart(self, active, journal=""):
        code = self.setup_code() + f"""
            SERVICE_FILE={self.tmp}/svc; : >"$SERVICE_FILE"; TMUX_SESSION=s
            step() {{ shift; "$@"; }}; as_user() {{ :; }}; command() {{ [[ "$1" == -v ]] && echo /usr/bin/tmux; }}; sleep() {{ :; }}
            restart_remote"""
        return CLAUDE.run(code, vars=self.VARS, stubs={
            "systemctl": f'[[ "$1" != is-active ]] || {{ n=$(($(cat {self.tmp}/n 2>/dev/null || echo 0) + 1)); echo $n >{self.tmp}/n; {active}; }}',
            "journalctl": f'[[ "$1" != -t ]] || printf "%s" "{journal}"; [[ "$1" != -u ]] || echo "unit line"', "findmnt": "echo /"})

    def test_remote_control_up_on_the_second_try_is_no_failure(self):
        r = self.restart("(( n > 30 ))")
        self.assertEqual(r.rc, 0, r)

    def test_remote_control_that_quits_again_and_again_says_why(self):
        r = self.restart("(( n % 30 < 3 ))", journal="Error: Workspace not trusted\n\n")
        self.assertEqual(r.rc, 1, r)
        self.assertIn("       Error: Workspace not trusted\n", r.out)
        self.assertIn("[FAIL] Remote Control quits at start.", r.err)

    def test_without_claudes_lines_systemds_are_shown(self):
        self.assertIn("       unit line\n", self.restart("false").out)

    def test_install_counts_every_step(self):
        for new, total in ((True, 7), (False, 4)):
            with self.subTest(new=new):
                have = {} if not new else {"desktop": "", "brave": "", "kasm": ""}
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


class Convention(unittest.TestCase):
    def test_no_step_of_an_update_is_sent_to_dev_null(self):
        body = Script("apps/hermes-accounts.sh").func("google_update_tools")
        self.assertNotRegex(body, r"\bstep .*>\s*/dev/null", f"hides the step's start, see {ROOT.name}/AGENTS.md")


if __name__ == "__main__":
    unittest.main()
