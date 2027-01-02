#!/usr/bin/env python3
# Purpose: Checks of report-pve.sh: masked secrets, honest health lines, timeouts and where the report is written
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_report_pve.py
# =============================================================================

import json
import os
import re
import subprocess
import time
import unittest

from harness import Script, TempCase

R = Script("apps/report-pve.sh")
KEYS = [v for v in ("_SECRET_LONG", "_SECRET_SHORT", "_SECRET_KEYS", "_SECRET_NAMES", "_PRUNE") if f"\n{v}=" in R.text]
X = "HIDEME"                     # every made-up secret holds this word, so any trace of it in the output is a leak
LONG = X + "7890123456789012345678"
# token shapes are put together here, so no scanner takes this file for a leak
TG = "123456789" + ":" + "AA" + "HIDEME" + "x" * 27
PEM = "-----BEGIN {0}PRIVATE" + " KEY-----", "-----END {0}PRIVATE" + " KEY-----"


def redact(*texts):
    """Each text through _redact on its own, in one run of the script."""
    code = "\n".join(f"_redact <<'EOT_{i}'\n{t}\nEOT_{i}\necho '@@@'" for i, t in enumerate(texts))
    r = R.run("export LC_ALL=C\n" + code, vars=KEYS)
    assert r.rc == 0 and not r.err, r
    return [t[:-1] for t in r.out.split("@@@\n")[:-1]]


