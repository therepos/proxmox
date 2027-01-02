#!/usr/bin/env python3
# Purpose: Google Contacts through hermes-google: nothing is written without the right ok, and failures say what was done
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_hermes_google_contacts.py
# =============================================================================

import asyncio
import contextlib
import copy
import datetime
import io
import os
import re
import time
import unittest
from unittest import mock

from harness import TempCase, load_py

SYNC = ("--from", "primary", "--to", "secondary")
DELETE = ("contacts-delete", "--pair", "primary,secondary", "--account", "primary")


class Clock:
    """The time module with a clock that only moves when the code sleeps."""

    def __init__(self):
        self.at = time.time()

    def __getattr__(self, name):
        return getattr(time, name)

    def time(self):
        return self.at

    monotonic = time

    def sleep(self, secs):
        self.at += secs


class ContactsCase(TempCase):
    """hermes-google with two made-up accounts instead of the People API."""

    def setUp(self):
        super().setUp()
        (self.tmp / "google_accounts").mkdir()
        self.write("config.yaml", "timezone: Europe/London\n")
        env = mock.patch.dict(os.environ, HERMES_GOOGLE_DATA=str(self.tmp), HERMES_HOME=str(self.tmp))
        env.start()
        self.addCleanup(env.stop)
        self.m = load_py("apps/hermes-google.py")
        self.m.time = self.clock = Clock()
        self.m._people = self.people
        self.db = {"primary": [], "secondary": []}
        self.log, self.n, self.break_on = [], 0, {}

    def person(self, account, name, phone=(), email=(), note="", **more):
        self.n += 1
        p = {"resourceName": f"people/c{self.n}", "etag": f"e{self.n}",
             "names": [{"displayName": name, "givenName": name}], "phoneNumbers": [{"value": x} for x in phone],
             "emailAddresses": [{"value": x} for x in email], **more}
        if note:
            p["biographies"] = [{"value": note}]
        self.db[account].append(p)
        return p

    def people(self, account, method, path, data=None):
        rows = self.db[account]
        if method == "GET":
            return {"connections": copy.deepcopy(rows)} if "connections" in path else {}
        self.log.append((method, account, path.split("?")[0]))
        if len(self.log) in self.break_on:
            raise self.break_on[len(self.log)]
        self.n += 1
        if "createContact" in path:
            new = {**copy.deepcopy(data), "resourceName": f"people/c{self.n}", "etag": f"e{self.n}"}
            for x in new.get("names", []):
                x["displayName"] = x.get("givenName") or x.get("unstructuredName", "")
            rows.append(new)
            return copy.deepcopy(new)
        p = next(x for x in rows if path.startswith(x["resourceName"] + ":"))
        if method == "DELETE":
            rows.remove(p)
            return {}
        if data["etag"] != p["etag"]:
            raise self.m.Fail("HTTP 400: Request person.etag is different than the current person.etag.")
        p.update({**copy.deepcopy(data), "etag": f"e{self.n}"})
        return copy.deepcopy(p)

    def run_cmd(self, *argv):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.rc = self.m.main(list(argv))
        return out.getvalue()

    def reply(self, text):
        return self.run_cmd("contacts-reply", "--text", text)

    def names(self, account):
        return [p["names"][0]["displayName"] for p in self.db[account]]


