#!/usr/bin/env python3
# Purpose: Tests of the question block with real key presses, through a pseudo-terminal
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_question.py
# =============================================================================

import os
import signal
import subprocess
import termios
import time
import unittest

from test_menu import BLOCKS, ENTER, ESC, LEFT, RIGHT, UP, MenuCase

HOME, END, DELETE, BACKSPACE = "\033[H", "\033[F", "\033[3~", "\177"
ROW = "\n\n Esc  Back"
# one line for each answer: what question returned, _BACK and the value between bars
NOTE = 'note() { printf "%s %s |%s|\\n" "$1" "$_BACK" "$2" >>"$LOG"; }\n'


class QuestionCase(MenuCase):
    def ask(self, text="Name: ", opt="", **kw):
        t = self.term(f'{NOTE}\nrc=0; question {opt} v "{text}" || rc=$?\nnote $rc "$v"\n'
                      'echo "after"', **kw)
        return self.asked(t, text.strip())

    def asked(self, t, text):
        t.until(lambda: text in t.screen and not t.read(0.03), f"question {text!r}")
        return t

    def type(self, t, text):
        os.write(t.fd, text.encode())
        return t

    def settle(self, t):
        t.until(lambda: not t.read(0.3), "quiet")
        return t.screen

    def answer(self, t, want):
        t.until(lambda: t.picks, "answer")
        self.assertEqual(t.picks, [want], t.screen)


class Rows(QuestionCase):
    def test_the_question_comes_first_with_the_way_back_under_it(self):
        for text in ("Name: ", "Remove it? [y/N]: ", "Use these? [Y/n]: "):
            with self.subTest(text):
                t = self.ask(text)
                self.assertEqual(t.screen, "[ASK?] " + text.strip() + ROW)
                self.type(t, ESC)
                self.answer(t, "1 1 ||")

    def test_esc_is_back_also_with_something_typed(self):
        t = self.type(self.ask(), "abc")
        self.settle(t)
        self.answer(self.type(t, ESC), "1 1 ||")

    def test_the_row_is_gone_once_it_is_answered(self):
        for keys, want in (("abc" + ENTER, "[ASK?] Name: abc\nafter\n"), (ESC, "[ASK?] Name:\nafter\n")):
            with self.subTest(keys):
                t = self.type(self.ask(), keys)
                t.exit()
                self.assertEqual(t.screen, want)


class Typing(QuestionCase):
    def test_an_answer(self):
        self.answer(self.type(self.ask(), "two words" + ENTER), "0 0 |two words|")

    def test_spaces_around_an_answer_go_unless_kept(self):
        self.answer(self.type(self.ask(), "  a b  " + ENTER), "0 0 |a b|")
        self.answer(self.type(self.ask(opt="-k"), "  a b  " + ENTER), "0 0 |  a b  |")

    def test_keys_that_edit(self):
        for keys, want in (("abd" + LEFT + "c", "abcd"), ("bc" + HOME + "a" + END + "d", "abcd"), ("abx" + BACKSPACE + "c", "abc"),
                           ("xabc" + HOME + DELETE, "abc"), ("abc" + "\x15" + "d", "d"), ("one two\x17three", "one three"),
                           ("ab" + LEFT + LEFT + LEFT + RIGHT + "x", "axb"), ("\x01\x05a", "a"), ("é漢" + LEFT + "x", "éx漢")):
            with self.subTest(keys=keys):
                self.answer(self.type(self.ask(), keys + ENTER), f"0 0 |{want}|")

    def test_arrows_are_not_esc(self):
        t = self.ask()
        for key in (UP, LEFT, RIGHT, "\033OA", "\033[1;5C", "\033[15~", "\033[[A"):
            self.type(t, key)
            self.settle(t)
        self.assertEqual(t.picks, [])
        self.answer(self.type(t, "a" + ENTER), "0 0 |a|")

    def test_what_is_typed_shows_over_the_row(self):
        t = self.type(self.ask(), "abc" + LEFT)
        self.assertEqual(self.settle(t), "[ASK?] Name: abc" + ROW)
        self.assertEqual((t.row, t.col), (0, 15))

    def test_a_hidden_value_never_shows(self):
        t = self.type(self.ask("Password: ", "-s"), "s3cret")
        self.assertEqual(self.settle(t), "[ASK?] Password:" + ROW)
        self.type(t, ENTER).exit()
        self.assertNotIn("s3cret", t.screen)
        self.answer(t, "0 0 |s3cret|")

    def test_backslashes_quotes_and_stars_stay(self):
        value = r"""a\b"c'd*$e`f"""
        self.answer(self.type(self.ask(), value + ENTER), f"0 0 |{value}|")


