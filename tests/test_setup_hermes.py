#!/usr/bin/env python3
# Purpose: Tests for setup-hermes.sh and hermes-data.sh against a pretend container in a temp folder
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_setup_hermes.py
# =============================================================================

import json
import os
import re
import subprocess
import unittest

from harness import Script, TempCase
from test_menu import BLOCKS, ESC, LEFT, Terminal

SETUP, DATA = Script("apps/setup-hermes.sh"), Script("apps/hermes-data.sh")

# One container, 120: its config is $PVE/lxc/120.conf, its files are this machine's temp folder.
PCT = r'''
conf="$PVE/lxc/$2.conf"
if [[ -f "$PVE/locked" ]]; then case "$1" in stop|destroy|set) echo "CT is locked (backup)" >&2; exit 25;; esac; fi
case "$1" in
  config)  sed '/^\[/,$d' "$conf" 2>/dev/null ;;
  status)  [[ -f "$conf" ]] || exit 2; echo "status: $(cat "$PVE/state")" ;;
  stop)    echo stopped > "$PVE/state" ;;
  start|reboot) echo running > "$PVE/state" ;;
  create)  printf 'hostname: hermes\nunprivileged: 1\n' > "$conf"; echo stopped > "$PVE/state" ;;
  destroy) [[ -f "$PVE/keep" ]] && { echo "destroy failed" >&2; exit 1; }; rm -f "$conf" ;;
  set)     if [[ "$3" == -delete ]]; then sed -i "/^$4:/d" "$conf"; else echo "${3#-}: $4" >> "$conf"; fi ;;
  exec)    [[ "$(cat "$PVE/state")" == running ]] || exit 255; shift 3; exec "$@" ;;
esac
'''


class HermesCase(TempCase):
    def setUp(self):
        super().setUp()
        self.pve, self.ct, self.apps = self.tmp / "pve", self.tmp / "opt", self.tmp / "apps"
        self.host = self.apps / "hermes"
        for d in (self.pve / "lxc", self.ct, self.apps, self.tmp / "root", self.tmp / "log"):
            d.mkdir(parents=True)
        self.conf = self.pve / "lxc/120.conf"
        self.state("running")

    def state(self, value):
        (self.pve / "state").write_text(value + "\n")

    def installed(self, on_host=True, mount=True, compose=True):
        """An install in CT 120 with its data in the host folder or on the container's own disk."""
        self.conf.write_text("hostname: hermes\nunprivileged: 1\n"
                             + (f"mp0: {self.host},mp={self.host}\n" if mount else ""))
        self.host.mkdir(exist_ok=True)
        data = self.ct / "data"
        if on_host:
            self.write("apps/hermes/config.yaml", "model:\n")
            data.symlink_to(self.host)
        else:
            self.write("opt/data/config.yaml", "model:\n")
        if compose:
            self.write("opt/docker-compose.yml", f"services:\n  hermes:\n    volumes:\n"
                                                 f"      - {self.host if on_host else data}:/opt/data\n")
        self.write("root/.hermes-lxc-120.pw", "x\n")

    def wipe(self):
        subprocess.run(["rm", "-rf", self.host, self.ct / "data", self.ct / "docker-compose.yml"], check=True)

    def sh(self, script, code, stubs=None, env=None, paths=None, **kw):
        base = {"pct": PCT, "docker": "", "sleep": "", "mountpoint": "", "chown": "", "qm": "", "pvesh": "echo 120",
                "curl": "cat >/dev/null; exit 22", "wget": "exit 1", "apt-get": "exit 1", "setfacl": ""}
        full = {"PVE": self.pve, "DATA_DIR": self.ct, "HOST_DATA": self.host, "EXISTING_CTID": "120",
                "HOSTNAME": "hermes", "CTID_DEFAULT": "120", "IMAGE": "img:latest", "DASH_PORT": "9119",
                "SHARE_CT": "/mnt/shared", "SHARE_SKILL": "/opt/data/skills/x", "TEMPLATE_STORAGE": "local",
                "LOG_FILE": self.tmp / "log/hermes-install-today.log", "HERMES_LLM_CACHE": self.tmp / "llm",
                "GHB_CONF": self.tmp / "none", "GHB_CRON": self.tmp / "none", "CHAT_DEFAULTS_MARK": self.tmp,
                "LINK_CARDS_MARK": self.tmp, "QUICK_MARK": self.ct / ".chat-defaults-3", "CYAN": "", "RESET": "", "TG_TOKEN": "", "TG_USERID": "",
                "TG_PAUSED": "", "STEPS_AT": "Hermes > Install", "KEEP_DATA": "", "BACKUP_MODEL": "some/model"}
        swap = {"/etc/pve": self.pve, "/root/.hermes-lxc-": self.tmp / "root/.hermes-lxc-",
                "/var/log": self.tmp / "log", "find /root": f"find {self.tmp / 'root'}", "/dev/tty": "/dev/stdin"}
        return script.run(code, stubs={**base, **(stubs or {})}, paths={**swap, **(paths or {})},
                          env={k: str(v) for k, v in {**full, **(env or {})}.items()}, **kw)

    def called(self, r, text):
        return [c for c in r.calls if text in c]


class Template(HermesCase):
    AVAILABLE = 'available) echo "system debian-12-standard_12.7-1_amd64.tar.zst";;'

    def test_a_download_leaves_only_the_name(self):
        r = self.sh(SETUP, 'pick_template >/dev/null; echo "$TEMPLATE"',
                    stubs={"pveam": f'case "$1" in {self.AVAILABLE} list) echo NAME;; esac'})
        self.assertEqual((r.rc, r.out), (0, "debian-12-standard_12.7-1_amd64.tar.zst\n"), r)
        self.assertTrue(self.called(r, "pveam download local debian-12"), r)

    def test_no_template_stops(self):
        self.assertEqual(self.sh(SETUP, 'pick_template', stubs={"pveam": ""}).rc, 1)


class Webapp(HermesCase):
    PASSWORDS = ("Pa$$w0rd1", "a`id`b$(id)c", 'x #y "z" ', "$HOME${HOME}", "%s%d%%%n")

    def save(self, password):
        self.write("opt/docker-compose.yml", '"127.0.0.1:9119:9119"\n')
        return self.sh(SETUP, 'webapp_config() { :; }; write_dashboard_env 120',
                       env={"DASH_USER": "admin", "DASH_PASS": password})

    def test_password_is_saved_as_typed_and_on_no_command_line(self):
        for pw in self.PASSWORDS:
            with self.subTest(pw):
                r = self.save(pw)
                text = (self.ct / "dashboard.env").read_text()
                self.assertEqual(r.rc, 0, r)
                self.assertIn(f"_PASSWORD='{pw}'\n", text)
                self.assertFalse(self.called(r, pw), r)
                self.assertEqual((self.ct / "dashboard.env").stat().st_mode & 0o077, 0)
                self.assertIn("0.0.0.0:9119:", (self.ct / "docker-compose.yml").read_text())

    def test_compose_reads_the_password_back(self):
        if subprocess.run("docker compose version", shell=True, capture_output=True).returncode:
            self.skipTest("no docker compose")
        for pw in self.PASSWORDS:
            with self.subTest(pw):
                self.save(pw)
                self.write("opt/c.yml", "services:\n  x:\n    image: x\n    env_file: [dashboard.env]\n")
                p = subprocess.run(["docker", "compose", "-f", str(self.ct / "c.yml"), "config", "--format", "json"],
                                   text=True, capture_output=True, env={**os.environ, "HOME": str(self.tmp)})
                env = json.loads(p.stdout)["services"]["x"]["environment"]
                self.assertEqual(env["HERMES_DASHBOARD_BASIC_AUTH_PASSWORD"].replace("$$", "$"), pw)

    def test_login_refuses_what_the_file_cannot_hold(self):
        r = self.sh(SETUP, 'dash_login >/dev/null; echo "[$DASH_USER][$DASH_PASS]"',
                    stdin="a b\nadmin\nshort\nit's-long\nback\\slash\ngood$pass`1`\n")
        self.assertEqual(r.out, "[admin][good$pass`1`]\n", r)

    CHANGE = ('write_dashboard_env() { echo "write:$DASH_USER"; }; google_deps() { :; }; ct_ip() { echo 10.0.0.9; }; '
              'dash_change 120 "$NOW"')

    def test_the_login_changes_only_with_a_password(self):
        for now, keys, want, says in (("ann", "\n\n", None, "Nothing changed"),
                                      ("ann", "\nlongenough\n", "ann", "Webapp login changed"),
                                      ("", "\n\n", None, "The Webapp is off"), ("", "\nlongenough\n", "admin", "Webapp is on: http://10.0.0.9:9119")):
            with self.subTest(now=now, keys=keys):
                r = self.sh(SETUP, self.CHANGE, stdin=keys, env={"NOW": now})
                self.assertEqual((r.rc, [x for x in r.out.splitlines() if x.startswith("write:")]),
                                 (0, [f"write:{want}"] if want else []), r)
                self.assertIn(says, r.out)

    def test_install_asks_only_for_the_login(self):
        r = self.sh(SETUP, 'setup_dashboard >/dev/null; echo "[$DASH_USER][$DASH_PASS]"', stdin="\nshort\nlongenough\n")
        self.assertEqual(r.out, "[admin][longenough]\n", r)
        self.assertIn("Too short", r.err)

    def test_update_leaves_a_webapp_that_is_off_alone(self):
        for text, on in (("", False), ("HERMES_DASHBOARD=\n", False),
                         ("HERMES_DASHBOARD=1\nHERMES_DASHBOARD_BASIC_AUTH_USERNAME=ann\n", True)):
            with self.subTest(text):
                self.write("opt/dashboard.env", text)
                r = self.sh(SETUP, 'webapp_config() { echo ON; }; dash_migrate 120')
                self.assertEqual((r.rc, "ON" in r.out), (0, on), r)