class SyncAll(ContactsCase):
    def test_nothing_is_written_when_something_changed_after_the_preview(self):
        self.person("primary", "Ann Tan", ["91234567"])
        self.run_cmd("contacts-sync-all", *SYNC)
        self.person("primary", "Eve New", ["98765432"])
        out = self.reply("ok")
        self.assertEqual(self.log, [], out)
        self.assertIn("Eve New", out)
        self.reply("ok")  # the new preview is approved
        self.assertEqual(self.names("secondary"), ["Ann Tan", "Eve New"])

    def test_nothing_is_written_with_a_made_up_code(self):
        self.person("primary", "Ann Tan", ["91234567"])
        self.run_cmd("contacts-sync-all", *SYNC, "--yes", "zzzzzz")
        self.assertEqual(self.log, [])

    def test_two_contacts_of_one_person_do_not_stop_the_rest(self):
        self.person("primary", "Ann Work", ["91234567"], ["a@work.example"])
        self.person("primary", "Ann Home", ["91234567"], ["a@home.example"])
        self.person("primary", "Zed", ["90000001"])
        self.person("secondary", "Ann Tan", ["91234567"])
        self.assertIn("1. Ann Home", self.run_cmd("contacts-sync-all", *SYNC))
        self.reply("ok")
        self.assertEqual((self.rc, len(self.log), self.names("secondary")), (0, 2, ["Ann Tan", "Zed"]))

    def test_two_new_contacts_with_one_phone_become_one_person(self):
        self.person("primary", "Ann Work", ["91234567"], ["a@work.example"])
        self.person("primary", "Ann Home", ["91234567"], ["a@home.example"])
        for _ in range(2):  # the second run adds to what the first one made
            self.run_cmd("contacts-sync-all", *SYNC)
            self.reply("ok")
        self.assertEqual(self.names("secondary"), ["Ann Work"])
        self.assertEqual(len(self.db["secondary"][0]["emailAddresses"]), 2)
        self.assertIn("Nothing to copy", self.run_cmd("contacts-sync-all", *SYNC))

    def test_one_that_google_refuses_is_named_and_the_rest_is_copied(self):
        for i in range(3):
            self.person("primary", f"Person{i}", [f"9000000{i}"])
        self.run_cmd("contacts-sync-all", *SYNC)
        self.break_on = {2: self.m.Fail("HTTP 400: bad")}
        out = self.reply("ok")
        self.assertEqual((self.rc, self.names("secondary")), (1, ["Person0", "Person2"]))
        self.assertIn("Person1", out)

    def test_google_out_of_reach_says_how_many_were_done(self):
        for i in range(3):
            self.person("primary", f"Person{i}", [f"9000000{i}"])
        self.run_cmd("contacts-sync-all", *SYNC)
        self.break_on = {2: self.m.Transient("HTTP 503")}
        out = self.reply("ok")
        self.assertEqual((self.rc, len(self.log)), (3, 2))
        self.assertIn("1 of 3", out)

    def test_a_long_copy_pauses_before_the_chat_command_is_stopped_and_goes_on_after_ok(self):
        for i in range(100):
            self.person("primary", f"Person{i}", [f"900000{i:02}"])
        self.run_cmd("contacts-sync-all", *SYNC)
        start, rounds, out = self.clock.at, 0, "?"
        while out.strip().endswith("?"):
            out, rounds = self.reply("ok"), rounds + 1
            self.assertLess(self.clock.at - start, 80)
            start = self.clock.at
        self.assertEqual((rounds, len(self.names("secondary")), len(self.log)), (2, 100, 100))
        self.assertTrue(out.startswith("Done"), out)

    def rounds(self):
        """The replies to ok, until no question is left."""
        outs = [self.run_cmd("contacts-sync-all", *SYNC)]
        while "OK to go" in outs[-1] and len(outs) < 9:
            outs.append(self.reply("ok"))
        return outs[1:]

    def test_going_on_does_exactly_the_approved_rest(self):
        for i in range(100):
            self.person("primary", f"Person{i}", [f"900000{i:02}"])
        self.person("primary", "Person5 home", ["90000005"])  # these match only once the first ones are saved
        self.person("primary", "Person6", ["98888888"])
        outs = self.rounds()
        self.assertEqual((len(outs), len(self.log)), (2, 100), outs)
        self.assertNotIn("changed since", "".join(outs))
        self.assertIn("Not copied: 2", outs[-1])

    def test_going_on_does_not_repeat_the_ones_google_refused(self):
        for i in range(150):
            self.person("primary", f"Person{i}", [f"90000{i:03}"])
        self.break_on = {n: self.m.Fail("HTTP 400: bad") for n in range(1, 71)}
        outs = self.rounds()
        self.assertEqual((len(outs), len(self.names("secondary"))), (3, 80), outs)


