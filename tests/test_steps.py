#!/usr/bin/env python3
# Purpose: Without a terminal (a Webmin button) a long job shows every step's start, a bar, and that it still works
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_steps.py
# =============================================================================

import re
import unittest

from harness import ROOT, Script, TempCase

HERMES = Script("apps/setup-hermes.sh")
# a clock that runs 5 s per check, so waits take no real time
CLOCK = "sleep() { SECONDS=$(( SECONDS + 5 )); command sleep 0.02; }\n"


class Steps(TempCase):
    def run_code(self, code, env=None):
        return HERMES.run(CLOCK + code.replace("LOG", str(self.tmp / "steps.log")), env=env)

    def test_each_step_starts_with_the_bar(self):
        r = self.run_code("steps 2 LOG; step One true; step Two true")
        self.assertIn("[INFO] [--------------------] 1 of 2  One\n", r.out)
        self.assertIn("[INFO] [##########----------] 2 of 2  Two\n", r.out)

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
        return [(int(a), int(b), c) for a, b, c in re.findall(r"^\[INFO\] \[[#-]{20}\] (\d+) of (\d+)  (.*)$", out, re.M)]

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


class Convention(unittest.TestCase):
    def test_no_step_of_an_update_is_sent_to_dev_null(self):
        body = Script("apps/hermes-accounts.sh").func("google_update_tools")
        self.assertNotRegex(body, r"\bstep .*>\s*/dev/null", f"hides the step's start, see {ROOT.name}/AGENTS.md")


if __name__ == "__main__":
    unittest.main()