class Redact(unittest.TestCase):
    def hidden(self, *texts):
        for text, out in zip(texts, redact(*texts)):
            with self.subTest(text):
                self.assertNotIn(X, out)

    def same(self, *texts):
        for text, out in zip(texts, redact(*texts)):
            with self.subTest(text):
                self.assertEqual(out, text)

    def test_setting_names(self):
        self.hidden(*(line.replace("#", X) for line in (
            "SECRET_KEY=#", "- AWS_SECRET_ACCESS_KEY=#", "N8N_ENCRYPTION_KEY=#", "SMTP_PASS: #", "DB_PASSWD=#",
            "OPENAI_API_KEY_1=#", "TS_AUTHKEY=#", "SECRET_KEY_BASE=#", "passphrase: #", "PrivateKey = #=",
            "PresharedKey = #=", 'psk="# wifi"', "GEMINI_KEY=#", "x GEMINI_KEY: #", "API_KEYS=#,#2", "LDAP_ROOTPW=#",
            "NEO4J_AUTH=neo4j/#", "Server=x;Uid=sa;Pwd=#;", "Invalid API key: #", "requirepass #", "PASSWORD=ab#cd ef #",
            "//nas/x /mnt cifs user=u,pass=#,uid=0 0 0", "//nas/x /mnt cifs user=u%#,uid=0 0 0", "//nas/x /mnt cifs username=u,password=#,uid=0 0 0")))

    def test_anywhere_in_a_line(self):
        self.hidden(*(line.replace("#", X) for line in (
            'export DB_PASSWORD="# x"', 'docker run -e DB_PASSWORD="# x" img', "run -e DB_PASSWORD=ab)#,c img",
            "Dec 25 10:00:00 pve app[1]: login error password: #", "err password: ab,#", "err password: it's#",
            "error: {'password': '#', 'api_key': '#2'}", '{"password": "ab\\"#", "a": 1}',
            '{\\"password\\":\\"#\\"}', '{"a": {"accessToken": "#", "clientSecret":"#"}}',
            "mcp: {url: x, api_key: #}", 'x {"api_keys": ["#", "#2"]}', '{"auths":{"ghcr.io":{"auth":"#"}}}',
            'x password: "cut # off here', '{"name": "API_KEY", "value": "#"}',
            "\theader name=X-Thing,value=#", 'curl -H "X-Api-Key: #" http://x')))

    def test_headers(self):
        basic = "TEVBSzpwYXNz"
        self.hidden(*(line.replace("#", X) for line in (
            "Authorization: Bearer #12345", "x authorization: bearer #12345", "got bearer #12345",
            '{\\"Authorization\\": \\"Bearer #12345\\"}', "x Authorization: Basic #", 'x "Cookie: a=#; b=#2" y')))
        self.assertNotIn(basic, redact("x Basic " + basic)[0])

    def test_command_lines(self):
        self.hidden(*(line.replace("#", X) for line in (
            "llama-server --api-key # --port 1", "llama-server --api-key '# a' --port 1", "restic --password #",
            "x --db-password=#", "x -password #", 'command: ["--token", "#"]', "['serve', '--api-key','#']",
            "sshpass -p # ssh", "mysqldump -u root -p# db", "curl -s -u admin:# http://x")))

    def test_links(self):
        self.hidden(*(line.replace("#", X) for line in (
            "redis://:#@redis:6379/0", "postgres://u:#@db/x", "postgres://u:p@#@db/x", "postgres://u:p/#@db/x",
            "https://u:12345#@h/x", "https://x/sse?key=#", "https://x/?a=1&code=#", "https://x/?X-Amz-Signature=#",
            "https://hooks.slack.com/services/T0/B0/#", "https://discord.com/api/webhooks/123/#",
            "https://ha.example/api/webhook/#")), f"https://{LONG}@github.com/x", f"https://{LONG}:x@github.com/x")

    def test_known_tokens(self):
        heads = ("gho_", "ghp_", "github_pat_", "sk-ant-api03-", "sk-proj-", "AIza" + "x" * 9, "xoxb-", "xapp-1-", "glpat-",
                 "tskey-auth-", "hf_", "gsk_", "ya29.", "1//0", "GOCSPX-", "npm_" + "x" * 9, "nvapi-", "tvly-", "ntn_", "eyJhbGci.eyJ")
        self.hidden(*(f"got {h}{LONG} here" for h in heads), "eyJhbGciOiJIUzI1NiJ9.eyJ" + X + ".abc",
                    "admin:$apr1$" + X + "$abcdef", "- x=admin:$$2y$$05$$" + X + "abcdef")

    def test_telegram(self):
        self.hidden(f"auth failed for {TG}", f"POST https://api.telegram.org/bot{TG}/getUpdates 500",
                    f"bot{TG.replace(':', '%3A')}/x", "auth failed for N:" + TG.split(":")[1])

    def test_private_keys(self):
        for kind in ("", "RSA ", "OPENSSH "):
            a, b = (p.format(kind) for p in PEM)
            key = f"{a}\n{LONG}\n{X}==\n{b}"
            outs = redact(key + "\nnext: 1", "private_key: |\n  " + key.replace("\n", "\n  ") + "\nnext: 1",
                          "\n".join("Dec 25 pve app[1]: " + line for line in key.split("\n")) + "\nnext: 1")
            for out in outs:
                self.assertNotIn(X, out)
                self.assertTrue(out.endswith("next: 1"), out)
        a, b = (p.format("") for p in PEM)
        out = redact(f"x '{a}\\n{X}\\n{b}\\n' tail")[0]
        self.assertNotIn(X, out)
        self.assertIn("tail", out)

    def test_a_key_without_its_end_does_not_swallow_the_rest(self):
        out = redact(PEM[0].format("") + f"\n{LONG}{LONG}\nDisk is full\nswap: 2G")[0]
        self.assertNotIn(X, out)
        self.assertIn("Disk is full\nswap: 2G", out)

    def test_yaml_values_on_the_next_lines(self):
        for text in (f"api_key: |\n  {X}\n\n  {X}\nnext: 1", f"a:\n  api_key: >-  # note\n    {X}\n  next: 1",
                     f"password:\n  {X}\nnext: 1", f"api_keys:\n- {X}\n- {X}2\nnext: 1",
                     f"command:\n  - --api-key\n  - {X}\n  - next: 1", f"env:\n  - name: API_KEY\n    value: {X}\nnext: 1"):
            with self.subTest(text):
                out = redact(text)[0]
                self.assertNotIn(X, out)
                self.assertTrue(out.endswith("next: 1"), out)

    def test_quoted_values_over_several_lines(self):
        a, b = (p.format("") for p in PEM)      # both ways PyYAML writes a key with line ends in it
        double = f'  private_key: "{a}\\n{LONG}\\n\\\n    {LONG}\\n\\\n    {b}\\n"'
        single = f"  private_key: '{a}\n\n    {LONG}\n\n    {b}\n\n    '"
        for text in (double, single, double.replace("private_key", "FOO"), f'  password: "a\n    {X}"'):
            with self.subTest(text):
                out = redact(text + "\n  next: 1\nlast: 2")[0]
                self.assertNotIn(X, out)
                self.assertTrue(out.endswith("  next: 1\nlast: 2"), out)

    def test_list_items(self):
        out = redact(f"- api_key: |\n    {X}\n  next: 1", f'[\n  "--api-key",\n  "{X}",\n  "--port"\n]')
        self.assertEqual(out[0], "- api_key: <redacted>\n  next: 1")
        self.assertNotIn(X, out[1])
        self.assertTrue(out[1].endswith('"--port"\n]'), out[1])
        self.same("- token\n- PASSWORD_FILE=/run/pw\n- 4096", "- --token\n- --port\n- 1")

    def test_wifi(self):
        self.hidden(f"\twpa-psk {X}", f'\twpa-psk "{X} {X}"', f'  password: "{X}"')

    def test_ordinary_lines_stay(self):
        self.same(*"""max_tokens: 4096
tokens: 4096, prompt_tokens=100
20 tokens ( 5.0 ms per token, 200.10 tokens per second), 45.2 tokens/sec
net0: virtio=BC:24:11:AA:BB:CC,bridge=vmbr0,firewall=1
hostpci0: 0000:01:00,pcie=1
passwordauthentication no
permitrootlogin without-password
/dev/disk/by-id/ata-disk-by-uuid-name-long-name-thing
task-runner-service-long-name.service enabled
http://192.0.2.1:8080/v1/models
http://192.0.2.1:4873/@scope/pkg
https://github.com/therepos/proxmox/raw/main/apps/report-pve.sh
endpoint: http://localhost:11434 user@host
sshd[12]: pam_unix(sshd:auth): authentication failure; logname= uid=0 euid=0 tty=ssh ruser=
sudo[1]: root : TTY=pts/0 ; PWD=/root ; USER=root ; COMMAND=/usr/bin/apt update
cat: /root/.cloudflared/token: No such file or directory
open /etc/x/password: permission denied
Basic authentication is required, not bearer authentication
VGA compatible controller: NVIDIA Corporation AD102 [GeForce RTX 4090]
Model Number: Samsung SSD 990 PRO 2TB
image: ghcr.io/ggml-org/llama.cpp:server-cuda-b4500
Qwen3-Coder-30B-A3B-Instruct-Q4_K_M.gguf
proxmox-kernel-6.8: 6.8.12-4
Date: 2026-12-25 06:14:00
bypass=1 compass: north
API_KEY DB_PASSWORD TELEGRAM_BOT_TOKEN
/etc/pve/priv/token.cfg      600   root      API token secrets
password_file: /run/secrets/x
api_key_env: OPENAI_API_KEY
wpa-key-mgmt WPA-PSK WPA-EAP
Key: value
docker run --user 1000:1000 -p 8080:80 img
exit code=1, signal=9
2 passed, 1 warning, 1 failed
sha256:9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08""".split("\n"),
                  "secrets:\n  - db_password\nauth:\n  mode: oauth", "credentials:\n  file: /root/x\n  user: me")