class Pasting(QuestionCase):
    def test_less_than_is_a_letter_like_any_other(self):
        for keys in ("<", "<tag>", "a<", "<<"):
            with self.subTest(keys):
                t = self.type(self.ask(), keys)
                self.assertEqual(self.settle(t), "[ASK?] Name: " + keys + ROW)
                self.answer(self.type(t, ENTER), f"0 0 |{keys}|")

    def test_a_long_value(self):
        value = "".join(chr(33 + i * 7 % 90) for i in range(3000))
        t = self.ask("Key: ", "-s")
        start = time.monotonic()
        for i in range(0, len(value), 500):
            self.type(t, value[i:i + 500])
            t.read(0.01)
        self.type(t, ENTER)
        self.answer(t, f"0 0 |{value}|")
        self.assertLess(time.monotonic() - start, 15)

    def test_only_the_first_line_of_several(self):
        self.answer(self.type(self.ask(), "one\rtwo\r"), "0 0 |one|")


class Window(QuestionCase):
    def test_a_value_goes_on_under_the_question_in_a_narrow_window(self):
        for cols in (30, 41, 60):
            for n in range(cols - 15, cols - 10):           # around the end of the first line
                with self.subTest(cols=cols, typed=n):
                    t = self.ask(cols=cols)
                    self.type(t, "x" * n)
                    line = "[ASK?] Name: " + "x" * n
                    want = "\n".join(line[i:i + cols] for i in range(0, len(line), cols))
                    if len(line) % cols == 0:
                        want += "\n"                        # the cursor waits on the next line
                    self.assertEqual(self.settle(t), want + ROW)
                    self.assertEqual((t.row, t.col), divmod(len(line), cols))
                    self.type(t, BACKSPACE * n)
                    self.assertEqual(self.settle(t), "[ASK?] Name:" + ROW)
                    self.type(t, ESC)
                    self.answer(t, "1 1 ||")

    def test_a_value_longer_than_the_window_shows_its_end(self):
        t = self.ask(cols=40, rows=12)
        self.type(t, "".join(f"{i:04}" for i in range(200)))
        screen = self.settle(t)
        self.assertLessEqual(len(screen.split("\n")), 12)
        self.assertIn("0199", screen.replace("\n", ""))
        self.type(t, ENTER)
        self.answer(t, "0 0 |" + "".join(f"{i:04}" for i in range(200)) + "|")

    def test_lines_above_the_question_stay(self):
        t = self.term(NOTE + 'echo "above"; rc=0; question v "Name: " || rc=$?; note $rc "$v"', cols=30)
        self.asked(t, "Name:")
        self.type(t, "y" * 70)
        self.assertTrue(self.settle(t).startswith("above\n[ASK?] Name: yyy"), t.screen)
        self.type(t, "\x15")
        self.assertEqual(self.settle(t), "above\n[ASK?] Name:" + ROW)


