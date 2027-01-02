#!/usr/bin/env python3
# Run by setup-hermes.sh, menu option "Connector > Google". Not run directly.
"""Turn the owner's date/time words into exact times in the owner's time zone. Prints JSON.

  hermes-time "<start>" [--for 1h|30m|90m|2h30m] [--until "<end>"]   timed event (default 1 hour)
  hermes-time "<day>" --all-day [--until "<last day>"]                 all-day event
  hermes-time --day "<day>" [--days N]                                 a day (or N days) for listing
  hermes-time --zone                                                   the time zone in use
  hermes-time --self-test                                              built-in checks (PASS/FAIL)

Examples: "tomorrow 3pm", "Fri 3pm", "next friday 10am", "18 Dec 3pm", "Dec 18 3pm", "2026-12-18 15:00",
"today 9:30am", "in 3 days 9am". A bare weekday means the next such day that is not in the past.
An end follows its start: "10pm" --until "1am" ends the next day, "5 Jan" --until "Thu" is the Thursday after 5 Jan.
Numeric dates like 18/12 are refused (day/month or month/day?): write "18 Dec".
Time zone: `timezone:` in $HERMES_HOME/config.yaml, else the system zone (TZ, /etc/localtime), else UTC.
JSON keys: start, end, show, tz, and all_day / warning / note when they apply.
Bad input: one plain line on stderr, exit 1.
hermes-google loads this file and calls parse_event() / parse_day() / user_zone() / local_text().
"""
import functools
import json
import os
import re
import sys
from datetime import date, datetime, time, timedelta, timezone
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

MONTHS = {m: i for i, ms in enumerate(
    [("jan", "january"), ("feb", "february"), ("mar", "march"), ("apr", "april"), ("may",),
     ("jun", "june"), ("jul", "july"), ("aug", "august"), ("sep", "sept", "september"),
     ("oct", "october"), ("nov", "november"), ("dec", "december")], start=1) for m in ms}
DAYS = {d: i for i, ds in enumerate(
    [("mon", "monday"), ("tue", "tues", "tuesday"), ("wed", "weds", "wednesday"),
     ("thu", "thur", "thurs", "thursday"), ("fri", "friday"), ("sat", "saturday"),
     ("sun", "sunday")]) for d in ds}
FILLER = {"at", "on", "the", "of", "from", "this", "coming", "a", "an"}
MONTH_RE = "|".join(sorted(MONTHS, key=len, reverse=True))
DAY_RE = "|".join(sorted(DAYS, key=len, reverse=True))
NAMES = {"Asia/Singapore": "SGT", "Asia/Kuala_Lumpur": "MYT"}  # zones whose tz database label is only "+08"
TRY = 'Try like "Fri 18 Dec 3pm" or "2026-12-18 15:00"'


NIGHT = timedelta(hours=16)  # an end time earlier than the start is the next day's, up to this length
MAX_MINUTES = 366 * 24 * 60


class Bad(Exception):
    pass


def _dates_only(fn):
    """fn, with a result past the last year a computer date can hold refused in one plain line."""
    @functools.wraps(fn)
    def run(*args, **kw):
        try:
            return fn(*args, **kw)
        except OverflowError:
            raise Bad(f"That date is out of range. {TRY}")
    return run


# --- time zone -----------------------------------------------------------------
def _zone(name):
    try:
        return ZoneInfo(name) if name else None
    except (ZoneInfoNotFoundError, ValueError, OSError):
        return None


def _config_zone():
    path = os.path.join(os.environ.get("HERMES_HOME") or "/opt/data", "config.yaml")
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            text = f.read()
    except OSError:
        return ""
    try:
        import yaml
        v = (yaml.safe_load(text) or {}).get("timezone")
        return v.strip() if isinstance(v, str) else ""
    except ImportError:
        m = re.search(r"^timezone:\s*[\"']?([A-Za-z0-9_+\-/]+)", text, re.M)
        return m.group(1) if m else ""
    except Exception:  # a damaged config never stops the clock
        return ""