class Status(HermesCase):
    """The whole Status screen, with a stand-in for everything it asks."""
    DOCTOR = "◆ Configuration Files\n  ✓ config.yaml\n◆ API Connectivity\n  ✓ Anthropic API\n"
    CODE = r'''
hx() { shift; case "$1 ${2:-}" in
    "doctor ") cat "$T/doctor" ;; "cron list") cat "$T/cron" ;; "gateway status") echo "Gateway is running" ;; esac; }
run_llm() { case "$1" in state) cat "$T/llm" ;; guard) cat "$T/guard" ;; esac; }
accounts_src() { ACC_SRC='cat "$T/accounts"'; [[ -s "$T/accounts" ]]; }
ct_ip() { echo 192.168.0.100; }; hermes_uid() { echo 10000; }; ghb_on() { return 1; }; LLM_PRE=""; LLM_SRC="x"
menu() { CHOICE=Back; }; banner() { :; }
action_status'''
    LLM = "130|on|Qwen3.6-35B-A3B (official)|on|on|on|10.0.0.8\n"
    ACCOUNTS = ("google|you|CONNECTED\ngoogle|personal|CONNECTED\ngoogle|work|CONNECTED\noutlook|personal|CONNECTED\n"
                "github||CONNECTED|20 repos\ndone\n")
    CONFIG = ("model:\n  provider: anthropic\n  default: claude-haiku-5-5\nfallback_providers:\n  - provider: anthropic\n"
              "    model: claude-sonnet-5-6\nbrowser:\n  cdp_url: http://10.0.0.7:9223\n")
    LOCAL = ("model:\n  provider: local\n  default: qwen\nproviders:\n  local:\n    name: Local\n"
             "    base_url: http://10.0.0.8:8080/v1\n")
    HEAD = "[ OK ] Container running (CT 120, 192.168.0.100)\n[ OK ] Hermes running (up 28 minutes)\n"

    def setUp(self):
        super().setUp()
        self.installed()
        self.put(doctor=self.DOCTOR, cron="", llm="", guard="on\n", accounts="done\n")
        self.conf_yaml(self.CONFIG.split("browser:")[0])
        self.sandbox, self.http, self.browser, self.share = "", "200", '{"Browser": "Chrome"}', "rw"

    def put(self, **files):
        for name, text in files.items():
            self.write(name, text)

    def conf_yaml(self, text):
        self.write("apps/hermes/config.yaml", text)

    def everything(self):
        self.put(llm=self.LLM, accounts=self.ACCOUNTS,
                 cron="".join(f"  Name: job{n}\n  Last run: 2027-01-02  ok\n" for n in range(5)))
        self.conf_yaml(self.CONFIG)
        self.write("opt/dashboard.env", "HERMES_DASHBOARD_BASIC_AUTH_USERNAME=ann\n")
        self.write("apps/hermes/gateway_state.json", '{"platforms":{"push":{"state":"connected"}}}')
        self.sandbox = "220 hermes-sb running"
        self.conf.write_text(self.conf.read_text() + "mp1: /mnt/sec/media/shared,mp=/mnt/shared\n")

    def status(self):
        docker = r'''case "$*" in
  ps*) echo "Up 28 minutes" ;;
  *"test -w"*) [[ "$SHARE" == rw ]] ;; *"test -r"*) [[ "$SHARE" == r* ]] ;;
  *json/version*) echo "$BROWSER" ;; esac'''
        r = self.sh(SETUP, self.CODE, env={"T": self.tmp, "SHARE": self.share, "BROWSER": self.browser, "SB": self.sandbox},
                    stubs={"docker": docker, "curl": f"printf {self.http}", "du": "echo '2.0G x'",
                           "qm": 'case "$1" in list) printf "VMID NAME\\n$SB\\n" ;; status) echo "status: ${SB##* }" ;; esac'})
        self.assertEqual(r.rc, 0, r)
        self.assertNotIn("unbound", r.text)
        return r

    def test_everything_set_up_is_the_agreed_screen(self):
        self.everything()
        r = self.status()
        self.assertEqual(r.out, self.HEAD + f"""[ OK ] Webapp: http://192.168.0.100:9119
[ OK ] Hermes app connected
[ OK ] Browser reachable (sandbox VM 220)
[ OK ] Google connected: 3 accounts
[ OK ] Outlook connected: 1 account
[ OK ] GitHub connected: 20 repos
[ OK ] Main model reachable (claude-haiku-5-5 via Anthropic)
[ OK ] Fallback model reachable (claude-sonnet-5-6 via Anthropic)
[ OK ] Local model reachable (Qwen3.6-35B-A3B (official), on demand)
[INFO] Local thinking on
[ OK ] Scheduled jobs: 5, last runs OK
[ OK ] Config, memory and sessions: no errors
[ OK ] Data folder: {self.host}, 2.0GB
[ OK ] Shared folder: /mnt/sec/media/shared, read and write

       15 passed
""", r)

    def test_what_was_never_set_up_gets_no_line(self):
        self.conf_yaml("model:\n  provider: anthropic\n  default: m\n")
        self.write("opt/dashboard.env", "HERMES_DASHBOARD_BASIC_AUTH_USERNAME=ann\n")
        self.put(guard="off\n")
        r = self.status()
        self.assertEqual(r.out, self.HEAD + f"""[ OK ] Webapp: http://192.168.0.100:9119
[ OK ] Main model reachable (m via Anthropic)
[ OK ] Config, memory and sessions: no errors
[ OK ] Data folder: {self.host}, 2.0GB

       6 passed
""", r)
        self.assertEqual(r.err, "", r)

    def test_nothing_to_chat_with_is_said(self):
        r = self.status()
        self.assertIn("[WARN] Nothing set up to chat with", r.err)
        self.assertIn("  1. Chat: nothing set up. Set a login in Settings > Webapp login.", r.out)
        self.write("apps/hermes/.env", "TELEGRAM_BOT_TOKEN=1\n")
        r = self.status()
        self.assertEqual(r.err, "[WARN] Telegram not paired\n", r)
        self.write("apps/hermes/.env", "TELEGRAM_BOT_TOKEN=1\nTELEGRAM_ALLOWED_USERS=2\n")
        r = self.status()
        self.assertEqual((r.err, "[ OK ] Telegram connected\n" in r.out), ("", True), r)

    def fails(self, line, fix, **files):
        """One problem, named on its line, with its step under To fix."""
        self.put(**files)
        r = self.status()
        with self.subTest(line):
            self.assertIn(line + "\n", r.text, r)
            self.assertIn(f"    1. {fix}", r.out, r)
            self.assertNotIn("    2. ", r.out, r)
        return r

    def test_each_part_that_fails(self):
        self.everything()
        self.http = "000"
        self.fails("[FAIL] Webapp not answering (http://192.168.0.100:9119)", "Webapp: not answering. Choose Logs to see why, then Update.")
        self.http, self.browser = "200", ""
        self.fails("[FAIL] Browser not reachable (sandbox VM 220)", "Browser: not reachable. Choose Install in Browser")
        self.sandbox = "220 hermes-sb stopped"
        self.fails("[FAIL] Browser not reachable (sandbox VM 220 is stopped)", "Browser: VM 220 is stopped. Start it with: qm start 220")
        self.sandbox, self.browser, self.share = "220 hermes-sb running", "Browser", "r"
        self.fails("[WARN] Shared folder: /mnt/sec/media/shared, read only", "Shared folder: read only. Turn it off and on in Settings.")
        self.share = "no"
        self.fails("[FAIL] Shared folder: not mounted in Hermes", "Shared folder: not mounted. Turn it off and on in Settings.")
        self.share = "rw"
        self.write("apps/hermes/gateway_state.json", '{"platforms":{"push":{"state":"retrying"}}}')
        self.fails("[WARN] Hermes app not connected", "Hermes app: not connected. ")
        self.write("apps/hermes/gateway_state.json", '{"platforms":{"push":{"state":"connected"}}}')
        self.fails("[FAIL] Config, memory and sessions: 1 error", "Config: no config.yaml. Choose Update to repair it.",
                   doctor=self.DOCTOR.replace("✓ config.yaml", "✗ no config.yaml"))
        self.fails("[FAIL] Main model: Anthropic API key rejected", "Anthropic: API key rejected. Replace it in Models > Main.",
                   doctor=self.DOCTOR.replace("✓ Anthropic", "✗ Anthropic"))

    def test_each_problem_has_one_line_with_what_is_wrong_and_what_to_do(self):
        self.everything()
        self.put(cron="  Name: Morning mail\n  Last run: 2027-01-02  error\n  Name: b\n  Last run: 2027-01-02  ok\n"
                      "  Name: c\n  Last run: 2027-01-02  error\n",
                 doctor=self.DOCTOR.replace("✓ config.yaml", "✗ config.yaml cannot be read\n  ✗ .env is missing"))
        r = self.status()
        self.assertEqual(r.err, "[WARN] Scheduled jobs: 2 of 3 failed\n", r)
        self.assertIn("[FAIL] Config, memory and sessions: 2 errors\n", r.out)
        self.assertEqual(r.out.split("read and write\n")[1], """
       13 passed, 1 warning, 1 failed

       To fix:
         1. Scheduled jobs: "Morning mail" failed. Choose Logs to see why.
         2. Scheduled jobs: "c" failed. Choose Logs to see why.
         3. Config: config.yaml cannot be read. Choose Update to repair it.
         4. Config: .env is missing. Choose Update to repair it.
""", r)
        self.assertLessEqual(max(map(len, r.text.splitlines())), 79)

    def test_an_account_that_fails_is_named_unless_all_or_the_only_one_do(self):
        self.write("opt/dashboard.env", "HERMES_DASHBOARD_BASIC_AUTH_USERNAME=ann\n")
        for lines, says, fix in (
                ("google|you|CONNECTED\ngoogle|personal|EXPIRED", "[FAIL] Google sign-in expired: personal", "Google: sign-in expired. Choose Connect in Connector > Google."),
                ("google|you|EXPIRED", "[FAIL] Google sign-in expired", "Google: sign-in expired. Choose Connect in Connector > Google."),
                ("google|you|EXPIRED\ngoogle|b|EXPIRED", "[FAIL] Google sign-in expired: all 2 accounts", "Google: sign-in expired. Choose Connect in Connector > Google."),
                ("google|you|APP_DEAD\ngoogle|b|APP_DEAD", "[FAIL] Google app deleted or secret changed", "Google: app no longer valid. Choose Connect in Connector > Google."),
                ("google||ERROR", "[FAIL] Google not answering", "Google: not answering. Check the internet, then try again."),
                ("outlook|a|NOT_CONNECTED\noutlook|b|CONNECTED\noutlook|c|NOT_CONNECTED",
                 "[FAIL] Outlook sign-in expired: a, c", "Outlook: sign-in expired. Choose Connect in Connector > Outlook."),
                ("outlook|a|ERROR\noutlook|b|CONNECTED", "[FAIL] Outlook not answering: a", "Outlook: not answering. Check the internet, then try again."),
                ("github||NOT_INSTALLED|", "[WARN] GitHub app on no repository yet", "GitHub: app on no repository. Choose Connect"),
                ("github|x-02|REFUSED|", "[FAIL] GitHub sign-in refused: x-02", "GitHub: sign-in refused. Connect it again in Connector > GitHub."),
                ("github||ERROR|", "[FAIL] GitHub not answering", "GitHub: not answering. Check the internet, then try again.")):
            r = self.fails(says, fix, accounts=lines + "\ndone\n")
            self.assertEqual("connected: 1 account\n" in r.out, "|CONNECTED" in lines, r)
        self.fails("[WARN] Google, Outlook and GitHub not checked", "Accounts: not checked. Check the internet, then try again.", accounts="")
        self.fails("[WARN] Google, Outlook and GitHub not checked", "Accounts: not checked. Check the internet, then try again.", accounts="google|you|CONNECTED\n")

    def test_the_local_model_in_each_state_and_role(self):
        self.write("opt/dashboard.env", "HERMES_DASHBOARD_BASIC_AUTH_USERNAME=ann\n")
        cloud, both = self.CONFIG.split("browser:")[0], self.LOCAL + "fallback_providers:\n  - provider: anthropic\n    model: m\n"
        as_fb = self.LOCAL.replace("provider: local", "provider: anthropic") + "fallback_providers:\n  - provider: local\n    model: qwen\n"
        line = lambda srv, demand="off": f"130|{srv}|Qwen|{demand}|off|on|10.0.0.8\n"
        for cfg, llm, says, problem in (
                (cloud, line("on"), "[ OK ] Local model reachable (Qwen, always on the GPU)", False),
                (cloud, line("off", "on"), "[INFO] Local model off", False),
                (cloud, line("loading"), "[INFO] Local model loading (Qwen)", False),
                (cloud, line("unreachable"), "[FAIL] Local model not reachable (Qwen)", True),
                (cloud, line("failed"), "[FAIL] Local model not reachable (Qwen)", True),
                (cloud, line("down"), "[FAIL] Local model not reachable (Qwen)", True),
                (self.LOCAL, line("on", "on"), "[ OK ] Main model reachable (Qwen, local, on demand)", False),
                (self.LOCAL, line("off"), "[FAIL] Main model off (Qwen, local)", True),
                (self.LOCAL, line("down"), "[FAIL] Main model not reachable (Qwen, local)", True),
                (both, line("off"), "[INFO] Main model off (Qwen, local); replies use the fallback", False),
                (both, line("unreachable"), "[WARN] Main model not reachable (Qwen, local); replies use the fallback", True),
                (as_fb, line("on"), "[ OK ] Fallback model reachable (Qwen, local, always on the GPU)", False),
                (as_fb, line("down"), "[FAIL] Fallback model not reachable (Qwen, local)", True)):
            with self.subTest(says):
                self.conf_yaml(cfg)
                self.put(llm=llm)
                r = self.status()
                self.assertIn(says + "\n", r.text, r)
                self.assertEqual(len(re.findall(r"^\[.*(?:Qwen|Local model)", r.text, re.M)), 1, r)
                self.assertEqual("    1. " in r.out, problem, r)
                self.assertNotIn("No fallback", r.text)

    def test_local_and_the_uncensored_rules_show_only_when_wrong(self):
        self.write("opt/dashboard.env", "HERMES_DASHBOARD_BASIC_AUTH_USERNAME=ann\n")
        self.assertNotRegex(self.status().text, "/local|ncensored")
        self.fails("[FAIL] /local: Hermes cannot reach VM 130", "/local: VM 130 not reachable. Check its firewall, then Update.", llm="130|on|Q|off|off|down|x\n")
        self.assertNotIn("/local", self.fails("[WARN] Uncensored rules missing or outdated", "Uncensored rules: missing or outdated. Choose Update",
                                              llm="130|on|Q|off|off|off|x\n", guard="off\n").text)
        self.fails("[WARN] Uncensored rules not loaded by Hermes yet", "Uncensored rules: not loaded. Choose Update", guard="waiting\n")
        self.put(llm="", guard="off\n")
        self.assertNotIn("ncensored", self.status().text)
        self.write("apps/hermes/.env", "VENICE_API_KEY=x\n")
        self.fails("[WARN] Uncensored rules missing or outdated", "Uncensored rules: missing or outdated. Choose Update")


