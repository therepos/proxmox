#!/usr/bin/env python3
# Purpose: /gcal and hermes-google calendar: the right day, the right event, and one change per ok
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_hermes_google_calendar.py
# =============================================================================

import asyncio
import contextlib
import datetime
import io
import os
import re
import unittest
from unittest import mock

from harness import TempCase, load_py

NOON = datetime.datetime(2026, 12, 25, 12, tzinfo=datetime.timezone.utc)  # a Friday


class CalendarCase(TempCase):
    """hermes-google with a made-up calendar, on Friday 25 Dec 2026 at noon in London."""

    def setUp(self):
        super().setUp()
        (self.tmp / "google_accounts").mkdir()
        self.write("config.yaml", "timezone: Europe/London\n")
        env = mock.patch.dict(os.environ, HERMES_GOOGLE_DATA=str(self.tmp), HERMES_HOME=str(self.tmp))
        env.start()
        self.addCleanup(env.stop)
        self.m = load_py("apps/hermes-google.py")
        self.m._time()._now = lambda now, z: NOON.astimezone(z)
        self.m._own = lambda: {"scopes": ["https://www.googleapis.com/auth/calendar"]}
        self.m.access_token = lambda name: "t"
        self.m.Calendar.call = self.call
        self.events, self.log, self.boom = {}, [], None

    def call(self, method, path, data=None, q=None):
        if "calendarList" in path:
            return {"items": [{"id": "main", "primary": True, "summary": "Home", "accessRole": "owner"}]}
        if method != "GET":
            self.log.append((method, path.split("/")[-1], data))
        if method == "POST":
            i = data.get("id") or f"ev{len(self.log)}"
            if i in self.events:
                raise self.m.Fail("HTTP 409: The requested identifier already exists.")
            self.events[i] = {**data, "id": i, "updated": "1", "status": "confirmed"}
            if self.boom:
                raise self.boom
            return self.events[i]
        if path.endswith("/events"):
            return {"items": [e for e in self.events.values() if q.get("q", "").lower() in e["summary"].lower()]}
        ev = self.events.get(path.split("/")[-1])
        if not ev:
            raise self.m.Fail("HTTP 404: Not Found")
        if method == "DELETE":
            ev["status"] = "cancelled"  # as Google keeps it
        elif method == "PATCH":
            ev.update(data, updated=ev["updated"] + "+")
        return ev

    def event(self, i, title, start, end):
        key = "dateTime" if "T" in start else "date"
        self.events[i] = {"id": i, "summary": title, "start": {key: start}, "end": {key: end}, "updated": "1"}

    def run_cmd(self, *argv):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.rc = self.m.main(list(argv))
        return out.getvalue()

    def chat(self, text):
        return self.run_cmd("calendar-chat", "--text", text)

    def moved(self, i="a"):
        ev = self.events[i]
        return tuple((ev[k].get("dateTime") or ev[k]["date"])[:16] for k in ("start", "end"))


