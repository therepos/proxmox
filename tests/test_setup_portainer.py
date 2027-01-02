#!/usr/bin/env python3
# Purpose: setup-portainer.sh: data is never lost, a failed update goes back, and results are reported as they are
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_setup_portainer.py
# =============================================================================

import json
import threading
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer

from harness import Script, TempCase

P = Script("apps/setup-portainer.sh")
VARS = [v for v in ("IMAGE", "NAME", "PORT_HTTPS", "HOST_BIND", "DATA_DIR", "OLD_VOLUME", "PORTAINER_URL", "GH_REPO_DEFAULT",
                    "GH_BRANCH", "CONF_DIR", "STATE_DIR", "OLD_SELF", "PAT_OK", "BEFORE", "WENT_BACK") if f"\n{v}=" in P.text]
CLOSED = "http://127.0.0.1:9"        # nothing listens there

# A small docker: containers are files c/<name> (running, stopped), the volume is the folder in $VOL
DOCKER = r"""
c="${D:?}/c"; mkdir -p "$c"
case "$1 $2" in
  "ps -a") ls "$c" ;;
  "ps -q") [[ ! -f "$D/project" || "$*" != *"compose.project=$(cat "$D/project")" ]] || echo 0123abcd ;;
  "volume inspect") [[ -d "$VOL" ]] || exit 1; echo "$VOL" ;;
  "volume rm") mv "$VOL" "$VOL.removed" ;;
  "container inspect") [[ -f "$c/$3" ]] ;;
  "image inspect") [[ -f "$D/image" ]] ;;
  "inspect "*) cat "$D/state" 2>/dev/null || echo "running 0" ;;
  "rename "*) mv "$c/$2" "$c/$3" ;;
  "stop "*) [[ -f "$c/$2" ]] && echo stopped > "$c/$2" ;;
  "start "*|"restart "*) [[ -f "$c/$2" ]] && echo running > "$c/$2" ;;
  "rm "*) shift 2; mkdir -p "$D/gone"; for n in "$@"; do [[ ! -f "$c/$n" ]] || mv -f "$c/$n" "$D/gone/$n"; done ;;
  "pull "*) [[ ! -f "$D/offline" ]] ;;
  "run --rm") cat "$D/helper" 2>/dev/null; [[ -f "$D/helper" ]] || { echo "toomanyrequests: rate limit" >&2; exit 125; } ;;
  "run -d") if [[ -f "$D/norun" ]]; then echo "docker: rate limit" >&2; exit 125; fi
            echo running-new > "$c/portainer"
            [[ ! -f "$D/converts" ]] || echo new-schema > "$(cat "$D/converts")" ;;
esac
"""


class Fake(BaseHTTPRequestHandler):
    """Portainer and GitHub: answers from server.answers, {"GET /path": (code, body) or a list used up one by one}."""

    def reply(self):
        self.rfile.read(int(self.headers.get("Content-Length") or 0))
        key = f"{self.command} {self.path.split('?')[0]}"
        self.server.seen.append(key)
        code, body = 404, {}
        if key in self.server.answers:
            a = self.server.answers[key]
            code, body = (a.pop(0) if len(a) > 1 else a[0]) if isinstance(a, list) else a
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    do_GET = do_POST = do_PUT = do_DELETE = reply

    def log_message(self, *a):
        pass


class Case(TempCase):
    def setUp(self):
        super().setUp()
        self.data, self.vol, self.d = self.tmp / "apps/portainer", self.tmp / "volume", self.tmp / "docker"
        self.d.mkdir()
        (self.tmp / "apps").mkdir()

    def serve(self, answers):
        srv = HTTPServer(("127.0.0.1", 0), Fake)
        srv.answers, srv.seen = answers, []
        threading.Thread(target=srv.serve_forever, kwargs={"poll_interval": 0.02}, daemon=True).start()
        self.addCleanup(srv.server_close)
        self.addCleanup(srv.shutdown)
        self.url = f"http://127.0.0.1:{srv.server_port}"
        return srv

    def go(self, code, env=None, **kw):
        stubs = {"docker": DOCKER, "stat": "echo 0", "systemd-detect-virt": "exit 1", "hostname": "echo host",
                 "findmnt": "echo /mnt", "wget": "exit 4", "systemctl": ""}
        full = {"D": str(self.d), "VOL": str(self.vol), "PORTAINER_DATA": str(self.data), "HOST_BIND": str(self.tmp / "apps"),
                "CONF_DIR": str(self.tmp / "conf"), "STATE_DIR": str(self.tmp / "state"), "OLD_SELF": str(self.tmp / "self"),
                "PORTAINER_URL": getattr(self, "url", CLOSED), "GH_API": getattr(self, "url", CLOSED), "GH_REPO": "me/docker",
                **(env or {})}
        return P.run('TOKEN_OK=""\n' + code, vars=VARS, stubs=stubs, env=full, **kw)

    def container(self, name="portainer", state="running"):
        return self.write(f"docker/c/{name}", state + "\n")

    def state(self, name="portainer"):
        f = self.d / "c" / name
        return f.read_text().strip() if f.exists() else None