class SecretLocations(TempCase):
    def names(self, text):
        return R.run(f"_secret_names_in '{self.write('f.env', text)}'", vars=KEYS).out.split()

    def test_names_never_values(self):
        got = self.names(f"SECRET_KEY={X}\nexport AWS_SECRET_ACCESS_KEY='{X}'\nN8N_ENCRYPTION_KEY: {X}\nSMTP_PASS={X}\n"
                         f"DB_PASSWD={X}\nTS_AUTHKEY={X}\nAPP_TOKEN=\"{X} b\"\nexport pass={X}\n")
        self.assertEqual(got, ["SECRET_KEY", "AWS_SECRET_ACCESS_KEY", "N8N_ENCRYPTION_KEY", "SMTP_PASS", "DB_PASSWD",
                               "TS_AUTHKEY", "APP_TOKEN", "pass"])

    def test_empty_switches_and_references_are_left_out(self):
        self.assertEqual(self.names('A_TOKEN=\nB_TOKEN=""\nc_token: true\nD_PASSWORD=${D}\nTIMEOUT=30\nBYPASS=x\n'), [])

    def test_token_files_of_hermes_and_firefly(self):
        apps = self.tmp / "apps"
        files = ("hermes/data/google_token.json", "hermes/data/google_client_secret.json", "firefly3/secrets/app_key",
                 "hermes/data/google_accounts/mum.json", "hermes/data/secrets/github_app.pem",
                 "firefly3/import-bankstatement/firefly-token")
        for f in files + ("hermes/data/google_accounts/mum.rules", "hermes/data/cron/jobs.json"):
            self.write("apps/" + f, X)
        r = R.run("set +e; _secret_files", vars=KEYS, paths={
            "find /root /opt /srv /home /mnt/sec/apps": f"find {apps}", "find /opt /srv /home /mnt/sec/apps": f"find {apps}",
            "find /root /etc": f"find {self.tmp}/no", "find /root": f"find {self.tmp}/no", "find /etc": f"find {self.tmp}/no",
            "/root/.ssh/* /home/*/.ssh/*": f"{self.tmp}/no"})
        self.assertEqual(sorted(line.split()[0] for line in r.out.splitlines()), sorted(f"{apps}/{f}" for f in files), r)
        self.assertNotIn(X, r.out)