def _system_zone():
    tz = os.environ.get("TZ", "").lstrip(":")
    if "zoneinfo/" in tz:
        tz = tz.split("zoneinfo/", 1)[1]
    if _zone(tz):
        return tz
    link = os.path.realpath("/etc/localtime")
    if "zoneinfo/" in link and _zone(link.split("zoneinfo/", 1)[1]):
        return link.split("zoneinfo/", 1)[1]
    try:
        with open("/etc/timezone") as f:
            tz = f.read().strip()
        if _zone(tz):
            return tz
    except OSError:
        pass
    return "UTC"


def user_zone(tz=None):
    """(ZoneInfo, IANA name): tz if given, else Hermes' `timezone` setting, else the system zone, else UTC."""
    if isinstance(tz, ZoneInfo):
        return tz, tz.key
    for name in (tz, _config_zone(), _system_zone(), "UTC"):
        z = _zone(name)
        if z:
            return z, name
    raise Bad("no usable time zone")


def label(dt):
    """Zone label for that instant: SGT, GMT, BST, EST; UTC+08:00 when the tz database has only a number."""
    key = getattr(dt.tzinfo, "key", "")
    if key in NAMES:
        return NAMES[key]
    name = dt.tzname() or ""
    if not name or re.match(r"^[+-]\d", name):
        off = dt.utcoffset() or timedelta(0)
        sign = "-" if off < timedelta(0) else "+"
        mins = abs(int(off.total_seconds())) // 60
        return f"UTC{sign}{mins // 60:02d}:{mins % 60:02d}"
    return name


def local_text(value, tz=None):
    """'Fri 18 Dec 2026 15:00' in the owner's zone, from a datetime or ISO text ('' when unreadable)."""
    z, _ = user_zone(tz)
    try:
        dt = datetime.fromisoformat(value.replace("Z", "+00:00")) if isinstance(value, str) else value
    except ValueError:
        return ""
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=z)
    return dt.astimezone(z).strftime("%a %-d %b %Y %H:%M")


def _local(d, t, z, phrase, note):
    """d + t as a real moment in zone z: refuses a time the clocks skip, takes the first of a repeated one."""
    dt = datetime.combine(d, t, z)
    back = dt.astimezone(timezone.utc).astimezone(z)
    if back.replace(tzinfo=None) != dt.replace(tzinfo=None):
        raise Bad(f'"{phrase}" does not exist in {z.key}: the clocks skip that hour on '
                  f'{d.strftime("%-d %b %Y")}. Pick another time')
    if dt.replace(fold=1).utcoffset() != dt.utcoffset():
        note.append(f'{clock(dt)} on {d.strftime("%-d %b %Y")} happens twice in {z.key} (the clocks go back); '
                    f'using the first one ({label(dt)})')
    return dt


def _midnight(d, z):
    """Start of day d in zone z (the first real moment, where the clocks skip midnight)."""
    return datetime.combine(d, time(0), z).astimezone(timezone.utc).astimezone(z)


# --- parsing -------------------------------------------------------------------
def take(pattern, text):
    """Find pattern; return (match, text with the match removed)."""
    m = re.search(pattern, text)
    if not m:
        return None, text
    return m, (text[:m.start()] + " " + text[m.end():])


def parse_time(text):
    """Return (time or None, remaining text)."""
    m, rest = take(r"\b(\d{1,2})(?:[:.](\d{2}))?\s*([ap])\.?m\b", text)
    if m:
        h, mi = int(m.group(1)), int(m.group(2) or 0)
        if not 1 <= h <= 12 or mi > 59:
            raise Bad(f'"{m.group(0)}" is not a real time')
        h = h % 12 + (12 if m.group(3) == "p" else 0)
        return time(h, mi), rest
    m, rest = take(r"\b(\d{1,2})[:.](\d{2})(?::\d{2})?\b(?![./-]\d)", text)
    if m:
        h, mi = int(m.group(1)), int(m.group(2))
        if h > 23 or mi > 59:
            raise Bad(f'"{m.group(0)}" is not a real time')
        return time(h, mi), rest
    m, rest = take(r"\bnoon\b|\bmidday\b", text)
    if m:
        return time(12, 0), rest
    m, rest = take(r"\bmidnight\b", text)
    if m:
        return time(0, 0), rest
    return None, text