class Words(CalendarCase):
    def test_the_day_is_never_part_of_the_title(self):
        for words, title, when in (
                ("2 today 5pm", "2", "today 5pm"), ("dentist fri 5pm", "dentist", "fri 5pm"),
                ("dentist sat 26 dec 5pm", "dentist", "sat 26 dec 5pm"), ("dentist sat 26 dec", "dentist", "sat 26 dec"),
                ("dentist tomorrow sat 5pm", "dentist", "tomorrow sat 5pm"),
                ("call Fri, 5pm", "call", "Fri, 5pm"), ("2 25 dec 5pm", "2", "25 dec 5pm"),
                ("lunch with may 1pm", "lunch with may", "1pm"), ("flat 4 fri 3pm", "flat 4", "fri 3pm"),
                ("会议 fri 3pm", "会议", "fri 3pm"), ("review 18/12 report fri 3pm", "review 18/12 report", "fri 3pm")):
            with self.subTest(words):
                got = self.m._cal_split(words.split(), True)
                self.assertEqual((" ".join(got[0]), got[1]), (title, when))

    def test_lengths_and_ends(self):
        split = lambda s: self.m._cal_split(s.split(), True)  # noqa: E731
        self.assertEqual(split("standup mon 9am for 30 min"), (["standup"], "mon 9am", "30min", None, False))
        self.assertEqual(split("gift for ann mon 9am until 11am"), (["gift", "for", "ann"], "mon 9am", None, "11am", False))
        self.assertEqual(split("leave mon until wed all day"), (["leave"], "mon", None, "wed", True))

    def test_a_date_that_can_not_be_right_makes_no_event_today(self):
        for words in ("dentist 18/12 3pm", "review 30 feb 3pm", "lunch next week fri 1pm", "rent in 2 months 9am",
                      "dentist thu 26 dec 3pm", "leave 18/12 all day", "trip next month 9am", "dentist fri 3pm until 2pm"):
            with self.subTest(words):
                out = self.chat("add " + words)
                self.assertNotIn("Would add", out)
                self.chat("ok")
                self.assertEqual(self.log, [])

    def test_a_day_or_time_left_in_the_title_is_refused(self):
        for words in ("dentist tomorrow morning 9am", "dentist tue from 3 to 4pm", "dentist 3pm to 4pm",
                      "leave mon to wed", "leave 28 dec - 1 jan", "dentist mon evening 7pm", "dentist sat 3pm mon 9am",
                      "dentist 4.1.2027 3pm", "dentist 9 to 10am mon", "dentist week after next mon 3pm"):
            with self.subTest(words):
                self.assertNotIn("Would add", self.chat("add " + words))
        self.assertIn('"until"', self.chat("add dentist tue from 3 to 4pm"))
        for words, title in (("movie night sat 7pm", "movie night"), ("rent feb 9am", "rent feb"),
                             ("back to school mon 9am", "back to school"), ("class a mon 9am", "class a"),
                             ("dinner the day after tomorrow 7pm", "dinner"), ("lunch coming mon 1pm", "lunch")):
            with self.subTest(words):
                self.assertIn(f'Would add "{title}" ', self.chat("add " + words))

    def test_pm_with_dots_does_not_hide_a_wrong_date(self):
        for w in ("p.m.", "3p.m."):  # hermes-time may start to read these
            self.assertTrue(self.m._cal_date_word(w))
        self.assertNotIn("Would add", self.chat("add dentist 18/12 3 p.m."))

    def test_a_time_the_clocks_skip_is_refused(self):
        out = self.chat("add dentist 28 mar 2027 1:30am")
        self.assertIn("clocks skip", out)

    def test_no_name_or_no_time_asks_for_it(self):
        for words in ("add fri 3pm", "add dentist", "move dentist", "delete"):
            with self.subTest(words):
                self.chat(words)
                self.assertFalse((self.tmp / "google_accounts/calendar.pending").exists())


class Answers(CalendarCase):
    def test_only_a_plain_ok_goes_ahead(self):
        self.chat("add dentist sat 3pm")
        for words in ("ok but make it 4pm", "yes wait", "ok no"):
            with self.subTest(words):
                self.chat(words)
                self.assertEqual(self.log, [])
        self.assertTrue(self.chat("OK!").startswith("Done"))
        self.assertEqual(len(self.log), 1)

    def test_no_drops_the_preview(self):
        self.chat("add dentist sat 3pm")
        self.chat("no")
        self.chat("ok")
        self.assertEqual(self.log, [])

    def test_a_new_request_ends_the_last_preview(self):
        self.event("a", "Dentist", "2026-12-28T15:00:00+00:00", "2026-12-28T16:00:00+00:00")
        for words in ("move nonesuch sat 3pm", "delete nonesuch", "add dentist 18/12 3pm"):
            with self.subTest(words):
                self.chat("delete dentist")
                self.chat(words)
                self.chat("ok")
                self.assertEqual(self.log, [])

    def test_an_ok_cut_off_after_google_took_it_is_not_done_again(self):
        self.chat("add gym sat 9am")
        self.boom = SystemExit("killed")
        with self.assertRaises(SystemExit):
            self.chat("ok")
        self.boom = None
        self.chat("ok")
        self.assertEqual(len(self.log), 1)

    def test_a_changed_event_needs_a_new_ok(self):
        self.event("a", "Dentist", "2026-12-28T15:00:00+00:00", "2026-12-28T16:00:00+00:00")
        self.chat("delete dentist")
        self.events["a"]["updated"] = "2"
        self.assertIn("Would delete", self.chat("ok"))
        self.assertEqual(self.log, [])
        self.assertIn("Done", self.chat("ok"))

    def test_an_ok_that_was_cut_off_does_not_say_try_again(self):
        ns = {}
        exec(self.m.GCAL_PY.replace("__TOOL__", "'/x'", 1).replace("__USAGE__", "'help'", 1), ns)
        with mock.patch("asyncio.create_subprocess_exec", mock.AsyncMock()) as run:
            run.return_value.communicate.side_effect = asyncio.TimeoutError
            run.return_value.kill = mock.Mock()
            self.assertNotIn("try again", asyncio.run(ns["_calendar"]("ok")))
            self.assertIn("try again", asyncio.run(ns["_calendar"]("list fri")))
            self.assertEqual(run.return_value.kill.call_count, 2)