class Enter(QuestionCase):
    def test_enter_alone_answers_where_the_text_says_what_it_keeps(self):
        for text in ("Port [8080]: ", "Folder (default: /mnt): ", "Layers (a number, Enter keeps it): ", "Tag (Enter leaves it empty): ",
                     "Press Enter once it is saved: ", "Remove it? [y/N]: "):
            with self.subTest(text):
                self.answer(self.type(self.ask(text), ENTER), "0 0 ||")

    def test_enter_alone_goes_back_where_there_is_nothing_to_keep(self):
        t = self.ask()
        self.type(t, ENTER)
        self.answer(t, "1 1 ||")

    def test_an_enter_typed_after_back_picks_nothing_in_the_menu(self):
        t = self.term(f'{NOTE}while true; do\nbanner "App"\n# Main menu\nMENU_DEFAULT=Two menu One Two\npick\n'
                      'if [[ "$CHOICE" == One ]]; then question v "Name: " || { cancelled; continue; }; fi\nmenu_back\ndone')
        t.ready().press("1")
        self.asked(t, "Name:")
        self.type(t, ESC)
        time.sleep(0.15)                            # longer than an escape sequence takes
        self.type(t, ENTER)
        self.settle(t)
        self.assertEqual(t.picks, ["One key"])


class Ends(QuestionCase):
    def test_ctrl_c_ends_the_script_and_puts_the_terminal_back(self):
        t = self.ask("Password: ", "-s")
        before = termios.tcgetattr(t.fd)[3]
        self.assertFalse(before & termios.ECHO)
        self.type(t, "abc\x03")
        t.until(lambda: not t.read(0.02) and t.proc.poll() is not None, "end")
        self.assertEqual(t.proc.returncode, -signal.SIGINT)
        self.assertEqual(t.picks, [])

    def test_the_script_s_own_ctrl_c_handler_runs(self):
        t = self.term('trap "stty -a </dev/tty | grep -c -- \\" -echo \\" >>\\"$LOG\\" || true; exit 9" INT\nquestion v "Name: "')
        self.type(self.asked(t, "Name:"), "\x03")
        self.assertEqual((t.exit(), t.picks), (9, ["0"]))

    def test_the_terminal_is_put_back_after_every_end(self):
        for keys in ("a" + ENTER, ESC, "\x04"):
            with self.subTest(keys):
                t = self.term('a="$(stty -g </dev/tty)"; question v "Name: " || true\n[[ "$(stty -g </dev/tty)" == "$a" ]] && echo same >>"$LOG"')
                self.type(self.asked(t, "Name:"), keys)
                t.exit()
                self.assertEqual(t.picks, ["same"])

    def test_ctrl_d_goes_back_only_with_nothing_typed(self):
        self.answer(self.type(self.ask(), "\x04"), "1 1 ||")
        self.answer(self.type(self.ask(), "a\x04b" + ENTER), "0 0 |ab|")

    def test_without_a_terminal_it_asks_nothing(self):
        r = subprocess.run(["setsid", "-w", "bash", "-c", f'set -euo pipefail\n{BLOCKS}\nrc=0; question v "Name: " || rc=$?; echo "$rc $_BACK [$v]"'],
                           text=True, capture_output=True, stdin=subprocess.DEVNULL, timeout=20)
        self.assertEqual((r.stdout, r.stderr), ("2 0 []\n", ""))