def make_date(y, mo, d, phrase):
    try:
        return date(y, mo, d)
    except ValueError:
        raise Bad(f'"{phrase}" is not a real date')


def roll_forward(mo, d, phrase, today, start=None):
    """Day + month with no year: this year, or next year if already past; for an end, the first one from start on."""
    dt = make_date(today.year, mo, d, phrase)
    dt = dt if dt >= today else make_date(today.year + 1, mo, d, phrase)
    return dt if start is None or dt >= start else roll_forward(mo, d, phrase, start)


def parse_date(text, today, phrase, start=None):
    """Return (date or None, weekday asked or None, date came from a bare weekday, remaining text).

    start: for an end, the day the event starts; a weekday or a date without a year is never before it."""
    found = None
    m, text = take(r"\b(\d{4})-(\d{1,2})-(\d{1,2})\b", text)
    if m:
        found = make_date(int(m.group(1)), int(m.group(2)), int(m.group(3)), phrase)
    num = re.search(r"\b\d{1,2}[/-]\d{1,2}(?:[/-]\d{2,4})?\b", text)
    if num:
        raise Bad(f'"{num.group(0)}" could be day/month or month/day; write the month as a word, like "18 Dec"')
    if found is None:
        m, text = take(rf"\b(\d{{1,2}})(?:st|nd|rd|th)?\s+(?:of\s+)?({MONTH_RE})\b(?:\.?\s+(\d{{4}}))?", text)
        if m:
            d, mo = int(m.group(1)), MONTHS[m.group(2)]
            found = (make_date(int(m.group(3)), mo, d, phrase) if m.group(3)
                     else roll_forward(mo, d, phrase, today, start))
    if found is None:
        m, text = take(rf"\b({MONTH_RE})\.?\s+(\d{{1,2}})(?:st|nd|rd|th)?\b(?:\s+(\d{{4}}))?", text)
        if m:
            mo, d = MONTHS[m.group(1)], int(m.group(2))
            found = (make_date(int(m.group(3)), mo, d, phrase) if m.group(3)
                     else roll_forward(mo, d, phrase, today, start))
    for pattern, days in ((r"\bday after tomorrow\b", 2), (r"\b(tomorrow|tmrw|tmr|tomorow)\b", 1),
                          (r"\b(today|tonight)\b", 0)):
        if found is None:
            m, text = take(pattern, text)
            if m:
                found = today + timedelta(days=days)
    if found is None:
        m, text = take(r"\bin\s+(\d{1,3})\s+(day|days|week|weeks)\b", text)
        if m:
            found = today + timedelta(days=int(m.group(1)) * (7 if m.group(2).startswith("week") else 1))
    nxt, text = take(r"\bnext\s+(?=(" + DAY_RE + r")\b)", text)
    wd, text = take(rf"\b({DAY_RE})\b", text)
    weekday = DAYS[wd.group(1)] if wd else None
    from_weekday = found is None and weekday is not None
    if from_weekday:
        ahead = (weekday - today.weekday()) % 7
        if nxt and ahead == 0:
            ahead = 7
        found = today + timedelta(days=ahead)
        if start is not None and found < start:
            found = start + timedelta(days=(weekday - start.weekday()) % 7 or (7 if nxt else 0))
    elif nxt and found is not None:
        raise Bad(f'"{phrase}": use either "next <weekday>" or a date, not both')
    return found, weekday, from_weekday, text