class OneOk(ContactsCase):
    def test_a_stale_code_writes_nothing(self):
        for cmd in (("contacts-sync", *SYNC), ("contacts-load", "--from", "primary", "--to", "secondary"),
                    ("contacts-delete", "--account", "primary")):
            with self.subTest(cmd[0]):
                self.db["primary"].clear()
                p = self.person("primary", "Ann Tan", ["91234567"])
                self.run_cmd(*cmd, "--query", "ann")
                p["etag"] = "changed"
                self.reply("ok")
                self.assertEqual(self.log, [])

    def test_an_ok_for_one_account_does_not_count_for_another(self):
        self.db["mum"] = []
        self.person("primary", "Ann Tan", ["91234567"])
        for cmd in (("contacts-sync", "--query", "ann"), ("contacts-load", "--query", "ann"), ("contacts-sync-all",)):
            with self.subTest(cmd[0]):
                self.run_cmd(cmd[0], *SYNC, *cmd[1:])
                code = re.search(r"--yes (\w+)", (self.tmp / "google_accounts/contacts.question").read_text()).group(1)
                self.run_cmd(cmd[0], "--from", "primary", "--to", "mum", *cmd[1:], "--yes", code)
                self.assertEqual(self.log, [])

    def test_ok_is_used_once(self):
        self.person("primary", "Ann Tan", ["91234567"])
        self.run_cmd("contacts-sync", *SYNC, "--query", "ann")
        self.reply("ok")
        self.reply("ok")
        self.assertEqual(len(self.log), 1)

    def test_no_and_unclear_answers_change_nothing(self):
        self.person("primary", "Ann Tan", ["91234567"])
        self.run_cmd("contacts-sync", *SYNC, "--query", "ann")
        self.assertIn("ok", self.reply("ok but not her email"))
        self.reply("no")
        self.reply("ok")
        self.assertEqual(self.log, [])


class SeveralPeople(ContactsCase):
    def setUp(self):
        super().setUp()
        for i, name in enumerate(("Ann", "Ben", "Cat")):
            self.person("primary", name, [f"9123456{i}"])

    def test_a_refused_one_does_not_hide_the_others(self):
        self.run_cmd("contacts-sync", *SYNC, "--query", "ann, ben and cat")
        self.break_on = {2: self.m.Fail("HTTP 400: failedPrecondition")}
        out = self.reply("ok")
        self.assertEqual((self.rc, self.names("secondary")), (1, ["Ann", "Cat"]))
        self.assertIn("Done: Ann", out)
        self.assertIn("Not finished for ben", out)

    def test_google_out_of_reach_says_who_is_done_and_who_is_not(self):
        self.run_cmd("contacts-delete", "--account", "primary", "--query", "ann, ben and cat")
        self.break_on = {2: self.m.Transient("HTTP 503")}
        out = self.reply("ok")
        self.assertEqual((self.rc, self.names("primary")), (3, ["Ben", "Cat"]))
        self.assertIn("deleted Ann", out)
        self.assertIn("Not finished: ben, cat", out)

    def test_a_name_with_and_is_one_person(self):
        self.person("primary", "Ann & Ben", ["98888888"])
        self.run_cmd("contacts-sync", *SYNC, "--query", "ann & ben")
        self.reply("ok")
        self.assertEqual(self.names("secondary"), ["Ann & Ben"])

    def test_the_offered_sync_reaches_a_name_with_and(self):
        self.person("primary", "John Tan", ["97777777"])
        self.person("primary", "Tan, Lim and Co", ["98888888"])
        self.run_cmd(*DELETE, "--query", "98888888")
        self.reply("ok")  # sync it first
        self.reply("ok")
        self.assertEqual(self.names("secondary"), ["Tan, Lim and Co"])

    def test_a_name_with_two_spaces_is_still_found(self):
        self.person("primary", "Dan  Lee", ["98888888"])
        self.run_cmd(*DELETE, "--query", "dan")
        self.reply("ok")
        self.reply("ok")
        self.assertEqual(self.names("secondary"), ["Dan  Lee"])

    def test_a_group_that_holds_a_name_with_and(self):
        self.person("primary", "John Tan", ["97777777"])
        self.person("primary", "Tan & Co", ["98888888"])
        self.run_cmd("contacts-sync", *SYNC, "--query", "tan & co", "--query", "ann")
        self.reply("ok")
        self.assertEqual(sorted(self.names("secondary")), ["Ann", "Tan & Co"])