class GuestConfigs(TempCase):
    def test_notes_are_left_out(self):
        qm = 'case "$1" in list) echo H; echo "100 vm running";; config) printf "cores: 2\\ndescription: Login%%3A admin%%0A' \
             f'Password%%3A {X}%%0A\\nmemory: 4096\\n";; esac'
        r = R.run("set +e; sec_guest_configs", vars=KEYS, stubs={"qm": qm, "pct": "exit 0"})
        self.assertNotIn(X, r.out)
        self.assertRegex(r.out, r"cores: 2\ndescription: .+\nmemory: 4096")

    def test_a_failing_config_is_said(self):
        r = R.run("set +e; sec_guest_configs", vars=KEYS, stubs={
            "qm": '[ "$1" = list ] && printf "H\\n100 vm running\\n" || exit 1', "pct": "exit 1"})
        self.assertIn("(config unavailable)", r.out)
        self.assertIn("(pct unavailable)", r.out)


class HostHealth(TempCase):
    QUIET = {c: "exit 0" for c in ("pveversion", "qm", "pct", "systemctl", "df", "lvs", "lsblk", "smartctl", "zpool", "uptime")}

    def summary(self, jobs):
        pve = self.tmp / "pve"
        pve.mkdir(exist_ok=True)
        if jobs is not None:
            self.write("pve/jobs.cfg", jobs)
        return R.run("set +e; pending_reboot() { return 1; }; sec_summary", stubs=self.QUIET, paths={"/etc/pve": pve}).out

    def test_backup_jobs(self):
        on, off = "vzdump: a\n\tschedule 02:00\n\tenabled 1\n\n", "vzdump: b\n\tenabled 0\n\tstorage local\n\n"
        for jobs, issue in ((on, False), ("vzdump: a\n\tschedule 1\n", False), (off + on, False), (on + off, False),
                            (off, True), (off + off, True), (None, True), (off + "realm-sync: x\n\tenabled 1\n", True)):
            with self.subTest(jobs):
                out = self.summary(jobs)
                self.assertEqual("vzdump backup job" in out, issue, out)
                self.assertEqual("No issues detected" in out, not issue, out)

    def test_task_list_holds_only_failures(self):
        line = "UPID:pve:0000{}:0B:65B9A3F0:vzdump:100:root@pam: 65B9A3F1 {}\n"
        self.write("tasks/index", line.format(0, "job errors") + "".join(line.format(i, "OK") for i in range(1, 30)))
        r = R.run("set +e; sec_logs", vars=KEYS, stubs={"journalctl": "exit 0"}, paths={"/var/log/pve": self.tmp})
        self.assertIn("job errors", r.out)
        self.assertNotIn(" OK\n", r.out)

    def test_a_token_in_the_journal_is_hidden_in_both_lists(self):
        for name in ("sec_logs", "guest_logs"):
            with self.subTest(name):
                r = R.run(f"set +e; {name} | _redact", vars=KEYS,
                          stubs={"journalctl": f'[ "$2" != 3 ] || echo "2026-12-25T10:00:00 pve app[12]: auth failed for {TG} 500"'})
                self.assertNotIn(X, r.out)
                self.assertEqual(r.out.count("auth failed for"), 2, r)

    def test_upgrades(self):
        lists = self.tmp / "lists"
        lists.mkdir()
        run = lambda apt: R.run("set +e; _apt_upgrades", stubs={"apt": apt}, paths={"/var/lib/apt/lists": lists}).out
        self.assertNotIn("up to date", run('echo "Listing..."'))
        self.write("lists/x_Packages", "")
        self.assertIn("up to date", run('echo "Listing..."'))
        self.assertNotIn("up to date", run("exit 100"))
        self.assertEqual(run('echo "Listing..."; echo "foo/stable 2 amd64"'), "foo/stable 2 amd64\n")