def parse_when(phrase, today, need_time=True, default_date=None, start=None):
    """Return (date, time or None, from_weekday). Raises Bad on anything it does not understand."""
    raw = " ".join(str(phrase or "").split())
    text = " " + re.sub(r"(\d{4}-\d{2}-\d{2})t(?=\d)", r"\1 ", raw.lower()) + " "
    text = text.replace(",", " ")
    t, text = parse_time(text)
    d, weekday, from_weekday, text = parse_date(text, today, raw, start)
    leftover = [w for w in re.findall(r"[a-z0-9]+", text) if w not in FILLER]
    if leftover == ["12"] and re.search(r"\b12 (noon|midday|midnight)\b", raw.lower()):
        leftover = []
    if leftover:
        raise Bad(f'Could not understand "{raw}" (stuck on "{" ".join(leftover)}"). {TRY}')
    if d is None:
        d = default_date
    if d is None:
        if t is None:
            raise Bad(f'Could not understand "{raw}". {TRY}')
        d = today  # time only: today
    if weekday is not None and d.weekday() != weekday:
        raise Bad(f'"{raw}" does not match: {d.strftime("%-d %b %Y")} is a {d.strftime("%A")}')
    if need_time and t is None:
        raise Bad(f'No time in "{raw}"; add one like 3pm, or make it an all-day event')
    return d, t, from_weekday


def parse_duration(s):
    v = str(s).strip().lower().replace(" ", "")
    m = re.fullmatch(r"(?:(\d+(?:\.\d+)?)(?:h|hr|hrs|hour|hours))?(?:(\d+)(?:m|min|mins|minute|minutes))?", v)
    if not v or not m or not (m.group(1) or m.group(2)):
        raise Bad(f'Bad length "{s}"; use like 1h, 30m, 90m or 2h30m')
    if len(v) > 20:
        raise Bad(f'Bad length "{str(s)[:20]}..."; use like 1h, 30m, 90m or 2h30m')
    mins = round(float(m.group(1) or 0) * 60) + int(m.group(2) or 0)
    if mins > MAX_MINUTES:
        raise Bad(f'Bad length "{s}"; it must be a year at most')
    if mins <= 0:
        raise Bad(f'Bad length "{s}"; it must be longer than 0 minutes')
    return timedelta(minutes=mins)


def clock(dt):
    return dt.strftime("%-I:%M%p").lower()


def day_text(d):
    return d.strftime("%a %-d %b %Y")


def _check_year(d, last, until):
    """Refuse "30 Dec" until "20 Dec", which would run for almost a year, unless the end's year was given."""
    named = re.search(rf"\b({MONTH_RE})\b", str(until or "").lower()) and not re.search(r"\b\d{4}\b", str(until))
    if named and last.year > d.year and last - d > timedelta(days=330):
        raise Bad(f'The end ("{until}") is almost a year after the start; add the year if you mean {last.year}')


def _check_passed(text, d, until, today):
    """Refuse "24 Dec" until "26 Dec" said on 25 Dec: it began days ago, yet "24 Dec" alone means next year's."""
    if (d.year > today.year and re.search(rf"\b({MONTH_RE})\b", str(text).lower())
            and not re.search(r"\b\d{4}\b", str(text))):
        end = parse_when(until, today, need_time=False, default_date=d)[0]  # as if the start had no say
        if end < d and end - (d - timedelta(days=365)) <= timedelta(days=183):
            raise Bad(f'"{text}" has already passed this year; add the year, {d.year - 1} or {d.year}')


def _now(now, z):
    now = now or datetime.now(z)
    return (now if now.tzinfo else now.replace(tzinfo=z)).astimezone(z)


@_dates_only
def parse_day(text, days=1, now=None, tz=None):
    """{start, end, show, tz}: midnight to midnight for a day (or N days) in the owner's zone."""
    z, name = user_zone(tz)
    if not isinstance(days, int) or not 1 <= days <= 62:
        raise Bad("--days must be a whole number from 1 to 62")
    d, _, _ = parse_when(text, _now(now, z).date(), need_time=False)
    last = d + timedelta(days=days - 1)
    show = day_text(d) if days == 1 else f"{day_text(d)} – {day_text(last)}"
    return {"start": _midnight(d, z).isoformat(), "end": _midnight(d + timedelta(days=days), z).isoformat(),
            "show": show, "tz": name}