class Telegram(HermesCase):
    ENV = "ANTHROPIC_API_KEY=k\nTELEGRAM_BOT_TOKEN=1:OLD\nTELEGRAM_ALLOWED_USERS=42\nTELEGRAM_HOME_CHANNEL=42\nTELEGRAM_X=y\n"
    CURL = r'''all="$* $(cat)"; case "$all" in
      *getMe*) echo '{"ok":true,"result":{"username":"mybot"}}';;
      *getUpdates*) [[ -s "$UPDATES" ]] && cat "$UPDATES" || exit 22;; esac'''

    def setUp(self):
        super().setUp()
        self.env = self.write("opt/data/.env", self.ENV)
        self.updates = self.write("updates")

    def message(self, *people):
        self.updates.write_text('{"ok":true,"result":[%s]}' % ",".join(
            '{"message":{"from":{"id":%d,"first_name":"%s"}}}' % p for p in people))

    PAIR = 'run_llm() { :; }; enable_telegram_platform() { :; }; hx() { :; }; ensure_host_deps() { :; }; '

    def connect(self, answers, code=None):
        return self.sh(SETUP, code or self.PAIR + 'action_add_telegram mybot',
                       stubs={"curl": self.CURL}, env={"UPDATES": self.updates}, stdin=answers)

    def values(self):
        return dict(line.split("=", 1) for line in self.env.read_text().splitlines())

    def test_no_message_keeps_the_pairing_of_the_same_bot(self):
        r = self.connect("y\n1:NEW\n")
        self.assertEqual(self.values(), {"ANTHROPIC_API_KEY": "k", "TELEGRAM_BOT_TOKEN": "1:NEW", "TELEGRAM_X": "y",
                                         "TELEGRAM_ALLOWED_USERS": "42", "TELEGRAM_HOME_CHANNEL": "42"}, r)
        self.assertEqual(self.env.stat().st_mode & 0o777, 0o600)

    def test_hermes_does_not_read_the_same_bot_while_pairing(self):
        self.message((7, "Ann"))
        r = self.connect("y\n1:NEW\ny\n")
        order = [c for c in r.calls if c in ("docker stop hermes", "docker start hermes") or c.startswith("curl")]
        first = order.index("docker stop hermes")
        self.assertEqual((len(order[:first]), len(order[first + 1:-1]), order[-1]), (1, 1, "docker start hermes"), r)

    def test_hermes_starts_again_when_the_script_ends_early(self):
        r = self.connect("", code="trap tg_resume EXIT; TG_PAUSED=120; exit 3")
        self.assertEqual((r.rc, "docker start hermes" in r.calls), (3, True), r)

    def test_another_bot_is_left_running_and_starts_clean(self):
        r = self.connect("y\n2:NEW\n")
        self.assertFalse(self.called(r, "docker stop"), r)
        self.assertEqual(self.values(), {"ANTHROPIC_API_KEY": "k", "TELEGRAM_BOT_TOKEN": "2:NEW"})

    def test_a_stranger_is_not_paired_without_a_yes(self):
        self.message((7, "Ann"), (666, "Eve\\u001b[2J"))
        r = self.connect("y\n1:NEW\nn\ny\n", code=self.PAIR
                         + 'read() { [[ "$*" != *"? ["* || -z "$BUSY_PID" ]] || echo ASKED-OVER-A-LIVE-LINE; builtin read "$@"; }; '
                           'action_add_telegram mybot')
        self.assertNotIn("ASKED-OVER", r.text)
        self.assertEqual((self.values()["TELEGRAM_ALLOWED_USERS"], self.values()["TELEGRAM_HOME_CHANNEL"]), ("7", "7"), r)
        self.assertNotIn("\x1b", r.text)

    def test_tokens_and_keys_are_on_no_command_line(self):
        self.message((7, "Ann"))
        r = self.connect("y\n1:SECRET\ny\n")
        r2 = self.connect("SECRET\n", code='menu() { CHOICE=Anthropic; }; menu_sub() { :; }; choose_provider')
        r3 = self.sh(SETUP, 'tg_bot_name 120', stubs={"curl": self.CURL}, env={"UPDATES": self.updates})
        self.assertEqual((self.values()["TELEGRAM_BOT_TOKEN"], r3.out), ("1:SECRET", "mybot\n"), r)
        self.assertTrue(self.called(r2, "curl"), r2)
        self.assertFalse(self.called(r, "SECRET") + self.called(r2, "SECRET") + self.called(r3, "SECRET"))

    def test_provider_key_replaces_only_itself(self):
        self.sh(SETUP, 'PROVIDER_ENVVAR=ANTHROPIC_API_KEY PROVIDER_KEY=new; write_env 120')
        self.assertEqual(self.values(), {**dict(x.split("=") for x in self.ENV.split()), "ANTHROPIC_API_KEY": "new"})