class Delete(ContactsCase):
    def test_what_only_this_account_has_is_shown_before_the_ok(self):
        self.person("primary", "Ann Tan", ["61234567"], note="# Wife:\nTeacher\n# Son:\nTeacher",
                    organizations=[{"name": "ACME", "title": "CFO"}], birthdays=[{"date": {"day": 3, "month": 4}}])
        self.person("secondary", "Bob Tan", ["61234567"], note="# Wife:\nTeacher",
                    organizations=[{"name": "ACME"}], birthdays=[{"date": {"day": 9, "month": 9}}])
        out = self.run_cmd(*DELETE, "--query", "ann tan")
        self.assertNotIn("keeps everything", out)
        for lost in ("name: Ann Tan", "3/4", "CFO", "1 line"):
            self.assertIn(lost, out)
        self.assertEqual(self.log, [])

    def test_a_full_copy_is_called_one(self):
        more = dict(note="# Son:\nTeacher", organizations=[{"name": "ACME", "title": "CFO"}],
                    birthdays=[{"date": {"day": 3, "month": 4}}])
        self.person("primary", "[ACME] Ann Tan", ["61234567"], **more)
        self.person("secondary", "Ann Tan Wei", ["61234567"], **more)
        self.assertIn("keeps everything", self.run_cmd(*DELETE, "--query", "ann"))
        self.reply("ok")
        self.assertEqual(self.names("primary"), [])

    def test_refused_while_the_other_account_lacks_something(self):
        self.person("primary", "Ann", ["61234567"], ["ann@x.example"])
        self.assertIn("Not deleted", self.run_cmd(*DELETE, "--query", "ann"))
        self.person("secondary", "Ann", ["61234567"])
        self.assertIn("Not deleted", self.run_cmd(*DELETE, "--query", "ann"))
        self.reply("ok")  # shows the sync
        self.reply("ok")
        self.assertEqual([x[:2] for x in self.log], [("PATCH", "secondary")])

    def test_the_ok_no_longer_counts_when_the_copy_changed(self):
        self.person("primary", "Ann", ["61234567"], birthdays=[{"date": {"day": 3, "month": 4}}])
        twin = self.person("secondary", "Ann", ["61234567"], birthdays=[{"date": {"day": 3, "month": 4}}])
        self.run_cmd(*DELETE, "--query", "ann")
        twin["birthdays"] = [{"date": {"day": 9, "month": 9}}]
        self.reply("ok")
        self.assertEqual(self.log, [])


class Notes(ContactsCase):
    def test_merging_only_adds_and_only_once(self):
        old = "# Home:\n- call first\n# Work:\n- desk 4"
        new, changes = self.m.merge_notes(old, "# Work:\n- desk 4\n- back door\n# Pets:\n- a cat")
        self.assertEqual([x for x in old.splitlines() if x not in new.splitlines()], [])
        self.assertLess(new.index("back door"), new.index("Pets"))
        self.assertEqual(len(changes), 2)
        self.assertEqual(self.m.merge_notes(new, "# Work:\n- back door\n# Pets:\n- a cat"), (new, []))


