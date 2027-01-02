#!/usr/bin/env python3
# Purpose: Tests of scripts/lint.sh in a small copy of the repo: versions, and problems it must not miss
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_lint.py
# =============================================================================

import datetime
import os
import re
import shutil
import subprocess
import unittest

from harness import ROOT, TempCase

README = "## Usage\n\nOne line.\n\n## Structure\n\n- **a** - text\n"
TODAY = datetime.datetime.now(datetime.timezone.utc).strftime("%Y.%m.%d")


class LintCase(TempCase):
    """A repo with two scripts; origin/main is its first commit."""

    MAIN, PART = "apps/setup-webmin.sh", "apps/webmin-gpu.sh"

    def setUp(self):
        super().setUp()
        self.repo = self.tmp / "repo"
        shutil.copytree(ROOT / "scripts", self.repo / "scripts", ignore=shutil.ignore_patterns("__pycache__"))
        (self.repo / "apps").mkdir()
        for f in (self.MAIN, self.PART):
            shutil.copy(ROOT / f, self.repo / f)
            self.edit(f, lambda s: re.sub(r'(?m)^SCRIPT_VERSION=.*', 'SCRIPT_VERSION="2020.01.01.1"', s, count=1))
        self.write("repo/README.md", README)
        self.write("repo/docs/setup-webmin.md", README)
        self.write("bin/shellcheck", "#!/bin/sh\nexit 0\n", 0o755)   # slow, and not what these tests are about
        self.env = {"PATH": f"{self.tmp}/bin:{os.environ['PATH']}", "HOME": str(self.tmp), "LANG": "C.UTF-8",
                    **{f"GIT_{who}_{k}": v for who in ("AUTHOR", "COMMITTER") for k, v in (("NAME", "t"), ("EMAIL", "t@t"))}}
        self.git("init", "-q", "-b", "main")
        self.commit()
        self.git("update-ref", "refs/remotes/origin/main", "HEAD")

    def git(self, *args):
        return subprocess.run(["git", *args], cwd=self.repo, env=self.env, check=True, text=True, capture_output=True).stdout

    def commit(self):
        self.git("add", "-A")
        self.git("commit", "-qm", "x")

    def edit(self, path, change):
        f = self.repo / path
        old = f.read_text()
        new = change(old)
        f.write_text(new)
        return old != new

    def lint(self, *args):
        r = subprocess.run(["bash", "scripts/lint.sh", *args], cwd=self.repo, env=self.env, text=True, capture_output=True)
        r.text = r.stdout + r.stderr
        return r

    def version(self, path):
        return re.search(r'(?m)^SCRIPT_VERSION="(.*)"', (self.repo / path).read_text())[1]


