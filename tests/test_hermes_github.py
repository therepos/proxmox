#!/usr/bin/env python3
# Purpose: hermes-github: several accounts with one on, disconnect, git and gh setup, and the saved token
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_hermes_github.py
# =============================================================================

import contextlib
import io
import json
import os
import subprocess
import sys
import tarfile
import threading
import time
import unittest
import urllib.error
from unittest import mock

from harness import ROOT, TempCase, load_py


def http_error(code):
    return urllib.error.HTTPError("https://api.github.com", code, "x", {}, io.BytesIO(b"{}"))


class GitHub(TempCase):
    def setUp(self):
        super().setUp()
        env = {"HERMES_SECRETS": str(self.tmp / "secrets"), "HERMES_BIN": str(self.tmp / "bin")}
        with mock.patch.dict(os.environ, env):
            self.gh = load_py("apps/hermes-github.py")
        self.gh.app_jwt = lambda a: "jwt"
        self.first = self.gh.Account("github_app")
        self.calls, self.answers = [], {}
        self.gh.api = self.api
        self.git = []
        self.gh._git = lambda *a: self.git.append(a)

    def api(self, method, path, auth=None, body=None):
        self.calls.append(f"{method} {path}")
        got = self.answers[f"{method} {path}"]
        got = got.pop(0) if isinstance(got, list) and got and isinstance(got[0], (Exception, tuple)) else got
        if isinstance(got, Exception):
            raise got
        return got[0] if isinstance(got, tuple) else got

    def connect(self, **more):
        """The first account, saved as versions with one account did."""
        self.gh._write_private(self.first.key, "key")
        self.gh._write_private(self.first.conf_file, json.dumps({"app_id": 7, "app_slug": "me-hermes", **more}))

    def add(self, slug="me-hermes-02", iid=2, added=1):
        """Another account, made by the helper itself and installed."""
        self.answers["POST /app-manifests/code/conversions"] = {"id": 8, "slug": slug, "pem": "key2", "owner": {"login": "me"}}
        self.out(self.gh.cmd_manifest, "code")
        a = self.gh.find(slug)
        a.save(installation_id=iid, added=added, bot_id=40 + added)
        return a

    def rows(self):
        return self.out(self.gh.cmd_accounts).splitlines()

    def out(self, fn, *args):
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            fn(*args)
        return buf.getvalue()

    def cache(self, minutes, iid=1):
        self.gh._write_private(self.first.cache, json.dumps(
            {"token": "old", "exp": time.time() + minutes * 60, "installation_id": iid}))

    def fresh(self, iid, token="new"):
        self.answers[f"POST /app/installations/{iid}/access_tokens"] = {
            "token": token, "expires_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() + 3600))}


class Disconnect(GitHub):
    def files(self):
        return [p.name for p in (self.first.key, self.first.conf_file, self.first.cache) if p.exists()]

    def test_uninstalls_the_app_and_deletes_the_key(self):
        self.connect()
        self.cache(50)
        self.answers = {"GET /app/installations": [{"id": 5}], "DELETE /app/installations/5": {}}
        self.assertEqual(self.out(self.gh.cmd_disconnect), "me-hermes\n")
        self.assertIn("DELETE /app/installations/5", self.calls)
        self.assertEqual(self.files(), [])

    def test_github_down_still_deletes_the_key_and_says_so(self):
        self.connect()
        self.answers = {"GET /app/installations": urllib.error.URLError("down")}
        self.assertEqual(self.out(self.gh.cmd_disconnect), "me-hermes\nSTILL_INSTALLED\n")
        self.assertEqual(self.files(), [])

    def test_a_damaged_settings_file_still_deletes_the_key(self):
        self.connect()
        self.first.conf_file.write_text("{")
        self.assertEqual(self.out(self.gh.cmd_disconnect), "unnamed\nSTILL_INSTALLED\n")
        self.assertEqual(self.files(), [])

    def test_an_app_deleted_on_github_is_simply_gone(self):
        self.connect()
        self.answers = {"GET /app/installations": http_error(404)}
        self.assertEqual(self.out(self.gh.cmd_disconnect), "me-hermes\n")

    def test_nothing_connected_is_no_error(self):
        self.assertEqual(self.out(self.gh.cmd_disconnect), "\n")
        self.assertEqual(self.calls, [])

    def test_the_command_as_the_menu_runs_it(self):
        wrapper = self.write("bin/gh", "#!/bin/sh\nexec hermes-github\n")
        r = subprocess.run([sys.executable, "-B", str(ROOT / "apps/hermes-github.py"), "disconnect"], text=True,
                           capture_output=True, env={**os.environ, "HOME": str(self.tmp / "home"),
                                                     "GIT_CONFIG_GLOBAL": str(self.tmp / "gitconfig"),
                                                     "HERMES_SECRETS": str(self.tmp / "none"),
                                                     "HERMES_BIN": str(self.tmp / "bin")})
        self.assertEqual((r.returncode, r.stdout), (0, "\n"), r.stderr)
        self.assertFalse(wrapper.exists())


class Setup(GitHub):
    def test_setup_git_commits_as_the_app(self):
        self.connect()
        self.answers = {"GET /users/me-hermes%5Bbot%5D": {"id": 42}}
        self.assertEqual(self.out(self.gh.cmd_setup_git), "me-hermes[bot]\n")
        self.assertIn(("user.email", "42+me-hermes[bot]@users.noreply.github.com"), self.git)
        self.assertIn(("credential.https://github.com.helper", f"!{self.gh.SELF}"), self.git)

    def test_a_failed_reinstall_keeps_the_gh_that_is_there(self):
        real = self.write("bin/gh-real", "old", 0o755)
        self.answers = {"GET /repos/cli/cli/releases/latest": {"tag_name": "v9"}}
        for got in (urllib.error.URLError("down"), io.BytesIO(b"not an archive")):
            effect = {"side_effect": got} if isinstance(got, Exception) else {"return_value": got}
            with mock.patch.object(self.gh.urllib.request, "urlopen", **effect), \
                    self.assertRaises((OSError, tarfile.TarError)):
                self.out(self.gh.cmd_install_gh, True)
            self.assertEqual(real.read_text(), "old")

    def test_install_gh_puts_the_token_wrapper_in_front(self):
        tar = io.BytesIO()
        with tarfile.open(fileobj=tar, mode="w:gz") as t:
            data = b"#!/bin/sh\necho \"gh version 9 $GH_TOKEN $*\"\n"
            info = tarfile.TarInfo("gh_9_linux_amd64/bin/gh")
            info.size = len(data)
            t.addfile(info, io.BytesIO(data))
        self.answers = {"GET /repos/cli/cli/releases/latest": {"tag_name": "v9"}}
        with mock.patch.object(self.gh.urllib.request, "urlopen", return_value=io.BytesIO(tar.getvalue())):
            self.assertIn("gh version 9", self.out(self.gh.cmd_install_gh))
        self.write("bin/hermes-github", "#!/bin/sh\necho tok\n", 0o755)
        r = subprocess.run([str(self.tmp / "bin/gh"), "pr", "list"], text=True, capture_output=True)
        self.assertEqual(r.stdout, "gh version 9 tok pr list\n")


class Accounts(GitHub):
    def identity(self):
        return [a[1] for a in self.git if a[0] in ("user.name", "user.email")][-2:]

    def test_an_account_from_before_is_first_and_on(self):
        self.connect(installation_id=1, owner="me")
        self.assertEqual(self.rows(), ["me-hermes on ready me"])
        self.add()
        self.assertEqual(self.rows(), ["me-hermes on ready me", "me-hermes-02 off ready me"])
        self.assertEqual(self.git, [])

    def test_an_app_that_reaches_no_repos_yet_is_marked(self):
        self.connect(installation_id=1)
        self.add(iid=None)
        self.assertEqual(self.rows()[1], "me-hermes-02 off empty me")

    def test_the_others_are_listed_oldest_first(self):
        self.add("me-b", added=1)
        self.add("me-a", added=2)
        self.assertEqual([r.split()[0] for r in self.rows()], ["me-b", "me-a"])

    def test_a_switch_changes_the_token_and_the_name_on_commits(self):
        self.connect(installation_id=1, bot_id=41)
        self.cache(50)
        self.add(added=2)
        self.fresh(2, "second")
        self.answers["GET /app/installations"] = [{"id": 2}]
        self.assertEqual(self.gh.token(self.gh.active()), "old")
        self.assertEqual(self.out(self.gh.cmd_use, "me-hermes-02"), "me-hermes-02[bot]\n")
        self.assertEqual(self.gh.token(self.gh.active()), "second")
        self.assertEqual(self.identity(), ["me-hermes-02[bot]", "42+me-hermes-02[bot]@users.noreply.github.com"])
        self.answers["GET /app/installations"] = [{"id": 1}]
        self.out(self.gh.cmd_use, "me-hermes")
        self.assertEqual(self.gh.token(self.gh.active()), "old")
        self.assertEqual(self.identity(), ["me-hermes[bot]", "41+me-hermes[bot]@users.noreply.github.com"])

    def test_a_switch_that_fails_changes_nothing(self):
        self.connect(installation_id=1)
        self.add()
        for answer, error in (([], SystemExit), (http_error(401), urllib.error.HTTPError),
                              (urllib.error.URLError("down"), urllib.error.URLError)):
            self.answers["GET /app/installations"] = answer
            with self.subTest(answer), self.assertRaises(error):
                self.gh.cmd_use("me-hermes-02")
            self.assertEqual((self.gh.active().slug, self.git), ("me-hermes", []))

    def test_a_refused_code_changes_nothing(self):
        self.connect(installation_id=1)
        before = sorted(p.name for p in self.gh.SECRETS.iterdir())
        self.answers["POST /app-manifests/bad/conversions"] = http_error(404)
        with self.assertRaises(SystemExit):
            self.gh.cmd_manifest("bad")
        self.assertEqual(sorted(p.name for p in self.gh.SECRETS.iterdir()), before)

    def test_an_app_made_again_under_its_old_name_replaces_it(self):
        self.connect(installation_id=1)
        self.cache(50)
        self.add("me-hermes", iid=3)
        self.assertEqual(self.rows(), ["me-hermes on ready me"])
        self.assertEqual((self.first.key.read_text(), self.first.cache.exists()), ("key2", False))

    def test_removing_the_one_that_is_on_turns_another_on(self):
        self.connect(installation_id=1, bot_id=41)
        empty = self.add("me-empty", iid=None, added=1)
        self.add(added=2)
        self.answers.update({"GET /app/installations": [{"id": 1}], "DELETE /app/installations/1": {}})
        self.assertEqual(self.out(self.gh.cmd_disconnect), "me-hermes\nNOW me-hermes-02\n")
        self.assertEqual(self.rows(), ["me-empty off empty me", "me-hermes-02 on ready me"])
        self.assertEqual(self.identity()[0], "me-hermes-02[bot]")
        self.assertTrue(empty.key.exists())

    def test_removing_another_leaves_the_one_that_is_on(self):
        self.connect(installation_id=1)
        second = self.add()
        self.answers.update({"GET /app/installations": [{"id": 2}], "DELETE /app/installations/2": {}})
        self.assertEqual(self.out(self.gh.cmd_disconnect, "me-hermes-02"), "me-hermes-02\n")
        self.assertEqual((self.rows(), self.git), (["me-hermes on ready -"], []))
        self.assertFalse(second.key.exists())

    def test_removing_the_last_one_takes_the_git_setup_away(self):
        self.add()
        self.answers.update({"GET /app/installations": [{"id": 2}], "DELETE /app/installations/2": {}})
        self.out(self.gh.cmd_disconnect)
        self.assertIn(("--unset-all", "user.name"), self.git)
        self.assertEqual(list(self.gh.SECRETS.iterdir()), [])

    def test_the_next_name_is_one_that_is_free(self):
        self.connect()
        self.answers.update({"GET /users/me-hermes-02%5Bbot%5D": {"id": 1}, "GET /users/me-hermes-03%5Bbot%5D": http_error(404)})
        self.assertEqual(self.out(self.gh.cmd_new_name, "me"), "me-hermes-03\n")
        self.answers["GET /users/new-hermes%5Bbot%5D"] = urllib.error.URLError("down")
        self.assertEqual(self.out(self.gh.cmd_new_name, "new"), "new-hermes\n")

    def test_no_account_says_so(self):
        self.assertEqual(self.out(self.gh.cmd_status), "NO_APP: no GitHub App connected\n")
        with self.assertRaises(SystemExit):
            self.gh.find()


class Token(GitHub):
    def token(self):
        return self.gh.token(self.gh.active())

    def test_a_saved_token_is_used_until_its_last_minutes(self):
        self.connect(installation_id=1)
        self.cache(10)
        self.assertEqual((self.token(), self.calls), ("old", []))
        self.cache(4)
        self.fresh(1)
        self.assertEqual(self.token(), "new")

    def test_a_token_of_a_removed_installation_is_not_used(self):
        self.connect(installation_id=1)
        self.cache(50)
        self.answers = {"GET /app/installations": [{"id": 2}]}
        self.gh.installation_id(self.gh.active(), "jwt", refresh=True)
        self.fresh(2)
        self.assertEqual(self.token(), "new")
        self.calls.clear()
        self.assertEqual((self.token(), self.calls), ("new", []))

    def test_a_reinstalled_app_is_found_again(self):
        self.connect(installation_id=1)
        self.fresh(2)
        self.answers.update({"POST /app/installations/1/access_tokens": http_error(404),
                             "GET /app/installations": [{"id": 2}]})
        self.assertEqual(self.token(), "new")
        self.assertEqual(self.first.conf()["installation_id"], 2)

    def test_summer_time_does_not_shorten_the_token(self):
        self.connect(installation_id=1)
        self.addCleanup(time.tzset)
        for zone in ("Asia/Singapore", "Europe/London", "America/New_York"):
            with self.subTest(zone), mock.patch.dict(os.environ, {"TZ": zone}):
                time.tzset()
                self.first.cache.unlink(missing_ok=True)
                self.answers["POST /app/installations/1/access_tokens"] = {
                    "token": "t", "expires_at": "2026-07-01T12:00:00Z"}
                self.token()
                self.assertEqual(json.loads(self.first.cache.read_text())["exp"], 1782907200)

    def test_calls_at_the_same_moment_do_not_break_each_other(self):
        path, problems = self.gh.SECRETS / "x.json", []

        def write():
            try:
                for _ in range(200):
                    self.gh._write_private(path, "{}")
            except OSError as e:
                problems.append(e)

        threads = [threading.Thread(target=write) for _ in range(4)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        self.assertEqual(problems, [])
        self.assertEqual([p.name for p in self.gh.SECRETS.iterdir()], ["x.json"])
        self.assertEqual((path.stat().st_mode & 0o777, self.gh.SECRETS.stat().st_mode & 0o777), (0o600, 0o700))


if __name__ == "__main__":
    unittest.main()