class TelegramDisconnect(HermesCase):
    ENV = "ANTHROPIC_API_KEY=k\nTELEGRAM_BOT_TOKEN=1:SECRET\nTELEGRAM_ALLOWED_USERS=42\nTELEGRAM_HOME_CHANNEL=42\n"
    # Hermes: `send` works unless nopush is there, `cron edit` changes jobs.json as Hermes does.
    HX = r'''hx() { shift; echo "$*" >> "$PVE/hx"
      case "$1 $2" in
        "send --to") [[ ! -e "$PVE/nopush" ]] ;;
        "cron edit") [[ "$3" != "$(cat "$PVE/stuck" 2>/dev/null)" ]] || return 1
            local id="$3" f="$DATA_DIR/data/cron/jobs.json" d="" b="" new; shift 3
            while (( $# )); do case "$1" in --deliver) d="$2";; --failure-deliver) b="$2";; esac; shift 2; done
            new="$(jq --arg id "$id" --arg d "$d" --arg b "$b" '.jobs |= map(if .id == $id then
                (if $d != "" then .deliver = $d else . end) | (if $b != "" then .failure_deliver = $b else . end) else . end)' "$f")"
            printf "%s\\n" "$new" > "$f" ;;
        "gateway status") echo "Gateway is running" ;;
      esac; }; '''
    TG = {"platform": "telegram", "chat_id": "42"}

    def setUp(self):
        super().setUp()
        self.env = self.write("opt/data/.env", self.ENV)
        self.env.chmod(0o600)
        self.jobs = self.write("opt/data/cron/jobs.json", json.dumps({"jobs": [
            {"id": "a1", "deliver": "telegram", "failure_deliver": "local", "origin": self.TG},
            {"id": "b2", "deliver": "origin", "failure_deliver": None, "origin": self.TG},
            {"id": "c3", "deliver": "telegram:42,local,Telegram", "failure_deliver": "telegram", "enabled": False},
            {"id": "d4", "deliver": "origin", "origin": {"platform": "slack", "chat_id": "1"}},
            {"id": "e5", "deliver": "local", "origin": self.TG},
            {"id": "f6", "deliver": ["push", "telegram"]},
            {"id": "g7", "deliver": "push"}]}))

    def go(self, answers):
        r = self.sh(SETUP, self.HX + "action_remove_telegram mybot", stdin=answers)
        log = self.pve / "hx"
        r.hermes = log.read_text().splitlines() if log.exists() else []
        return r

    def targets(self):
        return {j["id"]: (j["deliver"], j.get("failure_deliver")) for j in json.loads(self.jobs.read_text())["jobs"]}

    def unchanged(self, r, before):
        self.assertEqual((self.env.read_text(), self.jobs.read_text()), (self.ENV, before), r)
        self.assertFalse(self.called(r, "docker restart"), r)

    def test_alerts_move_then_the_key_goes(self):
        r = self.go("y\ny\n")
        self.assertEqual(self.targets(), {"a1": ("push", "local"), "b2": ("push", None), "c3": ("push,local", "push"),
                                          "d4": ("origin", None), "e5": ("local", None), "f6": ("push", None),
                                          "g7": ("push", None)}, r)
        self.assertEqual(self.env.read_text(), "ANTHROPIC_API_KEY=k\n")
        self.assertEqual(self.env.stat().st_mode & 0o777, 0o600)
        self.assertIn("config set platforms.telegram.enabled false", r.hermes)
        self.assertTrue(self.called(r, "docker restart hermes"), r)
        self.assertIn("alerts moved: 4", r.text)
        self.assertIn("/deletebot", r.out)
        self.assertIn("@mybot", r.out)
        self.assertNotIn("SECRET", r.text + "".join(r.calls) + "".join(r.hermes))

    def test_nothing_changes_until_a_test_alert_arrives(self):
        before = self.jobs.read_text()
        for name, nopush, answers in (("no phone paired", True, ""), ("it did not arrive", False, "n\n"),
                                      ("no answer", False, ""), ("no to the last question", False, "y\nn\n")):
            with self.subTest(name):
                (self.pve / "nopush").unlink(missing_ok=True)
                if nopush:
                    (self.pve / "nopush").touch()
                r = self.go(answers)
                self.assertEqual(r.rc, 0, r)
                self.unchanged(r, before)
                self.assertEqual("Set up notifications" in r.out, name != "no to the last question", r)

    def test_a_job_that_will_not_move_keeps_telegram(self):
        self.write("pve/stuck", "b2")
        r = self.go("y\ny\n")
        self.assertEqual(self.env.read_text(), self.ENV, r)
        self.assertIn("Telegram stays connected", r.text)
        self.assertFalse(self.called(r, "docker restart"), r)

    def test_jobs_that_cannot_be_read_change_nothing(self):
        self.jobs.write_text("{broken")
        r = self.go("y\ny\n")
        self.assertIn("Nothing changed", r.text)
        self.unchanged(r, "{broken")

    def test_without_such_jobs_no_phone_is_needed(self):
        (self.pve / "nopush").touch()
        for text in (None, json.dumps({"jobs": [{"id": "g7", "deliver": "push"}]})):
            with self.subTest(text):
                self.env.write_text(self.ENV)
                self.jobs.unlink() if text is None else self.jobs.write_text(text)
                r = self.go("y\n")
                self.assertEqual(self.env.read_text(), "ANTHROPIC_API_KEY=k\n", r)
                self.assertFalse([c for c in r.hermes if c.startswith("send")], r)

    def test_the_menu_offers_it_only_with_a_bot(self):
        menu = ('ensure_host_deps() { :; }; menu() { echo "MENU $*"; CHOICE=Back; }; '
                'tg_bot_name() { echo "$NAME"; }; telegram_menu')
        for name, env, want in (("mybot", self.ENV, True), ("", self.ENV, True), ("", "", False)):
            with self.subTest(name=name, env=env):
                self.env.write_text(env)
                r = self.sh(SETUP, menu, env={"NAME": name})
                self.assertIn("MENU Connect Disconnect Back" if want else "MENU Connect Back", r.out, r)

    def test_connecting_again_works(self):
        self.go("y\ny\n")
        r = self.sh(SETUP, "TG_TOKEN=2:NEW TG_USERID=7 PROVIDER_ENVVAR=_UNUSED_ PROVIDER_KEY=; write_env 120; "
                           + self.HX + "enable_telegram_platform 120", env={"TG_TOKEN": "2:NEW"})
        self.assertEqual(self.env.read_text(), "ANTHROPIC_API_KEY=k\nTELEGRAM_BOT_TOKEN=2:NEW\n"
                                               "TELEGRAM_ALLOWED_USERS=7\nTELEGRAM_HOME_CHANNEL=7\n", r)
        self.assertEqual((self.pve / "hx").read_text().splitlines()[-1], "config set platforms.telegram.enabled true")

    def test_the_apps_state_is_hermes_own(self):
        for text, want in (('{"platforms":{"push":{"state":"connected"}}}', "connected"),
                           ('{"platforms":{"push":{"state":"fatal"}}}', "fatal"),
                           ('{"platforms":{"telegram":{"state":"connected"}}}', ""), ("{}", ""), ("broken", ""), (None, "")):
            with self.subTest(text):
                f = self.ct / "data/gateway_state.json"
                f.unlink(missing_ok=True)
                if text is not None:
                    self.write("opt/data/gateway_state.json", text)
                r = self.sh(SETUP, 'app_state 120')
                self.assertEqual((r.rc, r.out.strip()), (0, want), r)