class PublicProfile(ContactsCase):
    """Google lists the text of a person's public profile first, before the notes saved in the contact."""
    ABOUT = {"value": "# Work:\n- public words", "metadata": {"source": {"type": "PROFILE"}}}
    NOTE = "=====\n# Work:\n-  desk 4 \n- no: calls\n-----\n# Pets:\n- a cat"

    def people(self, account, method, path, data=None):
        """Google keeps the profile text whatever is written, and lists it first."""
        def listed(p):
            own = [{"metadata": {"source": {"type": "CONTACT"}}, **b} for b in p.get("biographies", [])]
            return {**p, "biographies": [self.ABOUT] + own}
        out = super().people(account, method, path, data)
        if "connections" in out:
            return {"connections": [listed(p) for p in out["connections"]]}
        return listed(out) if "resourceName" in out else out

    def notes(self, account):
        return [x["value"] for p in self.db[account] for x in p.get("biographies", [])]

    def go(self, *argv):
        seen = self.run_cmd(*argv)
        out = self.reply("ok")
        self.assertIn("Done", out)
        self.assertNotIn("public words", seen + out)
        return seen

    def test_a_sync_adds_to_the_notes_and_keeps_every_line(self):
        self.person("primary", "Ann Tan", ["91234567"], note="# Work:\n- back door")
        self.person("secondary", "Ann Tan", ["91234567"], note=self.NOTE)
        self.go("contacts-sync", *SYNC, "--query", "ann")
        self.assertEqual(self.notes("secondary"), [self.NOTE.replace("- no: calls\n", "- no: calls\n- back door\n")])

    def test_sync_all_adds_to_the_notes_and_keeps_every_line(self):
        self.person("primary", "Ann Tan", ["91234567"], note="# Home:\n- call first")
        self.person("secondary", "Ann Tan", ["91234567"], note=self.NOTE)
        self.go("contacts-sync-all", *SYNC)
        self.assertEqual(self.notes("secondary"), [self.NOTE + "\n-----\n# Home:\n- call first"])

    def test_a_new_contact_gets_the_notes_and_never_the_profile_text(self):
        self.person("primary", "Ann Tan", ["91234567"], note=self.NOTE)
        self.person("primary", "Ben Lim", ["98765432"])
        self.go("contacts-sync", *SYNC, "--query", "ann")
        self.go("contacts-sync", *SYNC, "--query", "ben")
        self.assertEqual(self.notes("secondary"), [self.NOTE])

    def test_a_contact_without_notes_gets_them_and_a_load_leaves_them_behind(self):
        self.person("primary", "Ann Tan", ["91234567"], note=self.NOTE)
        self.person("secondary", "Ann Tan", ["91234567"])
        self.go("contacts-sync", *SYNC, "--query", "ann")
        self.assertEqual(self.notes("secondary"), [self.NOTE])
        self.person("secondary", "Ben Lim", ["98765432"], note=self.NOTE)
        self.go("contacts-load", "--from", "secondary", "--to", "primary", "--query", "ben")
        self.assertEqual(self.notes("primary"), [self.NOTE])

    def test_only_the_notes_are_shown_and_counted(self):
        self.person("secondary", "Ann Tan", note=self.NOTE)
        self.person("secondary", "Ben Lim")
        for who, full, short in (("ann", "a cat", "notes 7 lines"), ("ben", "notes: none", "Ben Lim")):
            out = self.run_cmd("contacts-show", "--account", "secondary", "--query", who, "--notes")
            self.assertIn(full, out)
            self.assertNotIn("public words", out)
            self.assertTrue(self.run_cmd("contacts-find", "--account", "secondary", "--query", who).rstrip().endswith(short))

    def test_a_delete_does_not_take_the_profile_text_for_a_copy_of_the_notes(self):
        self.person("primary", "Ann Tan", ["61234567"], note="# Work:\n- public words")
        self.person("secondary", "Ann Tan", ["61234567"])
        self.assertIn("Not deleted", self.run_cmd(*DELETE, "--query", "ann"))


