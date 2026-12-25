#!/usr/bin/env python3
# Purpose: hermes-time: the owner's words become the right day and time, or one plain refusal
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_hermes_time.py
# =============================================================================

import contextlib
import io
import os
import subprocess
import sys
import unittest
from datetime import datetime, time
from unittest import mock
from zoneinfo import ZoneInfo

from harness import ROOT, TempCase, load_py

T = load_py("apps/hermes-time.py")
SG = ZoneInfo("Asia/Singapore")
FRI = datetime(2026, 12, 25, 10, 0, tzinfo=SG)  # a Friday, 10am


def event(text, until=None, now=FRI, tz=SG, **kw):
    e = T.parse_event(text, until=until, now=now, tz=tz, **kw)
    cut = 10 if e.get("all_day") else 16
    return e["start"][:cut], e["end"][:cut]


class Case(unittest.TestCase):
    def refused(self, *args, **kw):
        with self.assertRaises(T.Bad) as c:
            event(*args, **kw)
        self.assertNotIn("\n", str(c.exception))


class Ends(Case):
    def test_an_end_after_midnight_is_the_next_day(self):
        for until, end in (("1am", "2026-12-27T01:00"), ("midnight", "2026-12-27T00:00"), ("7am", "2026-12-27T07:00"),
                           ("11pm", "2026-12-26T23:00")):
            with self.subTest(until):
                self.assertEqual(event("tomorrow 10pm", until), ("2026-12-26T22:00", end))

    def test_an_end_just_before_the_start_is_still_refused(self):
        self.refused("tomorrow 3pm", "2pm")
        self.refused("tomorrow 3pm", "3pm")

    def test_an_end_with_a_day_never_moves(self):
        self.refused("tomorrow 10pm", "tomorrow 1am")
        self.refused("28 Dec 10pm", "28 Dec 1am")
        self.refused("tomorrow 10pm", "today 11pm")

    def test_an_end_counts_from_the_start_day(self):
        for text, until, want in (
                ("Fri 9am", "Fri 5pm", ("2027-01-01T09:00", "2027-01-01T17:00")),
                ("5 Jan 9am", "Thu 10am", ("2027-01-05T09:00", "2027-01-07T10:00")),
                ("next fri 9am", "next fri 5pm", ("2027-01-01T09:00", "2027-01-01T17:00")),
                ("5 Jan 2028 9am", "7 Jan 9am", ("2028-01-05T09:00", "2028-01-07T09:00")),
                ("mon 9am", "in 5 days 9am", ("2026-12-28T09:00", "2026-12-30T09:00"))):
            with self.subTest(text):
                self.assertEqual(event(text, until), want)

    def test_all_day_ranges(self):
        for text, until, want in (
                ("next fri", "sun", ("2027-01-01", "2027-01-04")),
                ("30 Dec", "2 Jan", ("2026-12-30", "2027-01-03")),
                ("24 Dec 2026", "26 Dec", ("2026-12-24", "2026-12-27")),
                ("24 Dec 2027", "26 Dec", ("2027-12-24", "2027-12-27")),
                ("5 Jan", "Thu", ("2027-01-05", "2027-01-08")),
                ("today", "next mon", ("2026-12-25", "2026-12-29")),
                ("28 Dec", "2 Jul", ("2026-12-28", "2027-07-03")),
                ("4 Jan", "next mon", ("2027-01-04", "2027-01-12")),
                ("4 Jan", "mon", ("2027-01-04", "2027-01-05")),
                ("30 Dec", "20 Dec 2027", ("2026-12-30", "2027-12-21")),
                ("today", "in 30 weeks", ("2026-12-25", "2027-07-24")),
                ("28 Dec", None, ("2026-12-28", "2026-12-29"))):
            with self.subTest(text):
                self.assertEqual(event(text, until, all_day=True), want)

    def test_an_end_before_the_start_is_not_a_year_long(self):
        self.refused("30 Dec", "20 Dec", all_day=True)
        self.refused("30 Dec 9am", "20 Dec 9am")
        self.refused("tomorrow", "today", all_day=True)

    def test_an_event_that_already_began_is_not_moved_to_next_year(self):
        for until in ("26 Dec", "Sun", "tomorrow"):
            with self.subTest(until):
                self.refused("24 Dec", until, all_day=True)
                self.refused("24 Dec 9am", until + " 5pm")
        self.assertEqual(event("24 Dec 10pm", "1am"), ("2027-12-24T22:00", "2027-12-25T01:00"))

    def test_an_all_day_event_never_drops_a_time(self):
        self.refused("tomorrow 10pm", all_day=True)
        self.refused("tomorrow", "28 Dec 5pm", all_day=True)