class Menus(unittest.TestCase):
    """The main menu and the two screens that hold others, with real keys; supporting scripts are a one-row menu."""

    PART = (BLOCKS + '\nset -euo pipefail\nwhile true; do banner "$_TOP"; info "Part ${1:-data}"; menu Row Back\n'
            'case "$CHOICE" in Back) menu_leave ;; *) menu_back ;; esac; done')
    FUNCS = ("main_menu", "connector_menu", "action_settings", "telegram_menu", "accounts_src", "run_accounts", "run_data")
    READS = ('_TOP=Hermes; pct() { [[ "$1" != status ]] || echo "status: running"; }; find_ctid() { echo 120; }; run_llm() { :; }\n'
             'llm_prefetch_wait() { :; }; ensure_host_deps() { :; }; tg_bot_name() { :; }; google_deps() { :; }\n'
             'share_path() { echo /x; }; dash_user() { echo ann; }\n'
             'data_left() { DATA_MOVE=0 DATA_OLD=; case "$LEFT" in move) DATA_MOVE=1 ;; *) DATA_OLD="$LEFT" ;; esac; }\n'
             'DATA_DIR=x; HOST_DATA=x; LOG_FILE=x; SHARE_SKILL=x; ACC_SKILL=1; HERMES_LLM_CACHE=$PWD/llm\n')
    MAIN = "Uninstall"

    def setUp(self):
        self.start()

    def start(self, left=""):
        """left: what an older install still has to do: "move", or the size of its old copy"""
        code = "\n".join([self.READS, 'ACC_SRC="$PART"; DATA_SRC="$PART"', *map(SETUP.func, self.FUNCS),
                          "while true; do main_menu; done"])
        self.t = Terminal(code, env={"PART": self.PART, "LEFT": left})
        self.addCleanup(self.t.close)
        self.t.ready(self.MAIN)

    def rows(self):
        return [line.split(None, 1) for line in self.t.screen.splitlines() if line[2:3].isalnum() and line[7:8] != " "
                and line.startswith("  ") and "Choose" not in line and len(line.split()[0]) == 1]

    def test_every_row_of_the_main_menu_has_a_number(self):
        self.assertEqual(self.rows(), [[str(i), n] for i, n in enumerate(
            ("Status", "Logs", "Update", "Models", "Connector", "Browser", "Settings", "Reinstall", "Uninstall"), 1)]
            + [["0", "Exit"]], self.t.screen)
        self.assertIn("Choose 0-9:", self.t.screen)

    def test_connector_opens_each_screen_and_back_returns_to_it(self):
        self.t.press("5").ready("GitHub")
        for key, title in (("1", "Telegram\n"), ("2", "Part google"), ("3", "Part outlook"), ("4", "Part github")):
            with self.subTest(title):
                self.t.press(key).ready(title)
                self.t.press(LEFT).ready("Apps and accounts")
        self.t.press(LEFT).ready(self.MAIN)

    def test_esc_goes_back_one_screen_at_a_time(self):
        self.t.press("5").ready("GitHub").press("2").ready("Row").press(ESC).ready("Apps and accounts")
        self.t.press("1").ready("Connect").press(ESC).ready("Apps and accounts").press(ESC).ready(self.MAIN)

    def test_every_title_is_the_whole_path(self):
        self.assertRegex(self.t.screen, r"(?m)^  Hermes$")
        for keys, title in (("51", "Hermes > Connector > Telegram"), ("52", "Hermes > Connector > Google"), ("7", "Hermes > Settings")):
            with self.subTest(title):
                for key in keys:
                    self.t.press(key).ready("Back")
                self.assertIn(f"  {title}\n", self.t.screen)
                self.assertEqual(self.t.screen.count("=" * 79), 2)
                for _ in keys:
                    self.t.press(ESC).ready("Back" if _ != keys[-1] else self.MAIN)

    def test_zero_under_connector_ends_the_script(self):
        self.t.press("5").ready("GitHub").press("2").ready("Part google").press("0")
        self.assertEqual(self.t.exit(), 0)

    def test_settings_shows_the_data_rows_only_to_an_install_that_needs_them(self):
        for left, rows in (("", []), ("move", ["Move to host"]), ("2.1G", ["Delete old data copy, 2.1GB"])):
            with self.subTest(left):
                self.start(left)
                self.t.press("7").ready("Webapp login")
                self.assertEqual([" ".join(n.split()) for _, n in self.rows()],
                                 ["Shared folder [on]", "Webapp login ann", *rows, "Exit"])
                self.assertEqual("not backed up" in self.t.screen, left == "move")
                if rows:
                    self.t.press("3").ready("Part " + ("move" if left == "move" else "delete-old"))
                    self.t.press(ESC).ready("Webapp login").press(ESC).ready(self.MAIN)