@_dates_only
def parse_event(text, for_=None, until=None, all_day=False, now=None, tz=None):
    """{start, end, show, tz} (+ all_day, warning, note) for an event starting at `text`."""
    z, name = user_zone(tz)
    now = _now(now, z)
    today = now.date()
    if not str(text or "").strip():
        raise Bad(f"Say when, for example \"Fri 3pm\". {TRY}")
    if all_day:
        if for_:
            raise Bad('A length does not go with an all-day event; give the last day instead (--until "<day>")')
        d, t, _ = parse_when(text, today, need_time=False)
        last, ut, _ = parse_when(until, today, need_time=False, default_date=d, start=d) if until else (d, None, None)
        if t is not None or ut is not None:
            raise Bad(f'An all-day event has no time; leave it out of "{until if t is None else text}"')
        if until:
            _check_passed(text, d, until, today)
        if last < d:
            raise Bad("The last day is before the first day")
        _check_year(d, last, until)
        show = (day_text(d) if last == d else f"{day_text(d)} – {day_text(last)}") + " (all day)"
        out = {"start": d.isoformat(), "end": (last + timedelta(days=1)).isoformat(), "show": show,
               "tz": name, "all_day": True}
        if last < today:
            out["warning"] = "This day is in the past"
        return out
    if for_ and until:
        raise Bad("Give a length or an end time, not both")
    note = []
    d, t, from_weekday = parse_when(text, today)
    if from_weekday and datetime.combine(d, t, z) < now:  # a bare weekday never means a time already gone
        d += timedelta(days=7)
    s = _local(d, t, z, " ".join(str(text).split()), note)
    if until:
        ud, ut, _ = parse_when(until, today, default_date=d, start=d)
        _check_passed(text, d, until, today)
        if datetime.combine(ud, ut) <= datetime.combine(d, t):  # "10pm until 1am": a time alone moves to the next day
            nd = parse_when(until, today, default_date=d + timedelta(days=1), start=d)[0]
            if datetime.combine(nd, ut) - datetime.combine(d, t) <= NIGHT:
                ud = nd
        _check_year(d, ud, until)
        e = _local(ud, ut, z, " ".join(str(until).split()), note)
        if e <= s:
            raise Bad(f'The end ("{until}") is not after the start ("{text}")')
    else:
        dur = parse_duration(for_) if for_ else timedelta(hours=1)
        e = (s.astimezone(timezone.utc) + dur).astimezone(z)  # real elapsed time, also across a clock change
    ls, le = label(s), label(e)
    tail = f"({ls})" if ls == le else f"({ls} – {le})"
    if e.date() == s.date():
        show = f"{day_text(s)}, {clock(s)} – {clock(e)} {tail}"
    else:
        show = f"{day_text(s)}, {clock(s)} – {day_text(e)}, {clock(e)} {tail}"
    out = {"start": s.isoformat(), "end": e.isoformat(), "show": show, "tz": name}
    if s < now:
        out["warning"] = "This start time is in the past"
    if note:
        out["note"] = "; ".join(dict.fromkeys(note))
    return out