# engine wait-up answered by the test (DOWN: no answer), everything else by the real engine
UP = 'eval "real_$(declare -f engine)"; engine(){ if [[ "$1" == wait-up ]]; then [[ -z "${DOWN:-}" ]]; else real_engine "$@"; fi; }\n'
TTY = 'have_tty(){ return 0; }; ask(){ echo admin; }; busy(){ :; }\n'


class Uninstall(Case):
    def test_data_still_in_the_volume_is_kept(self):
        self.container()
        self.write("volume/portainer.db", "users")
        r = self.go("do_uninstall", {"CONFIRM": "yes"})
        self.assertEqual(r.rc, 0, r)
        self.assertEqual((self.vol / "portainer.db").read_text(), "users")
        self.assertIsNone(self.state())
        self.assertIn("portainer_data", r.out)

    def test_moved_data_is_kept_and_the_old_copy_goes(self):
        self.container()
        self.write("volume/portainer.db", "old")
        self.write("apps/portainer/portainer.db", "users")
        r = self.go("do_uninstall", {"CONFIRM": "yes"})
        self.assertEqual(r.rc, 0, r)
        self.assertEqual((self.data / "portainer.db").read_text(), "users")
        self.assertFalse(self.vol.exists())
        self.assertIn(str(self.data), r.out)

    def test_needs_a_yes_without_a_terminal(self):
        self.container()
        self.assertNotEqual(self.go("do_uninstall").rc, 0)
        self.assertEqual(self.state(), "running")


class WhereTheDataIs(Case):
    def mount(self):
        return self.go("data_mount").out

    def test_places(self):
        self.assertEqual(self.mount(), str(self.data))
        self.write("volume/portainer.edb")
        self.assertEqual(self.mount(), "portainer_data")
        self.write("apps/portainer/portainer.db")
        self.assertEqual(self.mount(), str(self.data))


class Update(Case):
    def setUp(self):
        super().setUp()
        self.container()
        self.write("apps/portainer/portainer.db", "old-schema")

    def test_replaces_the_container(self):
        r = self.go(UP + "do_update")
        self.assertEqual(r.rc, 0, r)
        self.assertEqual(self.state(), "running-new")
        self.assertEqual([p.name for p in (self.d / "c").iterdir()], ["portainer"])
        self.assertEqual([p.name for p in self.data.iterdir()], ["portainer.db"])

    def test_goes_back_when_the_new_one_cannot_start(self):
        self.write("docker/norun")
        r = self.go(UP + "do_update")
        self.assertNotEqual(r.rc, 0, r)
        self.assertEqual(self.state(), "running")
        self.assertIn("docker update --restart=always portainer", r.calls)

    def test_goes_back_with_its_database_when_the_new_one_crashes(self):
        self.write("docker/converts", str(self.data / "portainer.db"))
        self.write("docker/state", "restarting 5\n")
        r = self.go("DOWN=1\n" + UP + "do_update")
        self.assertNotEqual(r.rc, 0, r)
        self.assertEqual(self.state(), "running")
        self.assertEqual((self.data / "portainer.db").read_text(), "old-schema")

    def test_never_stops_one_that_is_still_converting(self):
        self.write("docker/converts", str(self.data / "portainer.db"))
        r = self.go("DOWN=1\n" + UP + "do_update")
        self.assertNotEqual(r.rc, 0, r)
        self.assertEqual(self.state(), "running-new")
        self.assertEqual((self.data / "portainer.db").read_text(), "new-schema\n")
        self.assertIn("runs but does not answer yet", r.err)

    def test_run_options(self):
        run = next(c for c in self.go(UP + "do_update").calls if c.startswith("docker run"))
        self.assertNotIn("--pull=always", run)          # a second try at the registry could fail after the old one is gone
        self.assertNotIn("--security-opt", run)
        r = self.go(UP + "systemd-detect-virt(){ echo lxc; }\ndo_update")
        run = next(c for c in r.calls if c.startswith("docker run"))
        self.assertIn("--security-opt apparmor=unconfined", run)
        self.assertNotIn("seccomp", run)


