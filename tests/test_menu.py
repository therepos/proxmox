#!/usr/bin/env python3
# Purpose: Tests of the menu block with real key presses, through a pseudo-terminal
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_menu.py
# =============================================================================

import fcntl
import os
import pty
import re
import select
import signal
import struct
import subprocess
import tempfile
import termios
import time
import unittest
from pathlib import Path

from harness import Script

SCRIPT = Script("apps/setup-webmin.sh")
BLOCKS = "\n".join(SCRIPT.block(b) for b in ("admonition", "menu", "question"))
UP, DOWN, RIGHT, LEFT = "\033[A", "\033[B", "\033[C", "\033[D"
SUP, SDOWN = "\033[1;2A", "\033[1;2B"
ENTER, ESC, SPACE = "\r", "\033", " "
WAIT = 20      # seconds before a test gives up; a normal answer takes a few milliseconds
_SEQ = re.compile(r"\033\[([?\d;]*)([A-Za-z])")


class Terminal:
    """Runs bash code on its own terminal, keeps the screen as text and answers cursor questions like a real one."""

    def __init__(self, code, env=None, rows=40, drain=False, cols=100):
        self.dir = tempfile.TemporaryDirectory()
        self.log = Path(self.dir.name, "log")
        self.log.touch()
        script = Path(self.dir.name, "script.sh")
        # each pick is logged as "<option> <how>"; drain=True keeps the 0.3 s in which the menu drops a stray Enter
        code = code if drain else "sleep() { command sleep 0.02; }\n" + code
        script.write_text(f"set -euo pipefail\n{BLOCKS}\nLOG='{self.log}'\n"
                          'pick() { printf "%s %s\\n" "$CHOICE" "$_MENU_VIA" >>"$LOG"; }\n' + code + "\n")
        self.fd, child = pty.openpty()
        fcntl.ioctl(child, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
        self.proc = subprocess.Popen(
            ["bash", str(script)], stdin=child, stdout=child, stderr=child, cwd=self.dir.name, start_new_session=True,
            preexec_fn=lambda: fcntl.ioctl(0, termios.TIOCSCTTY, 0),
            env={"PATH": "/usr/bin:/bin", "HOME": self.dir.name, "TERM": "xterm", "LANG": "C.UTF-8", **(env or {})})
        os.close(child)
        self.lines, self.row, self.col, self.rest, self.cols = [""], 0, 0, "", cols
        self.white, self.marks, self.fresh = False, set(), False

    def close(self):
        if self.proc.poll() is None:
            os.killpg(self.proc.pid, signal.SIGKILL)
        self.proc.wait()
        os.close(self.fd)
        self.dir.cleanup()

    def _put(self, text):
        for ch in text:
            if ch == "\n":
                self.row += 1
            elif ch == "\r":
                self.col = 0
            elif ch >= " ":
                if self.col >= self.cols:           # a full line goes on in the next one
                    self.row, self.col = self.row + 1, 0
                    self.lines += [""] * (self.row + 1 - len(self.lines))
                line = self.lines[self.row].ljust(self.col)
                self.lines[self.row] = line[:self.col] + ch + line[self.col + 1:]
                if self.col == 0:
                    self.marks.discard(self.row)
                if self.white:
                    self.marks.add(self.row)
                self.col += 1
            while self.row >= len(self.lines):
                self.lines.append("")

    def _draw(self, data):
        data = self.rest + data
        cut = data.rfind("\033")
        self.rest = ""
        if cut >= 0 and not _SEQ.match(data, cut):
            data, self.rest = data[:cut], data[cut:]
        at = 0
        for m in _SEQ.finditer(data):
            self._put(data[at:m.start()])
            at = m.end()
            arg, end = m.groups()
            if end == "m":
                self.white = arg == "30;107"          # the key block of a highlighted row
            elif end == "H":
                self.row = self.col = 0
            elif end == "J":
                self.lines = [*self.lines[:self.row], self.lines[self.row][:self.col]]
                self.marks = {r for r in self.marks if r < self.row or (r == self.row and self.col)}
            elif end == "A":
                self.row = max(0, self.row - int(arg or 1))
            elif end == "B":
                self.row += int(arg or 1)
                self.lines += [""] * (self.row + 1 - len(self.lines))
            elif end == "C":
                self.col = min(self.col, self.cols - 1) + int(arg or 1)
            elif end == "K":
                self.col = min(self.col, self.cols - 1)     # right of a full line it clears that line's last letter
                self.lines[self.row] = "" if arg == "2" else self.lines[self.row][:self.col]
            elif end == "n":
                os.write(self.fd, f"\033[{self.row + 1};{self.col + 1}R".encode())
        self._put(data[at:])

    def read(self, wait):
        """Draws what comes within wait seconds; False when nothing did."""
        if not select.select([self.fd], [], [], wait)[0]:
            return False
        try:
            data = os.read(self.fd, 65536)
        except OSError:      # the script ended
            return False
        self._draw(data.decode("utf-8", "replace"))
        self.fresh = self.fresh or bool(data)
        return bool(data)

    @property
    def screen(self):
        return "\n".join(line.rstrip() for line in self.lines)

    @property
    def picks(self):
        return self.log.read_text().splitlines()

    def until(self, done, what):
        end = time.monotonic() + WAIT
        while not done():
            if time.monotonic() > end or (not self.read(0.05) and self.proc.poll() is not None and not done()):
                raise AssertionError(f"no {what} (exit {self.proc.poll()}), screen:\n{self.screen}")
        return self

    def ready(self, text="Choose "):
        """Waits until the last keys changed the screen and its prompt is complete, so the next key goes to that menu."""
        self.until(lambda: self.fresh and text in self.screen and re.search(r"Choose .*: *$", self.screen.rstrip("\n"))
                   and not self.read(0.03), f"menu with {text!r}")
        return self

    def press(self, *keys):
        """Keys go one at a time to a menu that is showing."""
        self.fresh = False
        for k in keys:
            os.write(self.fd, k.encode())
        return self

    def picked(self, *want):
        self.until(lambda: len(self.picks) >= len(want), f"pick {len(want)}")
        if self.picks != list(want):
            raise AssertionError(f"picked {self.picks}, not {list(want)}; screen:\n{self.screen}")
        return self

    def exit(self):
        self.until(lambda: not self.read(0.02) and self.proc.poll() is not None, "exit")
        return self.proc.returncode

    def highlighted(self):
        """Highlighted rows, without their key and with single spaces."""
        return [" ".join(self.lines[r].split()[1:]) for r in sorted(self.marks)]


class MenuCase(unittest.TestCase):
    def term(self, code, **kw):
        t = Terminal(code, **kw)
        self.addCleanup(t.close)
        return t

    def loop(self, options, before="", after="menu_back", **kw):
        """A main menu that shows again after each pick."""
        return self.term(f'while true; do\nbanner "App"\n{before}\n# Main menu\nmenu {options}\npick\n{after}\ndone', **kw)


class Keys(MenuCase):
    def test_number_and_letter_keys(self):
        names = [f"Row{i}" for i in range(1, 13)]
        t = self.loop(" ".join(names), before="MENU_QUICK=1")
        for key, name in (("1", "Row1"), ("9", "Row9"), ("a", "Row10"), ("C", "Row12")):
            t.ready("1   Row1").press(key)
            t.until(lambda: t.picks[-1:] == [f"{name} key"], name)
        self.assertIn("Choose 0-9, a-c", t.ready().screen)

    def test_a_key_that_comes_as_the_wait_times_out_counts(self):
        # read then returns its timeout code with the key in the variable
        late = '''read() { if [[ "$3" == 0.2 && ! -e late ]]; then : >late; printf -v _k 2; return 142; fi
          builtin read "$@"; }'''
        self.term(f'{late}\nbanner "App"\n# Main menu\nmenu One Two\npick').picked("Two key")

    def test_a_terminal_that_goes_away_ends_the_menu(self):
        # nothing is read then, so the key before it must not count again (and again)
        gone = '''read() { [[ ! -e gone ]] || return 1; builtin read "$@" || return; : >gone; }'''
        t = self.term(f'{gone}\nbanner "App"\n# Main menu\nmenu One Two\npick').ready().press("x")
        self.assertEqual((t.exit(), t.picks), (0, []))

    def test_ctrl_c_in_a_script_with_a_log_still_cleans_up(self):
        part = f"set -euo pipefail\n{BLOCKS}\nbanner Part; menu One Back"
        for code in ('banner App; menu One', 'banner App; menu One; info result; menu_pause', 'question v "Name: "',
                     'banner App; menu One; rc=0; MENU_FROM="App > One" bash -c "$PART" || rc=$?; menu_sub "$rc" || true'):
            with self.subTest(code):
                t = self.term('log_to "$PWD/run.log"; trap \'echo CLEAN >>"$LOG"; echo bye\' EXIT\n' + code, env={"PART": part})
                t.until(lambda: "One" in t.screen or "Name:" in t.screen, "the screen")
                if "menu One;" in code:
                    t.ready("One").press("1").ready("Choose 0 [Esc]" if "pause" in code else "Part")
                time.sleep(0.2)
                os.write(t.fd, b"\x03")
                self.assertIn(t.exit(), (130, -2))
                self.assertEqual(t.picks, ["CLEAN"])

    def test_a_read_that_fails_is_tried_again(self):
        lost = '''n=0; read() { if [[ "$*" == *-rsn1* ]] && (( n < 5 )); then n=$((n + 1)); return 1; fi; builtin read "$@"; }'''
        self.term(f'{lost}\nbanner "App"\n# Main menu\nmenu One Two\npick').ready().press("2").picked("Two key")

    def test_a_key_without_an_option_does_nothing(self):
        t = self.loop("One Two").ready().press("3", "x", "?", LEFT, RIGHT, "\033[H", ESC)
        time.sleep(0.25)
        t.press("2").picked("Two key")

    def test_enter_does_nothing_at_first_and_then_repeats_the_last_choice(self):
        t = self.loop("One Two").ready().press(ENTER)
        time.sleep(0.25)
        self.assertEqual(t.picks, [])
        self.assertNotIn("0-2 [", t.screen)
        t.press("2").picked("Two key").ready("0-2 [2]")
        t.press(ENTER).picked("Two key", "Two enter")

    def test_arrows_move_and_space_or_enter_picks(self):
        t = self.loop("One Two Three").ready().press(DOWN).ready("0-3 [1]")
        self.assertEqual(t.highlighted(), ["One"])
        t.press(DOWN, DOWN, DOWN).ready("0-3 [3]")          # stops at the last row
        t.press(UP).ready("0-3 [2]")
        self.assertEqual(t.highlighted(), ["Two"])
        self.assertEqual(t.screen.count("Two"), 1)          # redrawn in place
        t.press(SPACE).picked("Two space").ready("0-3 [2]").press(UP).ready("0-3 [1]")
        time.sleep(0.4)                                     # an Enter right after Space is dropped on purpose
        t.press(ENTER)
        t.until(lambda: t.picks[-1] == "One enter", "Enter")

    def test_up_first_starts_at_the_last_row(self):
        t = self.loop("One Two Three").ready().press(UP).ready("0-3 [3]")
        self.assertEqual(t.highlighted(), ["Three"])

    def test_application_mode_arrows(self):
        self.loop("One Two").ready().press("\033OB").ready("0-2 [1]").press("\033OB").ready("0-2 [2]")

    def test_zero_exits(self):
        t = self.loop("One").ready().press("0")
        self.assertEqual((t.exit(), t.picks), (0, []))

    def test_ctrl_c_exits_and_puts_echo_back(self):
        t = self.loop("One").ready()
        self.assertFalse(termios.tcgetattr(t.fd)[3] & termios.ECHO)
        t.press("\x03")
        self.assertEqual(t.exit(), 130)

    def test_an_enter_typed_right_after_a_choice_answers_nothing(self):
        t = self.term('banner "App"\n# Main menu\nmenu One Two\npick\nread -rp "Sure? " a </dev/tty; echo "answer=$a." >>"$LOG"', drain=True)
        t.ready().press("1", ENTER)
        t.until(lambda: "Sure?" in t.screen, "question")
        t.press("n\n").picked("One key", "answer=n.")

    def test_no_terminal_ends_quietly(self):
        r = subprocess.run(["bash", "-c", f'set -euo pipefail\n{BLOCKS}\nbanner A\nmenu One Back\necho reached'], text=True,
                           capture_output=True, stdin=subprocess.DEVNULL, start_new_session=True, timeout=WAIT)
        self.assertEqual(r.returncode, 0, r)
        self.assertNotIn("reached", r.stdout)


SUBMENU = '''
sub() { while true; do banner "App > Sub"; menu More One Back Two; pick
  case "$CHOICE" in Two) deep ;; Back) return 0 ;; *) menu_back ;; esac; done; }
deep() { while true; do banner "App > Sub > Two"; menu Deepest Back; pick; [[ "$CHOICE" != Back ]] || return 0; done; }
while true; do banner "App"; # Main menu
  menu Sub Other; pick; case "$CHOICE" in Sub) sub ;; *) info "a result"; echo; echo; echo ;; esac; done
'''


class BackMoreEsc(MenuCase):
    def test_back_and_more_are_last_and_have_their_own_keys(self):
        t = self.term(SUBMENU).ready().press("1").ready("Choose 0-2")
        rows = re.findall(r"(?m)^ +([^ C]|Esc) +(\w+)$", t.screen)
        self.assertEqual(rows, [("1", "One"), ("2", "Two"), (">", "More"), ("Esc", "Back"), ("0", "Exit")])
        t.press(RIGHT).picked("Sub key", "More key")
        t.ready(">   More").press(">").picked("Sub key", "More key", "More key")
        t.ready(">   More").press("<")
        t.until(lambda: t.picks[-1] == "Back key", "Back")
        t.ready("Other")

    def test_esc_left_and_less_than_go_back_one_screen(self):
        for key in (ESC, LEFT, "<"):
            with self.subTest(repr(key)):
                t = self.term(SUBMENU).ready().press("1").ready(">   More").press("2").ready("Deepest").press(key)
                t.ready(">   More")
                self.assertEqual(t.picks, ["Sub key", "Two key", "Back key"])
                t.press(key).ready("Other")
                self.assertEqual(t.picks[3:], ["Back key"])
                t.press(key)                                 # nothing on the main menu, which takes keys as before
                time.sleep(0.2)
                t.press("2")
                t.until(lambda: t.picks[4:] == ["Other key"], "main menu key")

    def test_a_result_stays_until_a_key(self):
        for key in (ENTER, LEFT, "<", "1", ESC):
            with self.subTest(repr(key)):
                t = self.term(SUBMENU).ready().press("2").ready("Choose 0 [Esc]")
                self.assertIn("a result\n\n\n\n" + "-" * 79 + "\n Esc  Back\n  0   Exit\n", re.sub(r"\^\[\[\d+;1R", "", t.screen))
                t.press(key).ready("Other")
                self.assertNotIn("a result", t.screen)
                self.assertEqual(t.picks, ["Other key"])

    def test_zero_after_a_result_exits(self):
        self.assertEqual(self.term(SUBMENU).ready().press("2").ready("Choose 0 [Esc]").press("0").exit(), 0)


class Heading(MenuCase):
    """"--|Title" among the options: numbers before it, letters after it."""
    OPTIONS = '"Add" "Load|[off]  always" "--|Models" "Qwen|[on]   22 GB" "Gemma|[off]  5 GB" "More" "Back"'

    def test_screen_and_keys(self):
        t = self.loop(self.OPTIONS).ready()
        shown = [line.rstrip() for line in t.screen.split("\n")]
        at = shown.index("  Models")
        self.assertEqual(shown[at - 1], "")
        self.assertEqual(shown[at + 1], "-" * 79)
        self.assertEqual([s.split()[0] for s in shown[at + 2:at + 4]], ["a", "b"])
        self.assertEqual(shown[at + 4], "-" * 79)          # a line, so More and Back are not part of the list
        self.assertIn("More", shown[at + 5])
        self.assertIn("Choose 0-2 or a-b:", t.screen)
        self.assertEqual(shown[at - 2].index("always"), shown[at + 2].index("22 GB"))
        t.press("1").picked("Add key").ready().press("a").picked("Add key", "Qwen key")
        t.ready().press("B").picked("Add key", "Qwen key", "Gemma key")
        t.ready().press("3", "c", ENTER).picked("Add key", "Qwen key", "Gemma key", "Gemma enter")

    def test_arrows_pass_the_heading_and_redraw_in_place(self):
        t = self.loop(self.OPTIONS, env={"FORCE_COLOR": "1"}).ready()
        before = t.screen
        t.press(DOWN, DOWN, DOWN).until(lambda: t.highlighted() == ["Qwen [on] 22 GB"], "Qwen highlighted")
        t.ready()
        self.assertEqual(t.screen.replace(" [a]:", ":"), before)
        t.press(SPACE).picked("Qwen space")

    def test_one_or_no_row_under_it(self):
        self.loop('"Add" "--|Models" "Qwen" "Back"').ready("Choose 0-1 or a:")
        t = self.loop('"Add" "--|Models" "Back"').ready("Choose 0-1:")
        self.assertNotIn("Models", t.screen)

    def test_a_list_alone_has_letters_and_no_heading(self):
        t = self.loop('"--|Models" "Qwen" "Gemma" "Back"').ready("Choose 0 or a-b:")
        self.assertIn("  b   Gemma\n" + "-" * 79 + "\n Esc  Back\n  0   Exit\n", t.screen)
        self.assertNotIn("Models", t.screen)
        t.press("1", "b").picked("Gemma key")

    def test_a_checklist_starts_on_its_first_item(self):
        t = self.loop('"All" "None" "Done" "--|Apps" "Qwen|[on]" "Gemma|[off]" "Back"', before="MENU_DEFAULT=Done; MENU_MULTI=1")
        t.ready("Choose 0-3 or a-b [3]:").press(SPACE).picked("Qwen space").ready()
        time.sleep(0.4)
        t.press(ENTER).picked("Qwen space", "Done enter")
        t.ready().press("2").picked("Qwen space", "Done enter", "None key")

    def test_numbers_alone_have_no_line_or_gap(self):
        self.assertIn("  2   Two\n Esc  Back\n  0   Exit\n", self.loop('"One" "Two" "Back"').ready().screen)

    def test_the_next_menu_has_no_heading(self):
        t = self.term(f'menu {self.OPTIONS}\npick\nbanner "Next"\nmenu "One" "Two" "Back"\npick').ready()
        t.press("b").picked("Gemma key").ready("Choose 0-2:").press("2").picked("Gemma key", "Two key")


class Checklist(MenuCase):
    OPTIONS = '"One|[on]" "Two|[off]" "Three|[off]" "All" "Done"'

    def test_space_picks_the_row_and_enter_the_default(self):
        t = self.loop(self.OPTIONS, "MENU_DEFAULT=Done").ready("0-5 [5]")
        self.assertEqual(t.highlighted(), ["One [on]"])       # row 1, so Space works at once
        t.press(DOWN).ready("0-5 [5]").press(SPACE).picked("Two space").ready("0-5 [5]")
        self.assertEqual(t.highlighted(), ["Two [off]"])
        time.sleep(0.4)
        t.press(ENTER).picked("Two space", "Done enter")

    def test_enter_on_a_row_that_is_no_switch_picks_that_row(self):
        t = self.loop(self.OPTIONS, "MENU_DEFAULT=Done").ready().press(DOWN, DOWN, DOWN).ready("0-5 [4]")
        t.press(ENTER).picked("All enter")

    def test_the_default_lasts_one_menu(self):
        t = self.loop(self.OPTIONS, '[[ -s "$LOG" ]] || MENU_DEFAULT=Done').ready("0-5 [5]").press(SPACE).picked("One space")
        t.ready("0-5 [1]")

    def range_menu(self, multi="MENU_MULTI=1"):
        return self.loop(self.OPTIONS, f"MENU_DEFAULT=Done; {multi}",
                         'if [[ "$CHOICE" == __RANGE__ ]]; then printf "%s\\n" "${MENU_RANGE[@]}" >>"$LOG"; fi; menu_back')

    def test_shift_arrows_mark_a_range(self):
        t = self.range_menu().ready().press(SDOWN, SDOWN).ready()
        t.until(lambda: len(t.highlighted()) == 3, "three rows")
        t.press(SPACE).picked("__RANGE__ space", "One", "Two", "Three").ready("4   All")
        self.assertEqual(len(t.highlighted()), 3)              # stays marked
        t.press(SUP).until(lambda: len(t.highlighted()) == 2, "two rows")
        t.press(UP).until(lambda: t.highlighted() == ["One [on]"], "one row")
        t.press(SPACE).until(lambda: t.picks[-1] == "One space", "single pick")

    def test_without_multi_shift_arrows_only_move(self):
        t = self.range_menu("").ready().press(SDOWN).ready()
        t.until(lambda: t.highlighted() == ["Two [off]"], "row 2")
        t.press(SPACE).picked("Two space")


class ExitCodes(MenuCase):
    """A supporting script hands the key back as its exit code; menu_sub acts on it in the caller."""

    PART = 'banner "App > Part"; menu One Back; pick; [[ "$CHOICE" != Back ]] || menu_leave; exit 5'
    CALLED = {"MENU_ROW": "4", "MENU_FROM": "App > Part"}

    def test_codes_of_a_supporting_script(self):
        for key, code in ((LEFT, 20), (ESC, 20), ("0", 22), ("1", 5)):
            with self.subTest(code=code):
                self.assertEqual(self.term(self.PART, env=self.CALLED).ready("One").press(key).exit(), code)

    def test_started_by_hand_zero_is_a_normal_exit(self):
        self.assertEqual(self.term(self.PART).ready("One").press("0").exit(), 0)

    def test_the_caller_acts_on_them(self):
        code = '''
        sub() { while true; do banner "App > Sub"; menu Part Back; pick; [[ "$CHOICE" != Back ]] || return 0
          menu_sub %d || { echo "code $?" >>"$LOG"; info done; echo; echo; }; done; }
        while true; do banner "App"; # Main menu
          menu Sub Other; pick; [[ "$CHOICE" != Sub ]] || sub; done'''
        for rc, shows in ((20, "Part"), (22, 0), (130, 130), (5, "Choose 0 [Esc]")):
            with self.subTest(rc):
                t = self.term(code % rc).ready("Other").press("1").ready("Part").press("1")
                if isinstance(shows, int):
                    self.assertEqual(t.exit(), shows)
                    continue
                t.until(lambda: "Part key" in t.picks, "Part")
                t.ready(shows)
                self.assertEqual("code 1" in t.picks, rc == 5)


class Titles(MenuCase):
    """Every title is the whole path from the main menu, whose own name is $_TOP."""

    def title(self, t):
        return (t.screen.split("\n") + [""] * 3)[2].strip()

    def test_the_main_menu_shows_the_version_and_a_choice_adds_its_name(self):
        t = self.term('''SCRIPT_VERSION=2027.1.2; _TOP=App
        while true; do banner "$_TOP"; # Main menu
          menu Settings; banner "$_TOP > Settings"; menu Port Back; menu_back; done''').ready("Settings")
        self.assertEqual(self.title(t), "App  v2027.1.2")
        t.press("1").ready("Port")
        self.assertEqual(self.title(t), "App > Settings")
        t.press("1").ready("Settings")
        self.assertEqual(self.title(t), "App  v2027.1.2")

    def test_a_script_started_from_a_menu_goes_on_from_there(self):
        part = f'''set -euo pipefail
{BLOCKS}
SCRIPT_VERSION=2027.1.2
: "${{_TOP:=Part alone}}"
banner "$_TOP"; menu One Back'''
        t = self.term('_TOP=App; banner "App > Models"; menu Local Back; MENU_ROW="$_MENU_ROW" MENU_FROM="$_MENU_TITLE" bash -c "$PART"', env={"PART": part})
        t.ready("Local").press("1").ready("One")
        self.assertEqual(self.title(t), "App > Models > Local")
        self.assertEqual(t.screen.count("===\n"), 2)                  # one title on the screen
        t.press("1")
        t.until(lambda: self.title(t) == "App > Models > Local > One", "the choice")
        t = self.term(part).ready("One")
        self.assertEqual(self.title(t), "Part alone  v2027.1.2")

    def test_a_title_that_is_on_the_screen_is_not_drawn_again(self):
        """A supporting script that says something before its first title, with and without the menu block."""
        for name, blocks in (("menu", BLOCKS), ("none", SCRIPT.block("admonition"))):
            with self.subTest(name):
                part = f'set -euo pipefail\n{blocks}\n: "${{_TOP:=Part}}"\ninfo a; info b; info c; banner "$_TOP"; info d; banner "$_TOP > Review"; info e'
                t = self.term('_TOP=App; banner App; menu Part; MENU_ROW="$_MENU_ROW" MENU_FROM="$_MENU_TITLE" bash -c "$PART"', env={"PART": part})
                t.ready("Part").press("1")
                t.exit()
                self.assertEqual(t.screen.count("  App > Part\n"), 1)
                self.assertRegex(t.screen, r"(?s)App > Part\n=+\n\[INFO\] a\n.*\[INFO\] d\n.*  App > Part > Review\n=+\n\[INFO\] e")
                t = self.term(part)
                t.exit()
                self.assertEqual(t.screen.count("  Part\n"), 1)

    def test_a_menu_before_any_title_of_the_script_has_the_path_too(self):
        t = self.term("menu One Back", env={"MENU_ROW": "4", "MENU_FROM": "App > Part"}).ready("One").press("1")
        t.until(lambda: "  App > Part > One\n" in t.screen, "title")

    def test_a_title_fits_the_screen(self):
        for cols, title, want in (
                (100, "App > " + "x" * 71, "App > " + "x" * 71),
                (100, "App > Backup > USB > Browse > /mnt/sec/apps > immich > library > a folder with a long name",
                 "App > ... > /mnt/sec/apps > immich > library > a folder with a long name"),
                (100, "App > " + "y" * 90, "App > " + "y" * 68 + "..."),
                (50, "App > Models > Local > Download a model > Other model", "App > ... > Download a model > Other model")):
            with self.subTest(title=title, cols=cols):
                t = self.term(f'banner "{title}"; echo "$_MENU_TITLE" >>"$LOG"', cols=cols)
                t.exit()
                self.assertEqual(self.title(t), want)
                self.assertEqual(t.picks, [title])                     # the code goes on with the whole one
                self.assertLessEqual(max(map(len, t.screen.split("\n"))), 79)


class Lists(MenuCase):
    """A status line whose result is a list."""

    def test_the_first_item_stands_beside_its_heading_and_the_rest_under_it(self):
        t = self.term('''listed ok "Commands:" 9 /gc /gcal
        listed fail "Skills:" 9 "google-calendar  missing"
        listed warn "Accounts:" 9 "owner      a@example.com" "secondary  b@example.com"
        listed info "None:" 9; echo "$_WARNED" >>"$LOG"''')
        t.exit()
        self.assertEqual(t.screen, """[ OK ] Commands: /gc
                 /gcal
[FAIL] Skills:   google-calendar  missing
[WARN] Accounts: owner      a@example.com
                 secondary  b@example.com
[INFO] None:     none
""")
        self.assertEqual(t.picks, ["1"])

    def test_a_long_item_goes_on_in_its_own_column(self):
        t = self.term('listed ok "Folders:" 8 "/mnt/a and then $(printf "word %.0s" {1..14})" /mnt/b', cols=70)
        t.exit()
        lines = t.screen.rstrip("\n").split("\n")
        self.assertEqual([line[:17] for line in lines], ["[ OK ] Folders: /", " " * 16 + "w", " " * 16 + "/"])
        self.assertLessEqual(max(map(len, lines)), 69)


class LongLists(MenuCase):
    def test_pages(self):
        code = '''opts=(); for i in $(seq 1 12); do opts+=("Item$i"); done
        banner "Pick"; choose_long "12 items" "${opts[@]}"; pick'''
        t = self.term(code, rows=17).ready("Page 1 of 3")          # 17 lines leave room for 5 rows
        self.assertEqual(re.findall(r"Item\d+", t.screen), [f"Item{i}" for i in range(1, 6)])
        t.press(RIGHT).ready("Page 2 of 3").press(RIGHT).ready("Page 3 of 3")
        self.assertNotIn("More", t.screen)
        t.press(LEFT).ready("Page 2 of 3").press("2", "b").picked("Item7 key")

    def test_fixed_options_stay_numbered_on_every_page(self):
        code = '''opts=(); for i in $(seq 1 12); do opts+=("Item$i"); done
        banner "Pick"; choose_long "12 items" "New" "--|Items" "${opts[@]}"; pick'''
        t = self.term(code, rows=17).ready("Page 1 of 3")
        self.assertIn("  Items\n" + "-" * 79, t.screen)
        t.press(RIGHT).ready("Page 2 of 3").ready("Choose 0-1 or a-e")
        t.press("b").picked("Item7 key")
        t = self.term(code, rows=17).ready("Page 1 of 3").press(RIGHT).ready("Page 2 of 3").press("1").picked("New key")

    def test_only_fixed_options(self):
        self.term('banner "Pick"; choose_long "None yet" "New" "--|Items"; pick').ready("Choose 0-1:").press("1").picked("New key")

    def test_page_size(self):
        r = subprocess.run(["bash", "-c", f"{BLOCKS}\nmenu_per"], text=True, capture_output=True, start_new_session=True)
        self.assertEqual(r.stdout, "26\n")                         # no terminal
        for rows, size in ((10, "5"), (30, "18"), (100, "26")):
            t = self.term('menu_per 2 >>"$LOG"', rows=rows)
            t.exit()
            self.assertEqual(t.picks, [size])


class Edit(MenuCase):
    """MENU_EDIT: a row's value changed where it stands."""
    CHECK = ('check() { [[ "$1" != Port || "$2" =~ ^[0-9]+$ ]] || { warn "The port is a number."; return 1; }; }\n'
             'PORT=8080; DIR=/srv/app\n')

    def form(self, **kw):
        return self.term(self.CHECK + 'while true; do\nbanner "Install App"\ninfo "Enter installs"\nMENU_EDIT=check\n'
                         'menu "Install" "Folder|$DIR" "Port|$PORT" "Back"\n'
                         'printf "%s %s %s\\n" "$CHOICE" "$MENU_EDITED" "$MENU_VALUE" >>"$LOG"\n'
                         'case "$CHOICE" in Port) PORT="$MENU_VALUE" ;; Folder) DIR="$MENU_VALUE" ;; *) break ;; esac\n'
                         'done', **kw)

    def row(self, t, name):
        return next(line for line in t.screen.split("\n") if line.split()[1:2] == [name])

    def test_a_value_is_edited_on_its_own_row(self):
        t = self.form().ready()
        before = t.screen.split("\n")
        t.press("3").until(lambda: "Enter saves, Esc cancels" in t.screen, "edit line")
        now = t.screen.split("\n")
        self.assertEqual(now.index(self.row(t, "Port")), before.index(self.row(t, "Port")))   # nothing moved
        self.assertEqual(now[:now.index(self.row(t, "Port"))], before[:before.index(self.row(t, "Port"))])
        t.press("\177" * 4, "3600", ENTER).picked("Port 1 3600")
        t.ready()
        self.assertIn("3600", self.row(t, "Port"))
        self.assertEqual(t.screen.count("Install App"), 1)                 # the same screen, drawn again

    def test_a_wrong_value_warns_under_the_menu_and_the_row_stays_open(self):
        t = self.form().ready()
        t.press("3").until(lambda: "Enter saves" in t.screen, "edit line").press("x", ENTER).until(lambda: "The port is a number." in t.screen, "warning")
        self.assertIn("8080x", self.row(t, "Port"))
        self.assertEqual(t.picks, [])
        t.press("\177", ENTER).picked("Port 1 8080")

    def test_esc_keeps_the_value_and_the_menu_waits_again(self):
        t = self.form().ready()
        t.press("3").until(lambda: "Enter saves" in t.screen, "edit line").press("99").until(lambda: "808099" in t.screen, "typing")
        t.press(ESC).ready()
        self.assertIn("8080", self.row(t, "Port"))
        self.assertNotIn("808099", t.screen)
        self.assertNotIn("Enter saves", t.screen)
        t.press("1").picked("Install 0 ")

    def test_pasted_text_and_a_less_than_sign_go_in_as_they_are(self):
        t = self.form().ready()
        t.press("2", "\025").press("/data/<new>", ENTER).picked("Folder 1 /data/<new>")

    def test_a_long_value_stays_on_one_line_while_edited(self):
        t = self.form(cols=40).ready()
        t.press("2").until(lambda: "Enter saves" in t.screen, "edit line").press("/" + "x" * 60).until(lambda: "x" * 20 in t.screen, "typing")
        rows = [line for line in t.screen.split("\n") if "x" * 10 in line]
        self.assertEqual(len(rows), 1, t.screen)
        self.assertLessEqual(len(rows[0]), 40)
        t.press(ENTER).picked("Folder 1 /srv/app/" + "x" * 60)

    def test_ctrl_c_ends_the_script_and_puts_echo_back(self):
        t = self.form().ready()
        t.press("3").until(lambda: "Enter saves" in t.screen, "edit line")
        t.press("\003")
        self.assertNotEqual(t.exit(), 0)

    def test_switches_and_rows_without_a_value_are_picked_as_before(self):
        t = self.term('MENU_EDIT=check; menu "Go" "Load|[off]" "Back"; pick; MENU_EDIT=check; menu "Go" "Load|[off]" "Back"; pick').ready()
        t.press("2").picked("Load key").ready().press("1").picked("Load key", "Go key")


if __name__ == "__main__":
    unittest.main()