# --- self-test -----------------------------------------------------------------
def self_test():
    import tempfile
    sg, ldn, ny = ZoneInfo("Asia/Singapore"), ZoneInfo("Europe/London"), ZoneInfo("America/New_York")
    n_sg = datetime(2026, 12, 13, 10, 0, tzinfo=sg)       # a Sunday
    n_ldn = datetime(2027, 3, 27, 12, 0, tzinfo=ldn)      # the day before the clocks go forward
    n_ny = datetime(2026, 12, 13, 10, 0, tzinfo=ny)
    E, D = parse_event, parse_day
    cases = [
        ("SG tomorrow 3pm", lambda: E("tomorrow 3pm", now=n_sg, tz=sg),
         {"start": "2026-12-14T15:00:00+08:00", "end": "2026-12-14T16:00:00+08:00",
          "show": "Mon 14 Dec 2026, 3:00pm – 4:00pm (SGT)", "tz": "Asia/Singapore"}),
        ("SG Fri 3pm for 90m", lambda: E("Fri 3pm", for_="90m", now=n_sg, tz=sg),
         {"start": "2026-12-18T15:00:00+08:00", "end": "2026-12-18T16:30:00+08:00"}),
        ("SG Dec 18 3pm until 5pm", lambda: E("Dec 18 3pm", until="5pm", now=n_sg, tz=sg),
         {"end": "2026-12-18T17:00:00+08:00"}),
        ("SG bare weekday already gone", lambda: E("Sun 9am", now=n_sg, tz=sg),
         {"start": "2026-12-20T09:00:00+08:00"}),
        ("SG next Sun", lambda: E("next sunday 11am", now=n_sg, tz=sg), {"start": "2026-12-20T11:00:00+08:00"}),
        ("SG past warning", lambda: E("today 9am", now=n_sg, tz=sg), {"warning": "This start time is in the past"}),
        ("SG ISO", lambda: E("2026-12-18T15:00", now=n_sg, tz=sg), {"start": "2026-12-18T15:00:00+08:00"}),
        ("SG all day range", lambda: E("18 Dec", until="20 Dec", all_day=True, now=n_sg, tz=sg),
         {"start": "2026-12-18", "end": "2026-12-21", "all_day": True}),
        ("SG week from Mon", lambda: D("Mon", days=7, now=n_sg, tz=sg),
         {"start": "2026-12-14T00:00:00+08:00", "end": "2026-12-21T00:00:00+08:00"}),
        ("SG rolls to next year", lambda: E("5 Jan 9am", now=n_sg, tz=sg), {"start": "2027-01-05T09:00:00+08:00"}),
        ("SG 18/12 refused", lambda: E("18/12 3pm", now=n_sg, tz=sg), "day/month or month/day"),
        ("SG 12/18 refused", lambda: E("12/18", now=n_sg, tz=sg), "day/month or month/day"),
        ("SG 18-12-2026 refused", lambda: D("18-12-2026", now=n_sg, tz=sg), "day/month or month/day"),
        ("SG weekday mismatch", lambda: E("Thu 18 Dec 3pm", now=n_sg, tz=sg), "is a Friday"),
        ("SG no time", lambda: E("tomorrow", now=n_sg, tz=sg), "No time in"),
        ("SG nonsense", lambda: E("whenever", now=n_sg, tz=sg), "Could not understand"),
        ("SG 13pm", lambda: E("13pm", now=n_sg, tz=sg), "not a real time"),
        ("SG 30 Feb", lambda: E("30 Feb 3pm", now=n_sg, tz=sg), "not a real date"),
        ("SG for and until", lambda: E("Fri 3pm", for_="1h", until="5pm", now=n_sg, tz=sg), "not both"),
        ("LDN today GMT", lambda: E("today 3pm", now=n_ldn, tz=ldn),
         {"start": "2027-03-27T15:00:00+00:00", "show": "Sat 27 Mar 2027, 3:00pm – 4:00pm (GMT)"}),
        ("LDN tomorrow BST", lambda: E("tomorrow 3pm", now=n_ldn, tz=ldn),
         {"start": "2027-03-28T15:00:00+01:00", "show": "Sun 28 Mar 2027, 3:00pm – 4:00pm (BST)"}),
        ("LDN gap refused", lambda: E("2027-03-28 01:30", now=n_ldn, tz=ldn), "clocks skip"),
        ("LDN 2h across the change", lambda: E("28 Mar 2027 0:30", for_="2h", now=n_ldn, tz=ldn),
         {"start": "2027-03-28T00:30:00+00:00", "end": "2027-03-28T03:30:00+01:00",
          "show": "Sun 28 Mar 2027, 12:30am – 3:30am (GMT – BST)"}),
        ("LDN repeated hour", lambda: E("31 Oct 2027 1:30am", now=n_ldn, tz=ldn),
         {"start": "2027-10-31T01:30:00+01:00", "note": "1:30am on 31 Oct 2027 happens twice in Europe/London "
                                                         "(the clocks go back); using the first one (BST)"}),
        ("LDN day of the change", lambda: D("28 Mar 2027", now=n_ldn, tz=ldn),
         {"start": "2027-03-28T00:00:00+00:00", "end": "2027-03-29T00:00:00+01:00"}),
        ("NY tomorrow EST", lambda: E("tomorrow 3pm", now=n_ny, tz=ny),
         {"start": "2026-12-14T15:00:00-05:00", "show": "Mon 14 Dec 2026, 3:00pm – 4:00pm (EST)",
          "tz": "America/New_York"}),
        ("NY gap refused", lambda: E("14 Mar 2027 2:30am", now=n_ny, tz=ny), "clocks skip"),
        ("NY repeated hour", lambda: E("7 Nov 2027 1:30am", now=n_ny, tz=ny),
         {"start": "2027-11-07T01:30:00-04:00"}),
        ("NY 12/18 refused", lambda: E("12/18 3pm", now=n_ny, tz=ny), "day/month or month/day"),
        ("label UTC+offset", lambda: {"l": label(datetime(2026, 12, 13, tzinfo=ZoneInfo("America/Sao_Paulo")))},
         {"l": "UTC-03:00"}),
        ("local text", lambda: {"t": local_text("2026-12-18T07:00:00Z", sg)}, {"t": "Fri 18 Dec 2026 15:00"}),
    ]
    with tempfile.TemporaryDirectory() as home:
        with open(os.path.join(home, "config.yaml"), "w") as f:
            f.write("model: x\ntimezone: \"Europe/London\"\n")
        old = os.environ.get("HERMES_HOME")
        os.environ["HERMES_HOME"] = home
        try:
            zone = {"z": user_zone()[1]}
            cases.append(("zone from config.yaml", lambda: zone, {"z": "Europe/London"}))
        finally:
            if old is None:
                os.environ.pop("HERMES_HOME")
            else:
                os.environ["HERMES_HOME"] = old
    failed = 0
    for title, run, want in cases:
        try:
            got = run()
            ok = isinstance(want, dict) and all(got.get(k) == v for k, v in want.items())
            why = "" if ok else f"got {json.dumps(got, ensure_ascii=False)}"
        except Bad as e:
            ok = isinstance(want, str) and want in str(e)
            why = "" if ok else f"refused: {e}"
        failed += not ok
        print(f"{'PASS' if ok else 'FAIL'}  {title}" + (f"  ({why})" if why else ""))
    print(f"{len(cases) - failed} passed, {failed} failed")
    return 1 if failed else 0