class GuestHealth(TempCase):
    VGA = "00:02.0 VGA compatible controller: Device 1234:1111 (rev 02)\n\tKernel driver in use: bochs-drm\n"
    NV = "01:00.0 3D controller: NVIDIA Corporation GA102 (rev a1)\n\tSubsystem: x\n"
    DRIVER = "\tKernel driver in use: nvidia\n"

    def summary(self, pci="", **stubs):
        quiet = {c: "exit 0" for c in ("systemctl", "df", "free", "apt", "timedatectl", "sshd", "uptime", "hostname", "nproc")}
        quiet |= {"lspci": f"cat <<'E'\n{pci}E", "timedatectl": "echo yes", "systemd-detect-virt": '[ "$1" = -c ] && echo none || echo kvm'}
        head = "set +e; pending_reboot() { return 1; }; has() { [[ \" $HAVE \" == *\" $1 \"* ]]; };"
        r = R.run(f"{head} guest_summary", stubs=quiet | {k.replace("_", "-"): v for k, v in stubs.items()},
                  env={"HAVE": " ".join(k.replace("_", "-") for k in stubs)}, paths={"/etc/ssh/": f"{self.tmp}/"})
        return [line for line in r.out.splitlines() if line.startswith(("!!", "No issues"))]

    def test_gpu(self):
        works, broken = 'echo "GPU 0: x"', "echo failed; exit 9"
        ok = ["No issues detected by the automated checks."]
        self.assertEqual(self.summary(self.VGA), ok)
        self.assertEqual(self.summary(self.VGA + self.NV + self.DRIVER, nvidia_smi=works), ok)
        for pci in (self.VGA + self.NV, self.NV + self.VGA):
            self.assertEqual(len(self.summary(pci, nvidia_smi=broken)), 2)
        got = self.summary(self.VGA + self.NV + self.DRIVER, nvidia_smi=broken)
        self.assertEqual(len(got), 1)
        self.assertIn("NVIDIA", got[0])

    def test_docker(self):
        self.assertIn("Docker", self.summary(docker="exit 1")[0])
        self.assertIn("db is Exited", self.summary(docker='[ "$1 $2" = "ps -a" ] && echo "db Exited (1)"; exit 0')[0])


class Hermes(TempCase):
    def test_errors_on_stderr_are_shown_and_masked(self):
        self.write("data/config.yaml", "model:\n  default: x\n")
        r = R.run("set +e; guest_hermes | _redact", vars=KEYS + ["HERMES_DATA"], paths={"/opt/hermes/data": self.tmp / "data"},
                  stubs={"docker": f'[ "$1" != logs ] || {{ echo "INFO chat"; echo "ERROR POST /bot{TG}/x failed" >&2; }}',
                         "mountpoint": "exit 1"})
        tail = r.out.split("Warnings and errors")[1]
        self.assertIn("ERROR POST /bot", tail)
        self.assertNotIn(X, tail)
        self.assertNotIn("chat", tail)

    def test_model_folders_without_home(self):
        r = R.run("unset HOME; " + R.text.split("export LC_ALL=C\n")[1].split("\n# --- Helpers")[0] + "\nguest_llm",
                  stubs={"du": "echo 1G"}, paths={"/root/": f"{self.tmp}/", "/usr/share/ollama": self.tmp, "/mnt/sec/apps": self.tmp})
        self.assertEqual(r.rc, 0, r)
        self.assertIn("Model storage", r.out)

    def test_server_state_works_on_old_python(self):
        # Python before 3.12 has no f-string that reuses its own quotes
        for part in R.func("guest_llama").split("python3 -c '")[1:]:
            self.assertNotRegex(part.split("\n' ")[0], r'f"[^"\n]*\{[^}"\n]*"')