class MoveOutOfTheVolume(Case):
    def setUp(self):
        super().setUp()
        self.container()
        self.write("volume/portainer.db", "users")
        self.write("volume/compose/1/x.yml", "a: 1")

    def moved(self):
        return (self.data / "portainer.db").exists() and (self.data / "compose/1/x.yml").exists()

    def last_run(self, r):
        return [c for c in r.calls if c.startswith("docker run")][-1]

    def test_moves_and_keeps_the_volume(self):
        r = self.go(UP + "do_update")
        self.assertEqual(r.rc, 0, r)
        self.assertTrue(self.moved())
        self.assertTrue((self.vol / "portainer.db").exists())

    def test_a_token_that_was_already_bad_does_not_undo_it(self):
        self.serve({"GET /api/users/me": (401, {})})
        r = self.go(UP + "do_update", {"PORTAINER_TOKEN": "stale"})
        self.assertEqual(r.rc, 0, r)
        self.assertTrue(self.moved())

    def test_a_token_that_stops_working_undoes_it(self):
        self.serve({"GET /api/users/me": [(200, {}), (401, {})]})
        r = self.go(UP + "do_update", {"PORTAINER_TOKEN": "good"})
        self.assertNotEqual(r.rc, 0, r)
        self.assertFalse(self.moved())
        self.assertIn("-v portainer_data:/data", self.last_run(r))

    def test_failed_start_leaves_the_old_container_on_the_volume(self):
        self.write("docker/norun")
        r = self.go(UP + "do_update")
        self.assertNotEqual(r.rc, 0, r)
        self.assertEqual(self.state(), "running")
        self.assertEqual((self.vol / "portainer.db").read_text(), "users")
        self.assertFalse(self.data.exists())

    def test_one_that_does_not_answer_gives_way_to_the_old_container(self):
        r = self.go("DOWN=1\n" + UP + "do_update")
        self.assertNotEqual(r.rc, 0, r)
        self.assertEqual(self.state(), "running")
        self.assertEqual([p.name for p in (self.d / "c").iterdir()], ["portainer"])
        self.assertEqual((self.vol / "portainer.db").read_text(), "users")
        self.assertFalse(self.data.exists())

    def test_copy_mismatch_keeps_the_volume(self):
        r = self.go(UP + 'tree_sum(){ echo "$1"; }\ndo_update')
        self.assertNotEqual(r.rc, 0, r)
        self.assertFalse(self.data.exists())
        self.assertIn("-v portainer_data:/data", self.last_run(r))

    def test_refuses_a_folder_that_is_not_empty_before_stopping_anything(self):
        self.write("apps/portainer/other", "x")
        r = self.go(UP + "do_update")
        self.assertNotEqual(r.rc, 0, r)
        self.assertEqual(self.state(), "running")


class ResetPassword(Case):
    CHOOSE = r"""
yesno(){ return 0; }; banner(){ :; }; first=1
menu(){ if (( first )); then CHOICE="Reset Portainer admin password"; first=0; else CHOICE=Back; fi; }
menu_settings"""

    def setUp(self):
        super().setUp()
        self.container()
        self.write("apps/portainer/portainer.db")

    def reset(self):
        r = self.go(UP + TTY + self.CHOOSE, {"SCRIPT_URL": "https://example.com/setup-portainer.sh", "SHORTCUT_RC": "/dev/null"})
        self.assertEqual(r.rc, 0, r)
        self.assertEqual(self.state(), "running")
        return r

    def test_starts_portainer_again_when_the_helper_fails(self):
        r = self.reset()
        self.assertIn("rate limit", r.err)
        self.assertNotIn("Log in with", r.out)

    def test_leaves_portainer_alone_when_the_helper_cannot_be_downloaded(self):
        self.write("docker/offline")
        self.assertNotIn("docker stop portainer", self.reset().calls)

    def test_shows_the_new_password(self):
        self.write("docker/helper", "2026 Password successfully updated for user: admin\n2026 Use the following password to login: abc\n")
        self.assertIn("Use the following password to login: abc", self.reset().out)