# --- command line --------------------------------------------------------------
def main(argv):
    start = until = dur = day = None
    all_day = False
    days = 1
    i = 0
    while i < len(argv):
        a = argv[i]
        if a in ("-h", "--help"):
            print(__doc__.strip())
            return 0
        if a == "--self-test":
            return self_test()
        if a == "--zone":
            print(user_zone()[1])
            return 0
        if a in ("--for", "--until", "--day", "--days"):
            if i + 1 >= len(argv):
                raise Bad(f"{a} needs a value")
            val = argv[i + 1]
            if a == "--for":
                dur = val
            elif a == "--until":
                until = val
            elif a == "--day":
                day = val
            else:
                if not val.isdigit():
                    raise Bad("--days must be a whole number from 1 to 62")
                days = int(val)
            i += 2
            continue
        if a == "--all-day":
            all_day = True
        elif a.startswith("--"):
            raise Bad(f"Unknown option {a}")
        else:
            start = a if start is None else start + " " + a
        i += 1
    usage = 'Usage: hermes-time "<start>" [--for 1h] [--until "<end>"] [--all-day]  or  hermes-time --day "<day>"'
    if day is not None:
        if start or dur or until or all_day:
            raise Bad(usage)
        out = parse_day(day, days)
    elif start is None:
        raise Bad(usage)
    else:
        out = parse_event(start, dur, until, all_day)
    print(json.dumps(out, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except Bad as exc:
        print(str(exc), file=sys.stderr)
        sys.exit(1)