class Uninstall(HermesCase):
    RUN = 'sandbox_vmid() { :; }; share_path() { :; }; tg_bot_name() { :; }; action_uninstall; echo THE-END'

    def test_text_follows_the_folder_hermes_runs_on(self):
        for on_host, mount, state, stays in ((True, True, "running", True), (False, True, "running", False),
                                             (False, False, "running", False), (True, True, "stopped", True),
                                             (False, True, "stopped", False)):
            with self.subTest(on_host=on_host, mount=mount, state=state):
                self.wipe()
                self.installed(on_host, mount)
                self.state(state)
                r = self.sh(SETUP, self.RUN, stdin="no\n")
                self.assertEqual("stay in" in r.out, stays, r)
                self.assertEqual("everything inside" in r.out, not stays, r)
                self.assertFalse(self.called(r, "pct stop") + self.called(r, "pct destroy"), r)

    def test_mount_goes_before_the_container(self):
        self.installed()
        r = self.sh(SETUP, self.RUN, stdin="yes\n")
        acts = [c for c in r.calls if c.startswith(("pct stop", "pct set", "pct destroy"))]
        self.assertEqual(acts, ["pct stop 120", "pct set 120 -delete mp0", "pct destroy 120 --purge"], r)
        self.assertIn("THE-END", r.out)
        self.assertTrue((self.host / "config.yaml").exists())
        self.assertFalse((self.tmp / "root/.hermes-lxc-120.pw").exists())

    def test_refused_by_proxmox_is_never_called_removed(self):
        for how in ("lock: backup", "protection: 1", "locked", "keep"):
            with self.subTest(how):
                self.wipe()
                self.installed()
                for f in ("locked", "keep"):
                    (self.pve / f).unlink(missing_ok=True)
                if ":" in how:
                    self.conf.write_text(self.conf.read_text() + how + "\n")
                else:
                    (self.pve / how).touch()
                before = sorted(self.conf.read_text().splitlines())
                r = self.sh(SETUP, self.RUN, stdin="yes\n")
                self.assertEqual(r.rc, 1, r)
                self.assertNotIn("[ OK ] Container removed", r.text)
                self.assertTrue((self.tmp / "root/.hermes-lxc-120.pw").exists())
                self.assertEqual(sorted(self.conf.read_text().splitlines()), before)
                self.assertEqual((self.pve / "state").read_text(), "running\n")

    def test_deleting_logs_keeps_todays_and_reaches_the_end(self):
        self.installed()
        today = self.write("log/hermes-install-today.log")
        r = self.sh(SETUP, self.RUN, stdin="yes\ny\n")
        self.assertIn("THE-END", r.out, r)
        old = self.write("log/hermes-install-old.log")
        self.installed_again()
        self.sh(SETUP, self.RUN, stdin="yes\ny\n")
        self.assertEqual((today.exists(), old.exists()), (True, False))

    def installed_again(self):
        self.wipe()
        self.installed()
        self.state("running")


class Install(HermesCase):
    PRE = ('preflight() { :; }; run_data() { echo "data $*" >> "$STEPS"; case "$1" in reinstall) return 0;; '
           'detect) return "$DETECT";; attach) return 1;; esac; }; banner() { :; }; share_path() { :; }; '
           'menu() { CHOICE=OpenRouter; }; tg_connect() { :; }; ')

    def go(self, stdin, detect=10, code="", **kw):
        self.installed()
        kw["stubs"] = {"pveam": 'case "$1" in available) echo "system debian-12-standard_1.tar";; esac',
                       **kw.get("stubs", {})}
        r = self.sh(SETUP, self.PRE + code + 'action_install', stdin=stdin,
                    env={"STEPS": self.tmp / "steps", "DETECT": detect, "STORAGE": "x", "MEMORY": 1, "CORES": 1,
                         "SWAP": 1, "DISK": 1, "BRIDGE": "b", "TIMEZONE": "UTC"}, **kw)
        r.steps = (self.tmp / "steps").read_text().splitlines()
        return r

    def test_the_old_container_stays_until_everything_is_answered(self):
        for name, stdin, kw in (("no at Review", "reinstall\n\nlongenough\nn\n", {}),
                                ("Back at the data question", "reinstall\n", {"detect": 20}),
                                ("no key", "reinstall\n\n", {"detect": 11, "code": 'menu() { CHOICE="${NEXT:-OpenRouter}"; NEXT=Back; }; '}),
                                ("no template", "reinstall\n\nlongenough\ny\n", {"stubs": {"pveam": ""}})):
            with self.subTest(name):
                self.wipe()
                r = self.go(stdin, **kw)
                self.assertTrue(self.conf.exists(), r)
                self.assertFalse(self.called(r, "pct stop") + self.called(r, "pct create"), r)
                self.assertIn("data detect", r.steps)

    def test_yes_removes_the_old_one_then_creates(self):
        r = self.go("reinstall\n\nlongenough\ny\n")
        acts = [c.split()[1] for c in r.calls if c.startswith(("pct stop", "pct destroy", "pct create"))]
        self.assertEqual(acts, ["stop", "destroy", "create"], r)
        self.assertIn("data attach 120 ", r.steps)

    def test_a_container_that_cannot_be_deleted_is_not_doubled(self):
        (self.pve / "keep").touch()
        r = self.go("reinstall\n\nlongenough\ny\n")
        self.assertEqual((r.rc, self.called(r, "pct create")), (1, []), r)

    def test_container_id_comes_from_the_cluster(self):
        r = self.go("reinstall\n\nlongenough\ny\n", stubs={"pvesh": '[[ "$*" != *--vmid* ]] && echo 105'})
        self.assertTrue(self.called(r, "pct create 105 "), r)

    def test_start_fresh_is_handed_to_attach(self):
        r = self.go("reinstall\nkey\nn\n\nlongenough\ny\n", detect=11)
        self.assertIn("data attach 120 fresh", r.steps, r)

    def test_every_provider_sets_a_model(self):
        for name in ("Anthropic", "Google", "OpenAI", "OpenRouter"):
            with self.subTest(name):
                r = self.sh(SETUP, f'menu() {{ CHOICE={name}; }}; banner() {{ :; }}; choose_provider >/dev/null; '
                                   'echo "[$PROVIDER_MODEL]"', stdin="key\n", env={"GEMINI_MODEL": "g", "OPENAI_MODEL": "o"})
                self.assertRegex(r.out, r"^\[.+\]$", r)