class Questions(LintCase):
    """Every question and typed value goes through question, which shows the way back."""

    def add(self, *lines):
        """What lint says about a script with these lines, each in a function of its own, and the question block."""
        more = "".join(f"x{i}() {{ local p c; {line}; }}\n" for i, line in enumerate(lines))
        self.edit(self.PART, lambda s: s + "\n# >>> question\n# <<< question\n" + more)
        r = self.lint()
        self.git("checkout", "-q", "--", self.PART)
        return r.text

    def test_a_question_asked_another_way_is_a_problem(self):
        lines = ('read -rp "${_ASK}Port [8080]: " p </dev/tty', 'read -rsp "${_ASK}Password: " p </dev/tty || p=""',
                 "read -r p </dev/tty", "rm -i /tmp/x", "python3 -c 'open(\"/dev/tty\")'")
        self.assertEqual(self.add(*lines).count("ask with question"), len(lines))

    def test_a_wait_for_any_key_and_the_answer_of_a_pipe_pass(self):
        lines = ("read -rsn1 -t 1 p </dev/tty", "read -rsn 1 p </dev/tty || true", 'read -rp "${_ASK}Port [8080]: " p', "rm -f /tmp/x")
        self.assertNotIn("ask with question", self.add(*lines))

    def test_every_question_says_what_back_does(self):
        lines = ('question p "Port [8080]: "', 'question -s p "Password: "; p="$p"', 'question p "VM $(name "$id") port: "')
        self.assertEqual(self.add(*lines).count("say what Back does"), len(lines))
        lines = ('question p "Port [8080]: " || { cancelled; return 0; }', 'question c "Remove it? [y/N]: " || c=n', 'question -s p "Password: " \\\n  || return 1',
                 'if question p "Port: "; then :; fi', 'while ! question p "Port: "; do :; done', 'question p "VM $(name "$id") port: " || return 1')
        self.assertNotIn("say what Back does", self.add(*lines))

    def test_back_is_never_yes(self):
        ask = 'question c "Use these? [Y/n]: " || '
        self.assertEqual(self.add(*(ask + a for a in ("c=y", 'c="y"', 'c=""', "c="))).count("Back would count as yes"), 4)
        self.assertNotIn("Back would count as yes", self.add(ask + "c=n", ask + "{ (( ! _BACK )) || return 0; c=y; }"))

    def test_the_rows_say_how_to_cancel_not_the_text(self):
        self.assertIn("leave out how to cancel", self.add('question p "Domain (Enter cancels): " || return 0'))

    def test_a_question_needs_the_block_and_fix_adds_it(self):
        self.edit(self.PART, lambda s: s + 'x() { local p; question p "Port [8080]: " || return 0; }\n')
        self.assertIn("has no question block", self.lint().text)
        self.assertNotIn("question", self.lint("--fix").text.replace("added question block", ""))
        self.assertIn("\nquestion() {\n", (self.repo / self.PART).read_text())

    def test_the_text_has_no_tag_or_spaces_in_front(self):
        r = self.add('question p "       Port [8080]: " || return 0', 'question p "${_ASK}Port [8080]: " || return 0', 'question p "Port: " || return 0')
        self.assertEqual(r.count("without leading spaces"), 2)
        self.assertIn("a question starts with the [ASK?] tag", self.add('read -rp "Port [8080]: " p'))

    def test_a_question_is_one_line_without_names(self):
        self.assertNotIn("keep it to 72", self.add('question p "' + "x" * 72 + '" || return 0'))
        self.assertIn("question is 73 characters", self.add('question p "' + "x" * 73 + '" || return 0'))
        self.assertIn("question lists names", self.add('question p "Remove ${all[*]}? [y/N]: " || return 0'))

    def test_the_tag_is_plain_text_without_a_terminal(self):
        block = (ROOT / self.MAIN).read_text().split("\n# >>> admonition\n", 1)[1].split("\n# <<< admonition\n", 1)[0]
        r = subprocess.run(["bash", "-c", block + '\nprintf "%s|" "$_ASK"'], text=True, capture_output=True)
        self.assertEqual(r.stdout, "[ASK?] |", r.stderr)

    def test_the_tag_has_a_colour_of_its_own(self):
        block = (ROOT / self.MAIN).read_text().split("\n# >>> admonition\n", 1)[1].split("\n# <<< admonition\n", 1)[0]
        r = subprocess.run(["bash", "-c", block + '\nprintf "%s" "$_ASK"; ok x; info x; warn x 2>&1; banner x'], text=True,
                           capture_output=True, env={"PATH": "/usr/bin:/bin", "FORCE_COLOR": "1"})
        self.assertTrue(r.stdout.startswith("\x1b[95m[ASK?]\x1b[0m "), r)
        self.assertEqual(r.stdout.count("\x1b[95m"), 1, r)