class Restore(Case):
    CODE = UP + TTY + r"""
start_portainer(){ :; }; backup_restore(){ echo "restore $1"; }; need_token(){ :; }; need_pat(){ :; }
engine(){ case "$1" in stack-names) printf '%s\n' full empty gone ;; *) echo "engine $1" ;; esac; }
flow_restore"""

    def run_flow(self, answer):
        self.write("apps/full/photos/a.jpg", "x")
        (self.tmp / "apps/empty/config").mkdir(parents=True)
        r = self.go("yesno(){ " + answer + "; }\n" + self.CODE, paths={"/var/lib/setup-recovery": "/nonexistent"})
        self.assertEqual(r.rc, 0, r)
        return sorted(line for line in r.out.splitlines() if line.startswith("restore "))

    def test_enter_never_replaces_data_that_is_there(self):
        self.assertEqual(self.run_flow('[[ "$2" == y ]]'), ["restore empty", "restore gone", "restore portainer"])

    def test_a_yes_restores_all(self):
        self.assertEqual(self.run_flow("true"), ["restore empty", "restore full", "restore gone", "restore portainer"])


class Logins(Case):
    TREE = "GET /repos/me/docker/git/trees/main"

    def test_an_unreachable_portainer_is_not_a_bad_login(self):
        r = self.go("need_token", {"PORTAINER_TOKEN": "good"})
        self.assertNotEqual(r.rc, 0)
        self.assertIn("not reachable", r.err)

    def test_an_unreachable_github_is_not_a_bad_pat(self):
        r = self.go("need_pat", {"GH_PAT": "good"})
        self.assertNotEqual(r.rc, 0)
        self.assertIn("not reachable", r.err)
        self.serve({self.TREE: (503, {})})
        self.assertIn("not reachable", self.go("need_pat", {"GH_PAT": "good"}).err)

    def test_a_refused_pat_is_reported_and_an_empty_answer_leaves(self):
        self.serve({self.TREE: (401, {})})
        r = self.go(TTY + 'ask_secret(){ [[ ! -e "$D/n" ]] || kill $$; touch "$D/n"; return 1; }\nneed_pat || echo "left with $GH_PAT"',
                    {"GH_PAT": "old"})
        self.assertIn("no longer works", r.err)
        self.assertIn("left with old", r.out)
        self.assertFalse((self.tmp / "conf/github.env").exists())

    def test_an_empty_password_leaves_the_login(self):
        self.serve({"GET /api/users/admin/check": (204, b"")})
        r = self.go(TTY + 'ask_secret(){ [[ ! -e "$D/n" ]] || kill $$; touch "$D/n"; return 1; }\nneed_token || echo left')
        self.assertIn("left", r.out)

    def test_login_saves_a_token(self):
        self.serve({"GET /api/users/admin/check": (204, b""), "POST /api/auth": (200, {"jwt": "j"}),
                    "GET /api/users/me": (200, {"Id": 1}), "POST /api/users/1/tokens": (200, {"rawAPIKey": "ptr_1"})})
        r = self.go(TTY + "ask_secret(){ echo pw; }\nneed_token")
        self.assertEqual(r.rc, 0, r)
        self.assertEqual((self.tmp / "conf/portainer.env").read_text(), "PORTAINER_TOKEN='ptr_1'\n")

    def test_no_admin_account_yet_makes_one(self):
        for code in (404, 303):          # 303: closed itself after 5 minutes without an admin
            with self.subTest(code):
                srv = self.serve({
                    "GET /api/users/admin/check": (code, {}), "GET /api/system/status": (200, {"Version": "2"}),
                    "POST /api/users/admin/init": (200, {}), "POST /api/auth": (200, {"jwt": "j"}),
                    "GET /api/users/me": (200, {"Id": 1}), "POST /api/users/1/tokens": (200, {"rawAPIKey": "ptr_2"})})
                self.container()
                r = self.go(TTY + "ask_secret(){ echo long-enough-pw; }\nneed_token")
                self.assertEqual(r.rc, 0, r)
                self.assertIn("docker restart portainer", r.calls)
                self.assertIn("POST /api/users/admin/init", srv.seen)
                self.assertIn("ptr_2", (self.tmp / "conf/portainer.env").read_text())

    def test_start_fresh_asks_before_it_starts_anything(self):
        r = self.go(TTY + 'ask_secret(){ [[ ! -e "$D/n" ]] || kill $$; touch "$D/n"; return 1; }\nflow_fresh')
        self.assertEqual((r.rc, [c for c in r.calls if c.startswith("docker")]), (0, []), r)