class Update(HermesCase):
    # Docker with a tag, a running image and a "broken" list; every other command is logged only.
    DOCKER = r'''
tag="$PVE/tag" run="$PVE/run"
case "$1 ${2:-} ${3:-}" in
  "inspect -f "*) img="$(cat "$run")"; st="true false 0"; [[ -n "$img" ]] || exit 1
                  grep -qx "$img" "$PVE/broken" && st="true true $RANDOM"
                  case "$3" in *Config*) read -r a b _ <<<"$st"; echo "$img img:latest $a/$b";; *) echo "$st";; esac ;;
  "compose pull "*) [[ -z "$NEW" ]] || echo "$NEW" > "$tag"; [[ -n "$NEW" ]] ;;
  "compose up "*)  [[ "$(cat "$tag")" != noup ]] || { echo "" > "$run"; exit 1; }; cat "$tag" > "$run" ;;
  "tag old hermes-before-update") echo old > "$PVE/kept" ;;
  "image inspect "*) cat "$PVE/kept" 2>/dev/null || exit 1 ;;
  "tag hermes-before-update "*) echo old > "$tag" ;;
  "image prune "*) exit "${PRUNE:-0}" ;;
esac'''

    def update(self, new, broken="", running="old", **env):
        self.wipe()
        self.installed()
        for name, text in (("tag", "old"), ("run", running), ("broken", broken)):
            (self.pve / name).write_text(text + "\n")
        r = self.sh(SETUP, 'container_online() { :; }; ghb_remove() { :; }; dash_migrate() { :; }; run_llm() { :; }; '
                           'google_deps() { :; }; run_accounts() { :; }; run_data() { echo "data $*" > "$PVE/data"; return "${FIX:-0}"; }; action_update',
                    stubs={"docker": self.DOCKER}, env={"NEW": new, **env})
        return r, (self.pve / "run").read_text().strip()

    def test_a_working_version_stays_and_the_old_one_goes(self):
        r, run = self.update("new")
        self.assertEqual((r.rc, run), (0, "new"), r)
        self.assertTrue(self.called(r, "docker image prune"), r)

    def test_quick_replies_are_set_once(self):
        r, _ = self.update("new")
        for setting in ("streaming.enabled true", "auxiliary.compression.reasoning_effort none"):
            self.assertTrue(self.called(r, setting), (setting, r))
        self.assertTrue((self.ct / ".chat-defaults-3").exists())
        mark = self.write("mark", "")  # as on the next Update
        r, _ = self.update("newer", CHAT_DEFAULTS_MARK=mark, LINK_CARDS_MARK=mark, QUICK_MARK=mark)
        self.assertEqual((r.rc, self.called(r, "streaming.enabled")), (0, []), r)

    def test_permissions_are_repaired_and_a_failure_is_only_a_warning(self):
        for rc in (0, 1):
            with self.subTest(rc):
                r, run = self.update("new", FIX=rc)
                self.assertEqual((r.rc, run), (0, "new"), r)
                self.assertEqual((self.pve / "data").read_text(), "data fix 120 quiet\n", r)
                self.assertEqual("File permissions not repaired" in r.text, bool(rc), r)
                self.assertIn("Completed: updated", r.text)

    def test_a_failed_cleanup_is_still_an_update(self):
        self.assertEqual(self.update("new", PRUNE=1)[0].rc, 0)

    def test_a_version_that_keeps_restarting_is_taken_back(self):
        for new, broken in (("new", "new"), ("noup", "")):
            with self.subTest(new):
                r, run = self.update(new, broken)
                self.assertEqual((r.rc, run), (1, "old"), r)
                self.assertIn("still running", r.text)
                self.assertFalse(self.called(r, "prune"), r)

    def test_an_update_after_an_interrupted_one_can_still_go_back(self):
        (self.pve / "kept").write_text("old\n")
        r, run = self.update("newer", "new\nnewer", running="new")
        self.assertEqual((r.rc, run), (1, "old"), r)

    def test_never_says_running_when_nothing_runs(self):
        r, _ = self.update("new", "new\nold")
        self.assertEqual(r.rc, 1, r)
        self.assertNotIn("still running", r.text)

    def test_a_failed_download_leaves_the_old_version(self):
        r, run = self.update("")
        self.assertEqual((r.rc, run), (1, "old"), r)


class ConnectionTest(HermesCase):
    def smoke(self, reply):
        return self.sh(SETUP, 'hx() { shift; echo "Query: ${*: -1}"; %s; }; smoke_test 120' % reply)

    def test_the_question_is_not_taken_for_the_answer(self):
        r = self.smoke('echo "Error: HTTP 401 invalid x-api-key"; return 1')
        self.assertEqual((r.rc, "is working" in r.text), (1, False), r)

    def test_a_reply_passes(self):
        self.assertEqual(self.smoke('echo "Hermes-OK"').rc, 0)


class Shared(HermesCase):
    def test_a_different_folder_restarts_the_container(self):
        new, old = self.tmp / "new", self.tmp / "old"
        new.mkdir(), old.mkdir()
        self.installed()
        for mounted, reboots in ((old, 1), (new, 0)):
            with self.subTest(mounted=mounted.name):
                r = self.sh(SETUP, f'share_acl() {{ :; }}; share_skill() {{ :; }}; google_deps() {{ :; }}; share_on 120 "{new}"',
                            paths={"(mnt|media|srv)": "(tmp|mnt)"}, env={"SHARE_CT": mounted})
                self.assertEqual(len(self.called(r, "pct reboot")), reboots, r)

    def test_only_data_folders(self):
        for path in ("/etc", "/mnt", "/root"):
            with self.subTest(path):
                r = self.sh(SETUP, f'share_on 120 {path}')
                self.assertEqual((r.rc, self.called(r, "pct set")), (1, []), r)

    def test_share_path(self):
        for conf, want in (("mp0: /mnt/a,mp=/mnt/shared", "/mnt/a"), ("mp3: /mnt/a,mp=/mnt/shared,backup=0", "/mnt/a"),
                           ("mp0: /mnt/sec/apps/hermes,mp=/mnt/sec/apps/hermes", "")):
            with self.subTest(conf):
                self.conf.write_text(conf + "\n")
                self.assertEqual(self.sh(SETUP, 'share_path 120').out.strip(), want)


class Reads(HermesCase):
    def test_find_ctid(self):
        for conf, want in (("hostname: hermes\n", "120"), ("hostname: hermes2\n", ""),
                           ("hostname: web\n[old]\nhostname: hermes\n", "")):
            with self.subTest(conf):
                self.conf.write_text(conf)
                r = self.sh(SETUP, 'find_ctid')
                self.assertEqual((r.rc, r.out.strip()), (0, want), r)

    def test_fallback_model_in_any_order(self):
        for cfg, want in (("fallback_providers:\n  - provider: p\n    model: m\n", "m (p)"),
                          ("fallback_providers:\n  - model: m\n    provider: 'p'\n  - model: x\n    provider: y\n", "m (p)"),
                          ("fallback_providers:\n- provider: p\n  model: m\n- provider: y\n  model: x\n", "m (p)"),
                          ("fallback_model:\n  provider: p\n  model: m\nother:\n  model: z\n", "m (p)"),
                          ("fallback_providers: []\nmodel:\n  default: z\n", "")):
            with self.subTest(cfg):
                self.write("opt/data/config.yaml", cfg)
                self.assertEqual(self.sh(SETUP, 'backup_model_get 120').out.strip(), want)

    def test_status_survives_settings_without_a_provider(self):
        self.installed()
        for cfg in ("model: name\n", "model:\n  default: m\nfallback_providers:\n  - model: x\n"):
            with self.subTest(cfg):
                self.write("apps/hermes/config.yaml", cfg)
                r = self.sh(SETUP, 'ct_ip() { :; }; hx() { :; }; run_llm() { :; }; accounts_src() { return 1; }; LLM_PRE=; LLM_SRC=x; '
                                   'menu() { CHOICE=Back; }; banner() { :; }; ST_PASS=0; action_status; echo THE-END',
                            stubs={"docker": 'echo "Up 2 hours"'})
                self.assertIn("THE-END", r.out, r)
                self.assertNotIn("subscript", r.text)

    def head(self, uid):
        """The lines before the shared blocks, run as this user."""
        return SETUP.text.split("\n# --- Helpers", 1)[0].replace("$EUID", str(uid)).replace("exec > >(", ": > >(")

    def test_the_end_cleans_up_also_when_the_read_ahead_is_over(self):
        line = re.search(r"^trap '.*' EXIT$", SETUP.text, re.M)[0]
        (self.tmp / "cache").mkdir()
        r = self.sh(SETUP, f'tg_resume() {{ :; }}; HERMES_LLM_CACHE={self.tmp}/cache/llm; true & LLM_PRE=$!; wait\n{line}\nexit 0')
        self.assertEqual((r.rc, (self.tmp / "cache").exists()), (0, False), r)

    def test_another_user_reaches_the_root_check(self):
        no_log = self.write("file") / "log"  # cannot be made, as /var/log/... for another user
        for uid, out in ((1000, "sudo next\n"), (0, "")):
            with self.subTest(uid):
                p = subprocess.run(["bash", "-c", self.head(uid).replace("/var/log", str(no_log)) + "\necho sudo next"],
                                   text=True, capture_output=True)
                self.assertEqual(p.stdout, out, p)

    def test_the_log_is_private_and_kept(self):
        log = self.write("log/hermes-install-old.log", "old\n", 0o644)
        head = self.head(0).replace("/var/log", str(self.tmp / "log"))
        for _ in range(2):
            subprocess.run(["bash", "-c", head + '\necho line >>"$LOG_FILE"'], check=True)
        today = [f for f in log.parent.iterdir() if f != log and f.suffix == ".log"][0]
        self.assertEqual(today.read_text(), "line\nline\n")
        self.assertEqual({f.stat().st_mode & 0o777 for f in log.parent.iterdir()}, {0o600})