class Titles(LintCase):
    """Titles are the whole path, a list as a result goes through listed, and only the helpers show the keys."""

    def add(self, *lines):
        more = "".join(f"x{i}() {{ {line}; }}\n" for i, line in enumerate(lines))
        self.edit(self.PART, lambda s: s + more)
        r = self.lint()
        self.git("checkout", "-q", "--", self.PART)
        return r.text

    def test_a_title_starts_with_the_path(self):
        self.assertEqual(self.add('banner "Settings"', '_MENU_TITLE="Restore"', 'check_list "Step 2" x', '_banner "STEP 1"').count("is not the whole path"), 4)
        self.assertNotIn("is not the whole path", self.add('banner "$_TOP > Settings"', '_MENU_TITLE="$at > Restore"', '_MENU_TITLE=""',
                                                           'banner "${_MENU_TITLE:-$_TOP > Status}"', 'echo "banner x"'))

    def test_a_script_with_titles_has_a_name_for_them(self):
        says = "has titles but no name"
        self.assertNotIn(says, self.lint().text)
        self.edit(self.MAIN, lambda s: re.sub(r'(?m)^: "\$\{_TOP:=.*\n', "", s))
        self.assertIn(says, self.lint().text)

    def test_a_supporting_script_gets_the_path(self):
        self.assertIn('MENU_FROM="$_MENU_TITLE"', self.add('MENU_ROW="$_MENU_ROW" MENU_FROM="$_MENU_FROM" bash part.sh'))
        self.assertNotIn("pass the path", self.add('MENU_ROW="$_MENU_ROW" MENU_FROM="$_MENU_TITLE" bash part.sh'))

    def test_a_list_as_a_result_goes_through_listed(self):
        self.assertEqual(self.add('ok "Users: ${u[*]}"', 'st_warn "Shares: 2, ${u[*]}" x').count("a result that is a list"), 2)
        self.assertNotIn("a result that is a list", self.add('listed ok "Users:" 6 "${u[@]}"', 'ok "Users: ${#u[@]}"', 'ok "Installed ${u[*]}"'))

    def test_only_the_helpers_say_how_to_go_back(self):
        self.assertEqual(self.add('cont "<  Back"', 'echo " Esc  Main menu"', 'info "Press Esc to stop"').count("leave out how to go back"), 3)
        self.assertNotIn("leave out how to go back", self.add('menu "One" "Back"', 'info "Back up first"'))


class Indent(LintCase):
    """Text beside messages starts under their text, through cont."""

    def found(self, code):
        self.write("x.sh", f"x() {{\n{code}\n}}\n")
        return subprocess.run(["python3", str(ROOT / "scripts/lint-indent.py"), str(self.tmp / "x.sh")],
                              text=True, capture_output=True, check=True).stdout.count("|line ")

    def test_typed_spaces_beside_a_message_are_a_problem(self):
        for code in ('ok "Speed: 47"\necho "  GPU now: 1 %"', 'ok "a"\necho "       b"', 'info "a"\necho ""\necho "  b"',
                     'warn "a"\nprintf "    %s\\n" b', 'warn "a"\ntail x | sed "s/^/    /"', 'ok "a"\necho "To fix:"',
                     'echo "  Port  80"\nread -rp "${_ASK}Go on? [y/N] " a </dev/tty', 'info "a"\ncat <<EOF\n  b\nEOF'):
            with self.subTest(code):
                self.assertEqual(self.found(code), 1)

    def test_other_text_passes(self):
        for code in ('ok "a"\ncont "b"\ncont "  - c"', 'banner "Guide"\necho "  Open  x"', 'info "a"\nbanner "B"\necho "  c"',
                     'info "Nothing to do"; return\necho "  a"', 'ok "a"\nx=$(y && echo "  on")', 'ok "a"\ntail x | cont',
                     'ok "a"\ncat >f <<EOF\n  b\nEOF', 'case "$1" in\n-h|--help)\necho "  -y  yes"\n;;\n*) err "a"\nesac\nok "b"'):
            with self.subTest(code):
                self.assertEqual(self.found(code), 0)

    def test_fix_turns_a_plain_line_into_cont_and_keeps_its_level(self):
        self.edit(self.PART, lambda s: s + 'x() {\n    ok "a"\n    echo "  To fix:"\n    echo "    1. b"\n    echo "$c" | sed "s/^/  /"\n}\n')
        r = self.lint("--fix")
        self.assertIn('    cont "To fix:"\n    cont "  1. b"\n    echo "$c" | sed', (self.repo / self.PART).read_text())
        self.assertIn("text beside messages starts under their text", r.text)
        self.assertEqual(r.returncode, 1)