class Stacks(Case):
    COMPOSE = b"services:\n  a:\n    image: x\n"

    def answers(self, *stack_lists, **more):
        files = [{"path": f"{n}-compose.yml", "type": "blob"} for n in ("demo", "used")]
        return {"GET /api/endpoints": (200, [{"Id": 1}]), "GET /api/stacks": [(200, s) for s in stack_lists],
                "GET /repos/me/docker/git/trees/main": (200, {"tree": files}),
                "GET /repos/me/docker/contents/demo-compose.yml": (200, self.COMPOSE),
                "POST /api/stacks/create/standalone/repository": (200, {"Id": 7, "Status": 3}), **more}

    def stack(self, status, **more):
        return {"Id": 7, "Name": "demo", "EndpointId": 1, "Status": status, **more}

    def add(self, *names, **env):
        return self.go("engine add " + " ".join(names), {"PORTAINER_TOKEN": "t", "GH_PAT": "p", **env})

    def test_a_deployment_that_fails_later_is_reported(self):
        why = [{"Status": 4, "Message": "port taken"}]
        self.serve(self.answers([], [self.stack(3)], [self.stack(4, DeploymentStatus=why)]))
        r = self.add("demo")
        self.assertNotEqual(r.rc, 0, r)
        self.assertNotIn("[ OK ]", r.out)
        self.assertIn("port taken", r.err)

    def test_a_deployment_that_ends_well(self):
        self.serve(self.answers([], [self.stack(3)], [self.stack(1)]))
        r = self.add("demo")
        self.assertEqual(r.rc, 0, r)
        self.assertIn("[ OK ] demo", r.out)

    def test_an_endless_deployment_is_not_called_ok(self):
        self.serve(self.answers([], [self.stack(3)]))
        r = self.add("demo", DEPLOY_WAIT="0")
        self.assertNotIn("[ OK ]", r.out)
        self.assertIn("still", r.err)

    def test_unexpected_answers_do_not_break_the_wait(self):
        lists = [(200, []), (502, b"busy"), (200, b"<html>"), (200, [self.stack(3)]), (200, [self.stack(4, DeploymentStatus={"x": 1})])]
        self.serve(self.answers(**{"GET /api/stacks": lists}))
        r = self.add("demo")
        self.assertIn("demo FAILED: see the stack in Portainer", r.err)
        self.assertNotIn("Traceback", r.err)
        self.serve(self.answers([], **{"POST /api/stacks/create/standalone/repository": (200, b"")}))
        r = self.add("demo")
        self.assertIn("demo: Portainer did not say", r.err)
        self.assertNotIn("Traceback", r.err)

    def test_a_failed_redeploy_is_reported(self):
        git = self.stack(1, GitConfig={"URL": "x"})
        self.serve(self.answers([git], [self.stack(4)], **{"PUT /api/stacks/7/git/redeploy": (200, self.stack(3))}))
        r = self.go("engine redeploy-all", {"PORTAINER_TOKEN": "t"})
        self.assertNotEqual(r.rc, 0, r)
        self.assertNotIn("[ OK ]", r.out)

    def test_an_active_stack_made_by_hand_is_ok_only_when_it_runs(self):
        for runs in (True, False):
            with self.subTest(runs=runs):
                self.serve(self.answers([self.stack(1)], **{
                    "POST /api/stacks/7/start": (409, {"message": "Unable to start stack", "details": "Stack is already active"})}))
                self.write("docker/project", "demo" if runs else "other")
                r = self.go("engine redeploy-all", {"PORTAINER_TOKEN": "t"})
                self.assertEqual(r.rc == 0, runs, r)
                self.assertEqual("[ OK ] demo" in r.out, runs, r)

    def test_deployed_is_skipped_and_unknown_makes_nothing(self):
        srv = self.serve(self.answers([{"Id": 2, "Name": "used", "Status": 1}]))
        self.assertEqual(self.add("used").rc, 0)
        self.assertNotEqual(self.add("demo", "nope").rc, 0)
        self.assertNotIn("POST /api/stacks/create/standalone/repository", srv.seen)

    def test_a_removal_that_fails_does_not_stop_the_additions(self):
        r = self.go(TTY + r"""
engine(){ case "$1" in stack-apps) printf 'old on\nnew off\n' ;; remove) return 1 ;; add) echo "added $2" ;; esac; }
check_list(){ PICKED=(new); CHECK_DONE=1; }; yesno(){ :; }
manage_stacks; echo menu""")
        self.assertEqual((r.rc, r.out), (0, "added new\nmenu\n"), r)


class SavedSecrets(Case):
    def test_values_come_back_unchanged(self):
        value = """a'b"c $HOME `x` ; \\ #"""
        r = self.go('f="$CONF_DIR/x.env"; write_env "$f" "V=$VALUE"; /usr/bin/stat -c %a "$f" "$CONF_DIR"\n'
                    'unset V; load_env "$f"; printf "%s" "$V"', {"VALUE": value})
        self.assertEqual(r.out, "600\n700\n" + value, r)


if __name__ == "__main__":
    unittest.main()