class Guests(TempCase):
    HEAD = "==================== GUEST REPORT: x ====================\n"
    END = "\n==================== END OF REPORT ====================\n"
    FINE = "No issues detected by the automated checks.\n"

    def row(self, text):
        return R.run(f"_guest_row 'LXC 101 a' '{self.write('g.txt', text)}'").out

    def test_no_issues_only_after_a_finished_check(self):
        self.assertIn("no issues", self.row(self.HEAD + self.FINE + self.END))
        for text in (self.HEAD, self.HEAD + "(timed out after 1s)" + self.END, self.HEAD + self.FINE):
            self.assertRegex(self.row(text), "—  report is not complete")
        self.assertIn("2 issue(s)", self.row(self.HEAD + "!! a\n!! b\n" + self.END))

    def report(self, answer):
        f = self.tmp / "out"
        r = R.run(f"SELF_SRC=x; SECTION_TIMEOUT=1; _guest_report VM 100 '{f}'", vars=["_guest_cmd"],
                  stubs={"qm": f"cat >/dev/null; cat '{self.write('a', answer)}'"})
        return r.rc, f.read_text()

    def test_answer_of_the_guest_agent(self):
        self.assertEqual(self.report(json.dumps({"out-data": self.HEAD})), (0, self.HEAD))
        rc, text = self.report(json.dumps({"out-data": self.HEAD, "out-truncated": 1}))
        self.assertEqual(rc, 0)
        self.assertIn("truncated", text)
        for bad in ("", "not json", "{}"):
            self.assertEqual(self.report(bad)[0], 1)

    def test_the_guest_half_sends_its_report_even_when_it_is_cut_off(self):
        script = R.text
        for old, new in WholeRun.CUT.items():
            script = script.replace(old, new)
        cut = script.replace('    : "OS" ', '    kill -9 $$ #', 1)
        self.assertNotEqual(cut, script)
        for text, whole in ((script, True), (cut, False)):
            with self.subTest(whole):
                src, f = self.write("src", text), self.tmp / "out"
                r = R.run(f"SELF_SRC=$(cat '{src}'); SECTION_TIMEOUT=5; _guest_report CT 101 '{f}'", vars=["_guest_cmd"],
                          stubs={"pct": 'shift 3; exec "$@"', "hostname": "echo box", "systemd-detect-virt": "echo lxc"})
                self.assertEqual(r.rc, 0, r)
                self.assertTrue(f.read_text().startswith(self.HEAD[:33]), f.read_text())
                self.assertEqual("END OF REPORT" in f.read_text(), whole)

    def test_status_that_does_not_answer_is_not_called_stopped(self):
        pct = 'case "$1" in list) printf "H\\n101 x\\n102 x\\n";; config) echo "hostname: a$2";; ' \
              'status) [ "$2" = 101 ] && echo "status: stopped" || exit 1;; esac'
        r = R.run("GUEST_ROWS=(); _self_src() { echo guest_report; }; run_guest_reports; printf '%s\\n' \"${GUEST_ROWS[@]}\"",
                  stubs={"pct": pct, "qm": "exit 1"})
        self.assertIn("LXC 101 a101  —  skipped: not running", r.out)
        self.assertRegex(r.out, "LXC 102 a102  —  skipped: no answer")
        self.assertIn("qm list failed", r.out)