class Wording(LintCase):
    """Text on screen never says you or your."""

    def found(self, line):
        self.edit(self.PART, lambda s: s + line + "\n")
        r = self.lint()
        self.git("checkout", "-q", "--", self.PART)
        return "text on screen says" in r.text

    def test_the_words_are_a_problem_wherever_they_show(self):
        for line in ('x() { info "Open it in your browser"; }', "x() { echo 'You can close this'; }",
                     'x() { echo "Step # 2: you choose"; }', "x() { cat <<EOF\n  Log in with your account\nEOF\n}",
                     'x() { question e "Your email: " || return 0; }', 'x() { info "When you\'re ready"; }',
                     'x() { ok "Signed in as you"; }'):
            with self.subTest(line):
                self.assertTrue(self.found(line))

    def test_comments_and_the_account_name_pass(self):
        for line in ("# what you type", "x() { :; }  # your own sign-in", 'x() { [[ "$1" == you || " $* " == *" you "* ]]; }',
                     'x() { case "$1" in\n  you) : ;;\nesac; }', 'x() { y=(--account "you"); }', 'x() { info "Young yaks"; }'):
            with self.subTest(line):
                self.assertFalse(self.found(line))


class Versions(LintCase):
    def test_a_changed_script_gets_a_new_version_and_only_that_one(self):
        self.edit(self.MAIN, lambda s: s + "# changed\n")
        r = self.lint("--changed", "origin/main")
        self.assertEqual(r.returncode, 1, r.text)
        self.assertIn("SCRIPT_VERSION", r.text)
        r = self.lint("--fix")
        self.assertEqual(r.returncode, 0, r.text)
        self.assertEqual(self.version(self.MAIN), f"{TODAY}.1")
        self.assertEqual(self.version(self.PART), "2020.01.01.1")

    def test_a_second_change_the_same_day_counts_up(self):
        self.edit(self.MAIN, lambda s: s.replace("2020.01.01.1", f"{TODAY}.9"))
        self.commit()
        self.git("update-ref", "refs/remotes/origin/main", "HEAD")
        self.edit(self.MAIN, lambda s: s + "# changed\n")
        self.lint("--fix")
        self.assertEqual(self.version(self.MAIN), f"{TODAY}.10")

    def test_a_changed_part_gives_its_setup_script_a_new_version(self):
        self.edit(self.PART, lambda s: s + "# changed\n")
        r = self.lint("--fix", "--changed", "origin/main")
        self.assertEqual(r.returncode, 0, r.text)
        self.assertEqual([self.version(f) for f in (self.MAIN, self.PART)], [f"{TODAY}.1"] * 2)

    def test_a_branch_behind_main_leaves_scripts_it_did_not_change(self):
        # main moves on in both scripts, the branch only touches lint.sh (which checks every script)
        self.git("checkout", "-qb", "ahead")
        for f in (self.MAIN, self.PART):
            self.edit(f, lambda s: s.replace("2020.01.01.1", "2020.01.02.1") + "# newer\n")
        self.commit()
        self.git("update-ref", "refs/remotes/origin/main", "HEAD")
        self.git("checkout", "-q", "main")
        self.edit("scripts/lint.sh", lambda s: s + "# a comment\n")
        self.commit()
        r = self.lint("--fix", "--changed", "origin/main")
        self.assertEqual(r.returncode, 0, r.text)
        self.assertEqual(self.git("status", "--porcelain"), "", r.text)
        # a script it does change gets a version above the one on main
        self.edit(self.PART, lambda s: s + "# mine\n")
        self.lint("--fix", "--changed", "origin/main")
        self.assertEqual([self.version(f) for f in (self.MAIN, self.PART)], [f"{TODAY}.1"] * 2)


