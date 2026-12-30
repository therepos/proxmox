#!/usr/bin/env python3
# Purpose: hermes-github: disconnect, git and gh setup, and the saved token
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
        self.gh.app_jwt = lambda: "jwt"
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
        self.gh._write_private(self.gh.KEY, "key")
        self.gh._write_private(self.gh.CONF, json.dumps({"app_id": 7, "app_slug": "me-hermes", **more}))

    def out(self, fn, *args):
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            fn(*args)
        return buf.getvalue()

    def cache(self, minutes, iid=1):
        self.gh._write_private(self.gh.CACHE, json.dumps(
            {"token": "old", "exp": time.time() + minutes * 60, "installation_id": iid}))

    def fresh(self, iid, token="new"):
        self.answers[f"POST /app/installations/{iid}/access_tokens"] = {
            "token": token, "expires_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() + 3600))}


class Disconnect(GitHub):
    def files(self):
        return [p.name for p in (self.gh.KEY, self.gh.CONF, self.gh.CACHE) if p.exists()]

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
        self.gh.CONF.write_text("{")
        self.assertEqual(self.out(self.gh.cmd_disconnect), "\nSTILL_INSTALLED\n")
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


class Token(GitHub):
    def test_a_saved_token_is_used_until_its_last_minutes(self):
        self.connect(installation_id=1)
        self.cache(10)
        self.assertEqual((self.gh.token(), self.calls), ("old", []))
        self.cache(4)
        self.fresh(1)
        self.assertEqual(self.gh.token(), "new")

    def test_a_token_of_a_removed_installation_is_not_used(self):
        self.connect(installation_id=1)
        self.cache(50)
        self.answers = {"GET /app/installations": [{"id": 2}]}
        self.gh.installation_id("jwt", refresh=True)
        self.fresh(2)
        self.assertEqual(self.gh.token(), "new")
        self.calls.clear()
        self.assertEqual((self.gh.token(), self.calls), ("new", []))

    def test_a_reinstalled_app_is_found_again(self):
        self.connect(installation_id=1)
        self.fresh(2)
        self.answers.update({"POST /app/installations/1/access_tokens": http_error(404),
                             "GET /app/installations": [{"id": 2}]})
        self.assertEqual(self.gh.token(), "new")
        self.assertEqual(self.gh.conf()["installation_id"], 2)

    def test_summer_time_does_not_shorten_the_token(self):
        self.connect(installation_id=1)
        self.addCleanup(time.tzset)
        for zone in ("Asia/Singapore", "Europe/London", "America/New_York"):
            with self.subTest(zone), mock.patch.dict(os.environ, {"TZ": zone}):
                time.tzset()
                self.gh.CACHE.unlink(missing_ok=True)
                self.answers["POST /app/installations/1/access_tokens"] = {
                    "token": "t", "expires_at": "2026-07-01T12:00:00Z"}
                self.gh.token()
                self.assertEqual(json.loads(self.gh.CACHE.read_text())["exp"], 1782907200)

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