class OneScreenBack(QuestionCase):
    APP = NOTE + '''sub() { while true; do
banner "App > Settings"
menu Port Back
pick
case "$CHOICE" in
  Port) ACTION ;;
  Back) return 0 ;;
esac
done; }
while true; do
banner "App"
# Main menu
menu Settings Other
pick
[[ "$CHOICE" != Settings ]] || sub
menu_back
done'''

    def app(self, action):
        t = self.term(self.APP.replace("ACTION", action))
        t.ready("Settings").press("1").ready("Port").press("1")
        return t

    def test_esc_shows_the_menu_the_question_came_from(self):
        t = self.app('question v "Port: " || { cancelled; continue; }')
        self.type(self.asked(t, "Port:"), ESC)
        t.fresh = False
        t.ready("Port")
        self.assertIn("App > Settings", t.screen)
        self.assertNotIn("Other", t.screen)

    def test_the_next_question_works(self):
        for action in ('question v "Port: " || { cancelled; continue; }', 'v="$(question v "Port: " && echo "$v")" || { cancelled; continue; }'):
            with self.subTest(action):
                t = self.app(action)
                self.type(self.asked(t, "Port"), ESC)
                t.fresh = False
                t.ready("1   Port").press("1")
                self.assertEqual(self.settle(self.asked(t, "Port:")).split("\n")[2], "  App > Settings > Port")

    def test_a_second_question_is_asked_when_the_first_goes_on_without_an_answer(self):
        t = self.app('question v "Port [1]: " || v=""; question w "Other port: " || true; menu_stay')
        self.type(self.asked(t, "Port [1]:"), ESC)
        self.type(self.asked(t, "Other port:"), ESC)
        t.fresh = False
        t.ready("1   Port")

    def test_a_supporting_script_goes_back_one_screen_too(self):
        child = f'''set -euo pipefail
{BLOCKS}
while true; do
banner "$_TOP"
menu Key Back
case "$CHOICE" in Key) question v "Key: " || {{ cancelled; continue; }} ;; Back) menu_leave ;; esac
done'''
        t = self.term(self.APP.replace("ACTION", 'rc=0; MENU_ROW="$_MENU_ROW" MENU_FROM="$_MENU_TITLE" bash -c "$CHILD" || rc=$?; menu_sub "$rc" || true'), env={"CHILD": child})
        t.ready("Settings").press("1").ready("Port").press("1").ready("Key").press("1")
        self.asked(t, "Key:")
        self.assertIn("  App > Settings > Port > Key\n", t.screen)
        for title, row in (("App > Settings > Port", "Key"), ("App > Settings", "Port"), ("App", "Other")):
            os.write(t.fd, ESC.encode())
            t.fresh = False
            t.until(lambda: f"  {title}\n" in t.screen and row in t.screen and "Choose" in t.screen and not t.read(0.05), title)
            self.assertEqual(t.screen.split("\n")[2].strip(), title)


class LostReads(QuestionCase):
    """A read of the terminal that fails is tried again; only one that keeps failing ends the question."""

    def test_one_that_works_again(self):
        t = self.term(NOTE + 'n=0; read() { if [[ "$*" == *-rsn1* ]] && (( n < 5 )); then n=$((n + 1)); return 1; fi; builtin read "$@"; }\n'
                      'rc=0; question v "Name: " || rc=$?; note $rc "$v"')
        self.answer(self.type(self.asked(t, "Name:"), "ab" + ENTER), "0 0 |ab|")

    def test_a_terminal_that_is_gone(self):
        t = self.term(NOTE + 'read() { [[ "$*" != *-rsn1* ]] || return 1; builtin read "$@"; }\nrc=0; question v "Name: " || rc=$?; note $rc "$v"')
        self.answer(t, "2 0 ||")


class Python(QuestionCase):
    """A Python part asks through question_code."""

    ENGINE = (NOTE + 'rc=0; v="$(bash -c "$(question_code)"$\'\\nquestion v "$1" || exit $((10 + $?)); '
              'printf %s "$v"\' bash "Name: ")" || rc=$?\nnote $rc "$v"')

    def test_an_answer_and_esc(self):
        for keys, want in (("a b" + ENTER, "0 0 |a b|"), ("<" + ENTER, "0 0 |<|"), (ESC, "11 0 ||")):
            with self.subTest(keys):
                t = self.asked(self.term(self.ENGINE), "Name:")
                self.assertEqual(t.screen, "[ASK?] Name:" + ROW)
                self.answer(self.type(t, keys), want)


if __name__ == "__main__":
    unittest.main()