class NothingMissed(LintCase):
    def test_an_unknown_base_fails(self):
        r = self.lint("--changed", "origin/nope")
        self.assertNotEqual(r.returncode, 0, r.text)
        self.assertNotIn("[ OK ]", r.text)

    def test_a_menu_option_without_a_branch_is_found_beside_a_comment(self):
        self.edit(self.MAIN, lambda s: s + 'x() {\n  menu "Bogus" "Back"  # don\'t\n  case "$CHOICE" in\n    Back) return 0 ;;\n  esac\n}\n')
        r = self.lint()
        self.assertEqual(r.returncode, 1, r.text)
        self.assertIn("'Bogus'", r.text)

    def test_a_growing_list_without_letters_is_a_problem(self):
        for above, menu, bad in (("", '"${o[@]}"', True), ("", '"Add" "--|Apps" "${o[@]}"', False), ("  # Fixed options\n", '"${o[@]}"', False)):
            with self.subTest(above + menu):
                old = (self.repo / self.MAIN).read_text()
                self.edit(self.MAIN, lambda s: s + f'x() {{\n{above}  menu {menu} "Back"\n  case "$CHOICE" in\n    Add) : ;;\n    Back) return 0 ;;\n'
                                                   '    *) : ;;\n  esac\n}\n')
                self.assertEqual("a list that grows" in self.lint().text, bad)
                self.write(f"repo/{self.MAIN}", old)

    def test_a_main_menu_that_needs_letters_is_a_problem(self):
        names = [f"Row{i}" for i in range(1, 11)]
        for n, bad in ((9, False), (10, True)):
            with self.subTest(n):
                self.edit(self.MAIN, lambda s: s + f'x{n}() {{\n  # Main menu\n  menu {" ".join(chr(34) + o + chr(34) for o in names[:n])}\n'
                                                   f'  case "$CHOICE" in {"|".join(names[:n])}) : ;;\n  esac\n}}\n')
                self.assertEqual("main menu of 10 options" in self.lint().text, bad)

    def test_a_menu_line_the_check_cannot_read_is_a_problem(self):
        # one line of a string over several lines: bash accepts it, the check cannot split it
        self.edit(self.PART, lambda s: s + 'x() {\n  menu "One" "Back" "\n"\n  case "$CHOICE" in *) : ;; esac\n}\n')
        r = self.lint("--fix")
        self.assertEqual(r.returncode, 1, r.text)
        self.assertIn("menu check stopped", r.text)

    def test_a_readme_check_that_crashes_is_a_problem(self):
        (self.repo / "README.md").write_bytes(b"## Usage\n\n\xff\xfe\n")
        r = self.lint()
        self.assertEqual(r.returncode, 1, r.text)
        self.assertIn("readme check stopped", r.text)

    def test_a_readme_problem_is_counted(self):
        self.write("repo/docs/setup-webmin.md", README.replace("## Usage", "## Use"))
        r = self.lint()
        self.assertEqual(r.returncode, 1, r.text)
        self.assertNotIn("stopped", r.text)

    def test_a_lost_marker_is_reported_and_nothing_is_cut(self):
        for marker in ("# <<< menu\n", "# >>> menu\n"):
            with self.subTest(marker):
                self.git("checkout", "-q", "--", ".")
                self.assertTrue(self.edit(self.MAIN, lambda s: s.replace(marker, "")))
                before = len((self.repo / self.MAIN).read_text())
                r = self.lint("--fix")
                self.assertEqual(r.returncode, 1, r.text)
                self.assertIn("setup-webmin.sh: menu", r.text)
                self.assertLess(abs(len((self.repo / self.MAIN).read_text()) - before), 5)   # only the version

    def test_an_edit_inside_a_block_is_put_back(self):
        # the block still matches sync-codes.sh, so the script ends the same as on main
        self.edit(self.MAIN, lambda s: s.replace('ok()   { printf', 'ok()   { echo hacked; printf'))
        r = self.lint("--fix")
        self.assertEqual(r.returncode, 0, r.text)
        self.assertEqual(self.git("status", "--porcelain"), "", r.text)


if __name__ == "__main__":
    unittest.main()