class AddNote(ContactsCase):
    NOTE = "=====\n# drinks:\n- koi\n-----\n# food:\n- crab\n- abacus seed\n- no: vege\n- no: ginseng\n-----\n# about:\nlikes  quiet \n"

    def setUp(self):
        super().setUp()
        self.p = self.person("secondary", "Ann Tan", ["91234567"], note=self.NOTE)

    def add(self, text):
        return self.run_cmd("contacts-note", "--account", "secondary", "--text", text)

    def note(self):
        return self.p["biographies"][0]["value"]

    def test_one_line_goes_in_the_right_place_and_the_rest_stays(self):
        for words, old, new in (("ann > Food > laksa", "- abacus seed\n", "- abacus seed\n- laksa\n"),
                                ("ann > food > no: durian", "- no: ginseng\n", "- no: ginseng\n- no: durian\n"),
                                ("ann > drinks > - tea > milk", "- koi\n", "- koi\n- tea > milk\n"),
                                ("ann > about > early bird", "quiet \n", "quiet \nearly bird\n")):
            with self.subTest(words):
                self.p["biographies"] = [{"value": self.NOTE}]
                self.log.clear()
                self.assertTrue(self.add(words).rstrip().endswith("OK to go ahead?"))
                self.assertEqual((self.log, self.note()), ([], self.NOTE))
                self.assertIn("Done", self.reply("ok"))
                self.assertEqual(self.note(), self.NOTE.replace(old, new))

    def test_nothing_to_add_or_not_clear_writes_nothing(self):
        for words, said in (("ann > food > CRAB", "already"), ("ann > food", "name > heading > item"),
                            ("ann > food > ", "name > heading > item"), ("bob > food > laksa", "No contact")):
            with self.subTest(words):
                self.assertIn(said, self.add(words))
                self.reply("ok")
                self.assertEqual(self.log, [])

    def test_it_lands_under_the_heading_asked_for_and_as_typed(self):
        for note, words, new in (
                ("# drinks:\n- koi\n# food\n- crab", "ann > drinks > tea", "# drinks:\n- koi\n- tea\n# food\n- crab"),
                ("# drinks:\n- koi\n# food: crab\n- rice", "ann > drinks > tea", "# drinks:\n- koi\n- tea\n# food: crab\n- rice"),
                ("# diet:\n- rice", "ann > diet > -5 kg", "# diet:\n- rice\n- -5 kg"),
                ("# diet:\n-5 kg", "ann > diet > tea", "# diet:\n-5 kg\ntea"),
                ("# food:\nlikes it hot\n- crab", "ann > food > laksa", "# food:\nlikes it hot\n- crab\n- laksa"),
                ("# about:\nquiet", "ann > about > # new:", "# about:\nquiet\n- # new:"),
                ("# about:\nquiet", "ann > about > -----", "# about:\nquiet")):
            with self.subTest(words, note=note):
                self.p["biographies"] = [{"value": note}]
                self.add(words)
                self.reply("ok")
                self.assertEqual(self.note(), new)

    def test_the_text_of_a_public_profile_is_never_taken_for_the_notes(self):
        self.p["biographies"] = [{"value": "# food:\n- profile", "metadata": {"source": {"type": "PROFILE"}}},
                                 {"value": "# food:\n- crab", "metadata": {"source": {"type": "CONTACT"}}}]
        self.assertNotIn("profile", self.add("ann > food > laksa"))
        self.assertIn("Done", self.reply("ok"))
        self.assertEqual(self.note(), "# food:\n- crab\n- laksa")

    def test_an_unknown_heading_and_two_people_are_asked_about(self):
        self.person("secondary", "Ann Lim", note="# food:\n- rice")
        self.assertIn("2. Ann Tan", self.add("ann > snacks > laksa"))
        self.assertIn("2. food", self.reply("2"))
        self.assertIn("+ - laksa", self.reply("2"))
        self.reply("ok")
        self.assertIn("- abacus seed\n- laksa\n", self.note())

    def test_notes_changed_after_the_preview_are_not_overwritten(self):
        self.add("ann > food > laksa")
        self.p.update(etag="new", biographies=[{"value": self.NOTE + "more"}])
        self.reply("ok")
        self.assertEqual(self.log, [])


class SignIn(ContactsCase):
    def test_the_account_whose_sign_in_expired_is_named(self):
        self.m = load_py("apps/hermes-google.py")

        def token(name):
            if name == "secondary":
                raise self.m.Fail("EXPIRED")
            return "t"
        self.m.access_token = token
        self.m._http = lambda *a, **k: {"connections": [{"resourceName": "people/1", "names": [{"displayName": "Ann"}]}]}
        for cmd in (("contacts-sync", *SYNC), DELETE, ("contacts-find", "--account", "primary", "--account", "secondary")):
            with self.subTest(cmd[0]):
                out = self.run_cmd(*cmd, "--query", "ann").splitlines()[-1]
                self.assertEqual(self.rc, 2)
                self.assertIn("for secondary has expired", out)