class Starts(Case):
    def test_weekdays_and_years(self):
        for text, want in (("Fri 11am", "2026-12-25T11:00"), ("Fri 9am", "2027-01-01T09:00"),
                           ("next fri 11am", "2027-01-01T11:00"), ("5 Jan 9am", "2027-01-05T09:00"),
                           ("31 Dec 11pm", "2026-12-31T23:00"), ("29 Feb 2028 9am", "2028-02-29T09:00")):
            with self.subTest(text):
                self.assertEqual(event(text)[0], want)
        self.assertEqual(event("31 Dec 11pm")[1], "2027-01-01T00:00")
        self.assertIn("warning", T.parse_event("25 Dec 9am", now=FRI, tz=SG))

    def test_everyday_ways_to_write_it(self):
        for text, want in (("28th of December 3pm", "2026-12-28T15:00"), ("the 28th of dec, 3 p.m.", "2026-12-28T15:00"),
                           ("Dec. 28 9.30 a.m.", "2026-12-28T09:30"), ("28 Dec. 2027 3pm", "2027-12-28T15:00"),
                           ("tomorrow 12 noon", "2026-12-26T12:00"), ("jan 12 noon", "2027-01-12T12:00"),
                           ("5 jan 12 noon", "2027-01-05T12:00"), ("28 of may 3pm", "2027-05-28T15:00")):
            with self.subTest(text):
                self.assertEqual(event(text)[0], want)

    def test_refused(self):
        for text in ("Thu 18 Dec 2026 3pm", "29 Feb 2027 9am", "18/12 3pm", "tomorrow", "tomorrow 13 noon",
                     "tomorrow 12 3pm", "next 28 dec 3pm", "whenever", ""):
            with self.subTest(text):
                self.refused(text)

    def test_clock_times(self):
        for text, want in (("12am", time(0)), ("12pm", time(12)), ("12:30am", time(0, 30)), ("3.30pm", time(15, 30)),
                           ("noon", time(12)), ("midnight", time(0)), ("23:59", time(23, 59))):
            with self.subTest(text):
                self.assertEqual(T.parse_time(text)[0], want)
        for text in ("13pm", "0am", "24:00", "9:60"):
            with self.subTest(text), self.assertRaises(T.Bad):
                T.parse_time(text)

    def test_clock_changes(self):
        ldn = ZoneInfo("Europe/London")
        now = datetime(2026, 7, 1, 9, 0, tzinfo=ldn)
        self.refused("28 Mar 2027 01:30", now=now, tz=ldn)
        self.assertEqual(event("28 Mar 2027 0:30", now=now, tz=ldn, for_="2h")[1], "2027-03-28T03:30")
        self.assertIn("note", T.parse_event("25 Oct 2026 01:30", now=now, tz=ldn))
        day = T.parse_day("25 oct", now=now, tz=ldn)
        hours = datetime.fromisoformat(day["end"]) - datetime.fromisoformat(day["start"])
        self.assertEqual(hours.total_seconds(), 25 * 3600)
        # the skipped hour is on the start day, the end is on the next one
        self.assertEqual(event("28 Mar 2027 10pm", "1:30am", now=now, tz=ldn)[1], "2027-03-29T01:30")


class OddInput(TempCase):
    def test_lengths_and_dates_out_of_range(self):
        for kw in ({"for_": "99999999h"}, {"for_": "9" * 5000 + "h"}, {"for_": "0m"}):
            with self.assertRaises(T.Bad):
                T.parse_event("tomorrow 3pm", now=FRI, tz=SG, **kw)
        with self.assertRaises(T.Bad):
            T.parse_event("9999-12-31", all_day=True, now=FRI, tz=SG)
        with self.assertRaises(T.Bad):
            T.parse_event("9999-12-31 11:30pm", now=FRI, tz=SG)
        with self.assertRaises(T.Bad):
            T.parse_day("9999-12-31", now=FRI, tz=SG)
        self.assertEqual(event("tomorrow 3pm", for_="60000m")[1], "2027-02-06T07:00")  # a long event keeps its length

    def test_the_zone_setting(self):
        for data, want in ((b'timezone: "Europe/London"\n', "Europe/London"), (b"timezone: Asia/Tokyo\n", "Asia/Tokyo"),
                           (b"a: \xff\ntimezone: Asia/Tokyo\n", "Asia/Tokyo"), (b"timezone: Nowhere/City\n", "America/New_York"),
                           (b"model: x\n", "America/New_York")):
            with self.subTest(data):
                (self.tmp / "config.yaml").write_bytes(data)
                r = subprocess.run([sys.executable, "-B", str(ROOT / "apps/hermes-time.py"), "--zone"], text=True,
                                   capture_output=True,
                                   env={**os.environ, "HERMES_HOME": str(self.tmp), "TZ": "America/New_York"})
                self.assertEqual((r.returncode, r.stdout.strip()), (0, want), r.stderr)

    def test_the_built_in_checks_pass(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(T.self_test(), 0, out)


class ChatCalendar(TempCase):
    """/gcal splits title and time with hermes-time: a clock time never becomes an all-day event."""

    def setUp(self):
        super().setUp()
        (self.tmp / "config.yaml").write_text("timezone: Asia/Singapore\n")
        with mock.patch.dict(os.environ, {"HERMES_HOME": str(self.tmp)}):
            self.google = load_py("apps/hermes-google.py")
            self.google._time()

    def split(self, text):
        return self.google._cal_split(text.split(), need_title=True)

    def test_split(self):
        for text, want in (
                ("party tomorrow 10pm until 1am", (["party"], "tomorrow 10pm", None, "1am", False)),
                ("party tomorrow 10pm until midnight", (["party"], "tomorrow 10pm", None, "midnight", False)),
                ("lunch tomorrow 12 noon", (["lunch"], "tomorrow 12 noon", None, None, False)),
                ("leave tomorrow all day", (["leave"], "tomorrow", None, None, True))):
            with self.subTest(text):
                self.assertEqual(self.split(text), want)

    def test_a_time_it_cannot_use_is_never_an_event(self):
        try:   # asked again, or refused with the reason
            got = self.split("party tomorrow 3pm until 2pm")
        except self.google.Fail as e:
            got = None
            self.assertIn("not after the start", str(e))
        self.assertIsNone(got)


if __name__ == "__main__":
    unittest.main()