class Sections(TempCase):
    def collect(self, code, limit=1):
        head = f"OUT='{self.tmp}/out'; _WORKDIR='{self.tmp}'; SECTION_TIMEOUT={limit}; : >\"$OUT\"; "
        t = time.monotonic()
        r = R.run(head + code, vars=[*KEYS, "_SEC_N"], timeout=20)
        return r, (self.tmp / "out").read_text(), time.monotonic() - t

    def test_result_is_noted(self):
        r, out, _ = self.collect(f"a() {{ echo one; echo TOKEN={X}; }}; b() {{ echo two; return 3; }}; collect A a; collect B b", 20)
        self.assertEqual(r.rc, 0, r)
        self.assertRegex(out, r"== A ==+\none\nTOKEN=<redacted>\n\n=+ B =+\ntwo\n\(unavailable or command failed\)")

    def test_a_hanging_section_ends_with_everything_it_started(self):
        mark = f"30.{os.getpid()}"
        r, out, took = self.collect(f"a() {{ echo start; sleep {mark} | cat; }}; collect A a; echo end")
        self.assertIn("start\n(timed out", out)
        self.assertTrue(r.out.endswith("end\n"), r)
        self.assertLess(took, 10)      # the output closes at once, not when the sleep ends
        self.assertEqual(subprocess.run(["pgrep", "-f", f"^sleep {mark}"], capture_output=True, text=True).stdout, "")

    def test_what_ignores_a_polite_stop_is_killed(self):
        mark = f"31.{os.getpid()}"
        r, out, took = self.collect(f"a() {{ trap '' TERM; echo start; sleep {mark}; sleep {mark}; }}; collect A a; echo end")
        self.assertIn("start\n(timed out", out)
        self.assertLess(took, 10)
        self.assertEqual(subprocess.run(["pgrep", "-f", f"^sleep {mark}"], capture_output=True, text=True).stdout, "")

    def test_failed_masking_costs_one_section_not_the_report(self):
        r, out, _ = self.collect(f"eval \"real$(declare -f _redact)\"; _redact() {{ return 2; }}; collect A echo {X}; "
                                 "_redact() { real_redact; }; collect B echo two", 20)
        self.assertEqual(r.rc, 0, r)
        self.assertNotIn(X, out)
        self.assertRegex(out, r"== A ==+\n\(masking failed.*\)\n\n=+ B =+\ntwo\n")

    def test_memo(self):
        r = R.run(f"_WORKDIR='{self.tmp}'; SECTION_TIMEOUT=5; for i in 1 2; do _memo foo a && rc=0 || rc=$?; echo $rc; done",
                  stubs={"foo": "echo out; echo err >&2; exit 4"})
        self.assertEqual((r.out, r.err, r.calls), ("out\n4\n" * 2, "err\n" * 2, ["foo a"]))

    def test_memo_gives_up_on_a_command_that_hangs(self):
        t = time.monotonic()
        r = R.run(f"_WORKDIR='{self.tmp}'; SECTION_TIMEOUT=1; _memo foo || echo rc=$?; f() {{ echo fn; }}; _memo f",
                  stubs={"foo": "exec sleep 30"})
        self.assertEqual(r.out, "rc=124\nfn\n", r)
        self.assertLess(time.monotonic() - t, 10)
        r = R.run(f"_WORKDIR='{self.tmp}'; SECTION_TIMEOUT=1; _memo bar || echo stopped",
                  stubs={"bar": "trap '' TERM; for i in {1..40}; do sleep 0.5; done"}, timeout=15)
        self.assertEqual(r.out, "stopped\n", r)