class Add(CalendarCase):
    ADD = ("calendar", "add", "--account", "you", "--title", "Dentist", "--when", "sat 3pm")

    def add(self):
        code = re.search(r"code (\w+)", self.run_cmd(*self.ADD)).group(1)
        return lambda: self.run_cmd(*self.ADD, "--yes", code)

    def live(self):
        return [e for e in self.events.values() if e.get("status") != "cancelled"]

    def test_the_same_approved_command_twice_adds_one_event(self):
        go = self.add()
        self.assertIn("Done", go())
        self.assertIn("already", go())
        self.assertEqual((self.rc, len(self.live())), (0, 1))

    def test_an_event_deleted_or_moved_since_can_be_added_again(self):
        go = self.add()
        for change in ({"status": "cancelled"}, {"start": {"dateTime": "2026-12-27T15:00:00Z"}}):
            with self.subTest(change):
                go()
                self.live()[0].update(change)
                self.assertIn("Done", go())
        self.assertEqual(len(self.live()), 2)

    def test_the_id_is_one_google_accepts(self):
        self.add()()
        self.assertRegex(self.log[0][2]["id"], r"^[a-v0-9]{5,1024}$")

    def test_a_wrong_or_missing_code_changes_nothing(self):
        for code in (["--yes"], ["--yes", "zzzzzz"]):
            with self.subTest(code):
                self.assertIn("Would add", self.run_cmd(*self.ADD, *code))
                self.assertEqual((self.rc, self.log), (4, []))


class Move(CalendarCase):
    def setUp(self):
        super().setUp()
        self.event("a", "Dentist", "2026-12-28T15:00:00Z", "2026-12-28T16:30:00Z")
        self.event("l", "Leave", "2026-12-28", "2027-01-02")

    def test_a_whole_day_event_keeps_its_days(self):
        self.chat("move leave 4 jan")
        self.chat("ok")
        self.assertEqual(self.moved("l"), ("2027-01-04", "2027-01-09"))

    def test_a_new_last_day_wins(self):
        self.chat("move leave 4 jan until 5 jan")
        self.chat("ok")
        self.assertEqual(self.moved("l"), ("2027-01-04", "2027-01-06"))

    def test_only_a_new_day_keeps_the_time(self):
        self.chat("move dentist wed")
        self.chat("ok")
        self.assertEqual(self.moved(), ("2026-12-30T15:00", "2026-12-30T16:30"))

    def test_the_command_does_the_same(self):
        self.assertIn("3:00pm – 4:30pm", self.run_cmd("calendar", "move", "--account", "you", "a", "--when", "wed"))
        self.assertIn("Fri 8 Jan", self.run_cmd("calendar", "move", "--account", "you", "l", "--when", "4 jan"))

    def test_all_day_when_said(self):
        self.chat("move dentist wed all day")
        self.chat("ok")
        self.assertEqual(self.moved(), ("2026-12-30", "2026-12-31"))

    def test_the_length_stays_across_a_clock_change(self):
        self.chat("move dentist 28 mar 2027 12:30am")
        self.chat("ok")
        self.assertEqual(self.moved(), ("2027-03-28T00:30", "2027-03-28T03:00"))

    def test_by_number_to_later_today(self):
        self.chat("list 28 dec")
        self.chat("move 2 today 5pm")
        self.chat("ok")
        self.assertEqual(self.moved(), ("2026-12-25T17:00", "2026-12-25T18:30"))


if __name__ == "__main__":
    unittest.main()