class Birthdays(ContactsCase):
    def test_nobody_is_listed_before_they_were_born(self):
        self.person("primary", "Kid", birthdays=[{"date": {"day": 3, "month": 3, "year": 2000}}])
        self.assertNotIn("Kid", self.run_cmd("contacts-birthdays", "--account", "primary", "--year", "1985"))
        self.assertIn("Kid (0)", self.run_cmd("contacts-birthdays", "--account", "primary", "--year", "2000"))

    def test_29_february(self):
        day = datetime.date
        for start, want in ((day(2027, 2, 28), day(2027, 2, 28)), (day(2027, 3, 1), day(2028, 2, 29)),
                            (day(2028, 2, 29), day(2028, 2, 29))):
            self.assertEqual(self.m._next_birthday({"day": 29, "month": 2}, start), want)


class ChatCommand(ContactsCase):
    def plugin(self):
        ns = {}
        exec(self.m.PLUGIN_PY.replace("__TOOL__", "'/x'", 1).replace("__USAGE__", "'help'", 1), ns)
        return ns

    def test_the_account_question_can_be_answered(self):
        route = self.plugin()["_route"]
        for words in ("primary", "secondary", "from primary", "ok", "no tag", "2"):
            self.assertEqual(route(words), ("run", ["contacts-reply", "--text", words]))
        self.assertEqual(route("nonsense")[0], "reply")
        for words in ("primary", "from primary"):
            with self.subTest(words):
                self.person("primary", "Ann", ["61234567"])
                self.person("secondary", "Ann", ["61234567"])
                self.run_cmd(*route("delete ann")[1])
                self.assertIn("Delete from primary", self.run_cmd(*route(words)[1]))
                self.db["primary"].clear()
                self.db["secondary"].clear()

    def chat(self, words, answers):
        """The reply to /gc <words> with the tool run in-process and the owner's answers to its prompt."""
        ns, asked = self.plugin(), []

        def ask(question, choices):
            asked.append(question)
            answer = answers.pop(0)
            return answer() if callable(answer) else answer

        async def run(args):
            return self.run_cmd(*args).replace("\x1e", "").strip(), True
        ns["register"](mock.Mock(ask_choice=ask))
        ns["_run"] = run
        return asyncio.run(ns["_contacts"](words)), asked

    def test_a_preview_asks_for_the_ok_itself(self):
        self.person("secondary", "Ann", note="# food:\n- rice")
        reply, asked = self.chat("notes ann > food > laksa", ["no"])
        self.assertEqual((len(asked), self.log), (1, []), reply)
        reply, _ = self.chat("notes ann > food > laksa", [None])  # no answer, or another message
        self.assertIn("/gc ok", reply)
        self.assertEqual(self.log, [])
        reply, asked = self.chat("notes ann > food > laksa", ["ok"])
        self.assertIn("+ - laksa", asked[0])
        self.assertTrue(reply.startswith("Done"), reply)
        self.assertEqual(len(self.log), 1)

    def test_an_ok_never_reaches_a_preview_from_another_chat(self):
        self.person("secondary", "Ann", note="# food:\n- rice")

        def other():
            self.clock.at += 1
            self.run_cmd("contacts-delete", "--account", "secondary", "--query", "ann")
            return "ok"
        reply, _ = self.chat("notes ann > food > laksa", [other])
        self.assertIn("replaced", reply)
        self.assertEqual(self.log, [])

    def test_a_preview_answered_with_gc_ok_while_it_asks_is_not_shown_again(self):
        self.person("secondary", "Ann", note="# food:\n- rice")

        def typed():
            self.reply("ok")  # /gc ok beside the open prompt, which then runs out
        reply, _ = self.chat("notes ann > food > laksa", [typed])
        self.assertIn("answered", reply)
        self.assertNotIn("Nothing has changed yet", reply)
        self.assertEqual(len(self.log), 1)

    def test_notes_without_an_item_only_shows_them(self):
        self.assertEqual(self.plugin()["_route"]("notes ann")[1][0], "contacts-show")

    def test_an_ok_that_was_cut_off_does_not_say_try_again(self):
        ns = self.plugin()
        with mock.patch("asyncio.create_subprocess_exec", mock.AsyncMock()) as run:
            run.return_value.communicate.side_effect = asyncio.TimeoutError
            run.return_value.kill = mock.Mock()
            self.assertNotIn("try again", asyncio.run(ns["_contacts"]("ok")))
            self.assertIn("try again", asyncio.run(ns["_contacts"]("show ann")))


if __name__ == "__main__":
    unittest.main()