class WholeRun(TempCase):
    """The script from start to end, with its sections left out: they would read the real machine."""
    CUT = {"$EUID -ne 0": "0 -ne 0", '\ncollect "': '\n: "', '\n    collect "': '\n    : "'}
    ENV = {"GUEST_REPORTS": "0"}
    NOW = "20261231-1435"
    HOST = {"date": f'if [ "$*" = +%Y%m%d-%H%M ]; then echo "${{NOW:-{NOW}}}"; else exec /usr/bin/date "$@"; fi',
            "pveversion": "exit 0", "hostname": "echo box", "sudo": "exit 9", "wget": "exit 9", "curl": "exit 9"}

    def go(self, *args, env=None, stubs=None):
        env = {"REPORT_DIR": str(self.tmp / "shared"), **self.ENV, **(env or {})}
        (self.tmp / "shared").mkdir(exist_ok=True)
        return R.main(*args, stubs={**self.HOST, **(stubs or {})}, env=env, paths=self.CUT)

    def test_report_replaces_the_old_one_and_keeps_its_mode(self):
        f = self.write("shared/report-box-20261231-1435.txt", "old", mode=0o600)
        r = self.go()
        self.assertEqual(r.rc, 0, r)
        self.assertIn("END OF REPORT", f.read_text())
        self.assertEqual(f.stat().st_mode & 0o777, 0o600)
        self.assertEqual(os.listdir(self.tmp / "shared"), ["report-box-20261231-1435.txt"])

    def test_the_newest_five_stay_with_the_mode_of_the_last(self):
        other = ("report-box.txt", "report-box-2-20250101-0000.txt", "report-gpu-box-20250101-0000.txt")
        for name in other:
            self.write(f"shared/{name}", "x", mode=0o600)
        for day in range(1, 8):
            self.assertEqual(self.go(env={"NOW": f"202701{day:02}-0900"}).rc, 0)
        mine = [f"report-box-202701{d:02}-0900.txt" for d in range(3, 8)]
        self.assertEqual(sorted(os.listdir(self.tmp / "shared")), sorted([*other, *mine]))
        self.assertEqual({(self.tmp / "shared" / f).stat().st_mode & 0o777 for f in mine}, {0o600})

    def test_a_file_the_caller_named_is_kept_as_named(self):
        for day in range(1, 8):
            self.write(f"shared/report-box-202601{day:02}-0900.txt")
        self.assertEqual(self.go(str(self.tmp / "shared/mine.txt")).rc, 0)
        self.assertEqual(len(os.listdir(self.tmp / "shared")), 8)

    def test_a_planted_link_is_replaced_not_followed(self):
        for args in ((), ("guest",)):
            with self.subTest(args):
                victim, out = self.write("victim", "precious"), self.write("shared/report-box-20261231-1435.txt")
                out.unlink()
                out.symlink_to(victim)
                r = self.go(*args)
                self.assertEqual(r.rc, 0, r)
                self.assertEqual(victim.read_text(), "precious")
                self.assertFalse(out.is_symlink())
                self.assertIn("REPORT", out.read_text())

    def test_a_failed_save_keeps_the_last_report(self):
        f = self.write("shared/report-box-20261231-1435.txt", "old")
        r = self.go(stubs={"mv": "exit 1"})
        self.assertNotEqual(r.rc, 0)
        self.assertEqual(f.read_text(), "old")
        self.assertEqual(os.listdir(self.tmp / "shared"), ["report-box-20261231-1435.txt"])

    def test_output_to_the_terminal_still_works(self):
        r = self.go("/dev/stdout")
        self.assertEqual(r.rc, 0, r)
        self.assertIn("END OF REPORT", r.out)
        self.assertTrue(os.path.exists("/dev/stdout"))

    def test_options_write_no_file(self):
        for args, rc in ((("--help",), 0), (("-h",), 0), (("guest", "--help"), 0), (("--nope",), 1)):
            with self.subTest(args):
                r = self.go(*args)
                self.assertEqual(r.rc, rc, r)
                self.assertNotIn("Writing", r.out)
                self.assertEqual(os.listdir(self.tmp / "shared"), [])

    def test_guests_are_collected(self):
        pct = 'case "$1" in list) printf "H\\n101 running\\n102 running\\n";; config) echo "hostname: ct$2";; ' \
              'status) echo "status: running";; exec) [ "$2" = 101 ] || { cat >/dev/null; exit 1; }; shift 3; exec "$@";; esac'
        r = self.go(env={"GUEST_REPORTS": "1"}, stubs={"pct": pct, "systemd-detect-virt": "echo lxc"})
        self.assertEqual(r.rc, 0, r)
        text = (self.tmp / "shared/report-box-20261231-1435.txt").read_text()
        self.assertIn("GUEST: LXC 101 ct101 ", text)
        self.assertIn("GUEST REPORT: ", text)
        self.assertIn("LXC 102 ct102: no report came back", r.err)

    def test_guest_lists_that_hang_do_not_stop_the_run(self):
        t = time.monotonic()
        r = self.go(env={"GUEST_REPORTS": "1", "SECTION_TIMEOUT": "1"}, stubs={"pct": "exec sleep 30", "qm": "exit 0"})
        self.assertEqual(r.rc, 0, r)
        self.assertLess(time.monotonic() - t, 15)
        self.assertIn("END OF REPORT", (self.tmp / "shared/report-box-20261231-1435.txt").read_text())


class OtherPythons(unittest.TestCase):
    def test_embedded_python_compiles(self):
        for code in re.findall(r"python3 -c '\n(.*?)\n' ", R.text, re.S):
            compile(code, "report-pve.sh", "exec")


if __name__ == "__main__":
    unittest.main()