class HostFolder(HermesCase):
    def data(self, code, **kw):
        kw["env"] = {"MP_NEW": 0, "CACHE_DIRS": "cache home/.cache logs", "AUTOFIX_DIR": self.tmp / "af",
                     "AUTOFIX_CRON": self.tmp / "cron", **kw.get("env", {})}
        kw["stubs"] = {"setpriv": 'shift 5; exec "$@"', "du": 'echo "10 x"', **kw.get("stubs", {})}
        return self.sh(DATA, code, **kw)

    def disk_install(self):
        self.installed(on_host=False, mount=False)
        self.host.rmdir()

    def test_an_undone_move_takes_its_mount_off_again(self):
        for name, stubs in (("copy fails", {"rsync": "exit 11"}), ("not mounted", {"mountpoint": "exit 1"}),
                            ("start fails", {"docker": '[[ "$*" != "compose up"* ]] || exit 1'})):
            with self.subTest(name):
                self.wipe()
                self.disk_install()
                before = (self.conf.read_text(), (self.ct / "docker-compose.yml").read_text())
                r = self.data("data_move noask", stubs=stubs)
                self.assertEqual(r.rc, 1, r)
                self.assertEqual((self.conf.read_text(), (self.ct / "docker-compose.yml").read_text()), before, r)
                self.assertEqual((self.ct / "data/config.yaml").read_text(), "model:\n")
                self.assertFalse((self.ct / "data").is_symlink())

    def test_a_move_switches_the_folder_and_reports_the_new_container(self):
        self.disk_install()
        mark = self.tmp / "recreated"
        r = self.data("fix_perms() { :; }; data_move noask", env={"HERMES_RECREATED": mark},
                      stubs={"rsync": 'cp -a "${@: -2:1}." "${@: -1}"', "docker": '[[ "$1" != inspect ]] || echo true'})
        self.assertEqual((r.rc, mark.exists(), (self.ct / "data").is_symlink()), (0, True, True), r)
        self.assertIn(f"- {self.host}:/opt/data", (self.ct / "docker-compose.yml").read_text())
        self.assertIn("mp0:", self.conf.read_text())

    def test_google_libraries_come_back_after_a_move(self):
        r = self.sh(SETUP, 'DATA_SRC=\'touch "$HERMES_RECREATED"; exit 20\'; google_deps() { echo deps; }; rc=0; '
                           'run_data || rc=$?; DATA_SRC="exit 21"; run_data || echo "$rc $?"',
                    env={"HERMES_LLM_CACHE": self.tmp / "llm"})
        self.assertEqual(r.out, "deps\n20 21\n", r)

    def test_move_refuses_a_folder_in_use(self):
        self.installed(on_host=False, mount=False)
        self.write("apps/hermes/other", "x")
        r = self.data("data_move noask")
        self.assertEqual((r.rc, self.called(r, "pct set")), (1, []), r)

    def test_settings_knows_what_is_left_to_do(self):
        code = 'data_left 120; echo "$DATA_MOVE[$DATA_OLD]"'
        for on_host, old, want in ((True, False, "0[]"), (False, False, "1[]"), (True, True, "0[10]")):
            with self.subTest(want):
                self.wipe()
                self.installed(on_host=on_host)
                if old:
                    (self.ct / "data.pre-host-20260101-0000").mkdir(exist_ok=True)
                r = self.sh(SETUP, code, stubs={"du": 'printf "10\\tx\\n10\\ttotal\\n"'})
                self.assertEqual(r.out, want + "\n", r)

    def test_a_cancelled_move_says_so_and_moves_nothing(self):
        self.disk_install()
        r = self.data('rc=0; data_move || rc=$?; echo "$rc $_CANCELLED"', stdin="n\n")
        self.assertEqual(r.out.splitlines()[-1], "2 1", r)
        self.assertFalse(self.host.exists())

    def test_before_reinstall(self):
        for name, state, rc in (("on the host", {}, 0), ("stopped halfway", {"compose": False}, 0),
                                ("on disk", {"on_host": False}, 3), ("on disk, no mount", {"on_host": False, "mount": False}, 3)):
            with self.subTest(name):
                self.wipe()
                self.installed(**state)
                if name == "stopped halfway":
                    (self.ct / "data").unlink()
                self.assertEqual(self.data("before_reinstall", stdin="n\n").rc, rc)

    def test_start_fresh_moves_nothing_until_the_install_starts(self):
        self.write("apps/hermes/config.yaml", "model:\n")
        r = self.data('menu() { CHOICE="Start fresh"; }; detect', stubs={"mountpoint": "exit 1"})
        self.assertEqual((r.rc, [p.name for p in self.apps.iterdir()]), (11, ["hermes"]), r)
        self.conf.write_text("hostname: hermes\n")
        r = self.data("attach 120 fresh")
        self.assertEqual((r.rc, list(self.host.iterdir())), (0, []), r)
        old = [p for p in self.apps.iterdir() if p.name.startswith(".hermes-old-")]
        self.assertEqual([(p / "config.yaml").read_text() for p in old], ["model:\n"])

    def test_keep_data_moves_nothing(self):
        self.write("apps/hermes/config.yaml", "model:\n")
        self.conf.write_text("hostname: hermes\n")
        self.assertEqual(self.data('menu() { CHOICE="Keep data"; }; detect').rc, 10)
        self.assertEqual(self.data("attach 120").rc, 0)
        self.assertEqual([p.name for p in self.apps.iterdir()], ["hermes"])

    def test_detect_without_data(self):
        self.assertEqual(self.data("detect").rc, 11)

    def test_permissions_never_follow_a_link_out_of_the_folder(self):
        outside = self.write("outside/passwd", "root\n")
        for d in ("cache", "logs"):
            (self.host / d).mkdir(parents=True)
        (self.host / "cache/CACHEDIR.TAG").symlink_to(outside)
        (self.host / "home").symlink_to(self.tmp / "outside")
        (self.tmp / "outside/.cache").mkdir()
        self.write("apps/hermes/bin/tool", "#!/bin/sh\r\necho\r\n", 0o644)
        r = self.data(f"fix_perms {os.getuid()} quiet")
        self.assertEqual(outside.read_text(), "root\n", r)
        self.assertIn("Signature: 8a477f597d28d172789f06886806bc55\n", (self.host / "logs/CACHEDIR.TAG").read_text())
        self.assertEqual((self.host / "bin/tool").read_text(), "#!/bin/sh\necho\n")
        self.assertEqual((self.host / "bin/tool").stat().st_mode & 0o777, 0o700)
        # as the folder's owner, never as root
        st = self.host.stat()
        self.assertTrue(self.called(r, f"setpriv --reuid {st.st_uid} --regid {st.st_gid} --clear-groups"), r)

    def test_permissions_change_scripts_as_hermes_never_as_root(self):
        self.write("apps/hermes/bin/tool", "#!/bin/sh\r\necho\r\n", 0o644)
        self.write("apps/hermes/scripts/a b.py", "x\r\n")
        self.write("apps/hermes/scripts/notes.txt", "x\r\n")
        note = 'echo "${AS_HERMES:-root}: $*" >> "$WHO"; exec /bin/'
        who = self.tmp / "who"
        r = self.data(f"fix_perms {os.getuid()} quiet", env={"WHO": who},
                      stubs={"setpriv": 'shift 5; AS_HERMES=hermes exec "$@"', "sed": note + 'sed "$@"',
                             "head": note + 'head "$@"', "chmod": note + 'chmod "$@"'})
        by_root = [x for x in who.read_text().splitlines() if x.startswith("root: ")]
        self.assertEqual([x for x in by_root if "/bin" in x or "/scripts" in x], [], r)
        self.assertEqual((self.host / "scripts/a b.py").read_bytes(), b"x\n")
        self.assertEqual((self.host / "scripts/notes.txt").read_bytes(), b"x\r\n")
        self.assertEqual((self.host / "bin/tool").stat().st_mode & 0o777, 0o700)


if __name__ == "__main__":
    unittest.main()
