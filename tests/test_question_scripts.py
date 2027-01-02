#!/usr/bin/env python3
# Purpose: Press Back and Esc at a question of every script that asks one: nothing changes, and the script goes on
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_question_scripts.py
# =============================================================================

import re
import unittest

from harness import ROOT, Script, TempCase

# Commands that change something; a question left with Back or Esc runs none of them
CHANGES = ("qm", "pct", "pvesh", "pvesm", "systemctl", "docker", "umount", "mount", "useradd", "usermod", "groupadd", "smbpasswd",
           "curl", "wget", "ssh", "rm", "mv", "cp", "crontab", "sed", "tee", "update-grub", "mkfs.ext4", "fuser", "visudo", "git")
READS = re.compile(r"(?:qm|pct) (?:status|config|list|listsnapshot)\b|systemctl (?:is-|show)|docker (?:ps|inspect)|findmnt|sed -[nE]|git ls")
# script: [(text of the question, code, options of Script.run)]; before= are the questions to answer first
ASKS = {
    "hermes-accounts": [
        ("GitHub username of the owner:", "github_ready() { :; }; github_read() { :; }; EXISTING_CTID=100; GH_OPEN=''; GH_OWNER=''; action_github_connect", {}),
        ("Disconnect Sam from Hermes? [y/N]:", "G_NAMES=(sam); declare -A G_STATE=([sam]=CONNECTED); OWN=x; google_label() { echo Sam; }; google_name() { echo sam; }\n"
         "choose_long() { CHOICE=Sam; if (( ${n:-0} )); then CHOICE=Back; fi; n=1; }; google_disconnect", {})],
    "hermes-data": [
        ("first? [Y/n]:", "on_host() { false; }; data_mp() { :; }; EXISTING_CTID=100; HOST_DATA=/mnt/x; menu_leave() { exit 20; }; before_reinstall", {})],
    "hermes-llm": [
        ("Paste the Groq API key (typing is hidden):", "declare -A KEYS=(); EXISTING_CTID=100; key_enter groq Groq GROQ_API_KEY groq.com", {}),
        ("Stop the local model server? [y/N]:", "roles_read() { :; }; R_MAIN_P=x; llm_server_toggle 200 on", {})],
    "hermes-sandbox": [
        ("Type 'yes' to confirm:", "detect_host() { :; }; find_vmid() { echo 200; }; detect_hermes_soft() { :; }; load_existing() { :; }; VM_NAME=box; CTID=''; action_uninstall", {})],
    "pve-drivemount": [
        ("Type 'yes' to unmount and remove /mnt/usb:", "EXISTING_MAP=('/mnt/usb|usb'); menu() { CHOICE=/mnt/usb; }; findmnt() { :; }; unmount_drive", {})],
    "pve-gpu": [("Proceed? [y/N]:", "NONINTERACTIVE=0; prompt_yn 'Proceed?'", {})],
    "pve-smb": [
        ("New username:", "pkg_installed() { :; }; _MENU_FROM=x; SMB_PASS=''; server_adduser", {}),
        ("Confirm password:", "pkg_installed() { :; }; SMB_PASS=''; server_adduser sam", {"before": [("Set Samba password for 'sam':", "pw\r")]})],
    "report-whichllm": [("Remove whichllm from this machine? [y/N]:", "cmd_uninstall() { rm x; }; uninstall_menu", {})],
    "setup-claudeubuntu": [
        ("Browser login password for 'sam' (min 6 chars):", "CLAUDE_USER=sam; SELKIES_PW_FILE=/x; user_home() { echo /x; }; set_kasm_password", {}),
        ("Repeat:", "CLAUDE_USER=sam; SELKIES_PW_FILE=/x; user_home() { echo /x; }; set_kasm_password", {"before": [("(min 6 chars):", "secret1\r")]})],
    "setup-cloudflared": [
        ("CF_TOKEN:", "ask_token", {}),
        ("Continue? [y/N]:", "EXISTING_CTID=100; check_removable() { :; }; action_uninstall", {})],
    "setup-firefly3": [("Statements folder [/data/in]:", "env_get() { echo /data/in; }; env_set() { rm x; }; set_statements", {})],
    "setup-gitlab": [
        ("Domain, like example.com:", "apply_address() { rm x; }; set_domain", {}),
        ("Use these? [Y/n]:", "apply_address() { rm x; }; set_domain", {"before": [("Domain, like example.com:", "example.com\r")]})],
    "setup-hermes": [
        ("Paste the bot token:", "EXISTING_CTID=100; ensure_host_deps() { :; }; tg_steps() { :; }; write_env() { rm x; }; action_add_telegram", {})],
    "setup-immich": [("uses the GPU [100]:", "batch() { echo 100; }; env_set() { rm x; }; set_batch", {})],
    "setup-kasm": [
        ("SMTP_HOST (default: smtp.zoho.com) =", "setup_mail", {}),
        ("SMTP_PASSWORD =", "setup_mail", {"before": [("SMTP_HOST", "\r"), ("SMTP_PORT", "\r"), ("SMTP_USERNAME", "sam@example.com\r")]})],
    "setup-llama": [
        ("Hugging Face repo (owner/name or link):", "custom_model", {}),
        ("Enter keeps it):", "load_model_choice() { MODEL_LABEL=Qwen; }; tune_get() { echo '|4||0||'; }; get_env() { :; }; CTX=1; action_split() { rm x; }; split_menu", {})],
    "setup-portainer": [
        ("Admin username (default: admin):", "if u=\"$(ask 'Admin username' admin)\"; then rm x; else cancelled; fi", {}),
        ("Confirm password:", "if p=\"$(ask_new_secret 'Admin password' 3)\"; then rm x; else cancelled; fi", {"before": [("Admin password:", "secret\r")]})],
    "setup-recovery": [
        ("Daily copies [7]:", "retain_of() { echo '7 4 6 0'; }; retention_set x", {}),
        ("ALERT_TO (default: sam@example.com) =", "setup_mail", {"before": [("SMTP_HOST", "\r"), ("SMTP_PORT", "\r"), ("SMTP_USERNAME", "sam@example.com\r"), ("SMTP_PASSWORD =", "pw\r")]})],
    "setup-tailscale": [("Continue? [y/N]:", "EXISTING_CTID=100; check_removable() { :; }; action_uninstall", {})],
    "setup-vm": [("Start? [Y/n]:", "menu() { CHOICE='Full setup'; }; full_summary() { echo all; }; remove_resume_hook() { rm x; }; vm_menu", {})],
    "setup-webmin": [("command? [y/N]:", "BUTTONS=(A); BUTTON_IDS=(1); WEBMIN_CUSTOM=/x; button_on() { :; }; button_file() { echo /x/1.cmd; }; rm_button_files() { rm x; }; remove_all", {})],
    "vm-create": [("Type the VMID (200) to confirm removal:", "VMID=200; do_remove", {})],
    "vm-disk": [("How many GB to add [1-65536] (default: 128):", "if add=\"$(asknum 'How many GB to add' 1 65536 128)\"; then rm x; else cancelled; fi", {})],
    "vm-share": [("Proceed with removal? [y/N]:", "VMID=200; VIRTIOFS_TAG=share; HOST_SHARE_PATH=/x; share_device() { echo virtiofs0; }; host_remove", {})],
    "vm-tweaks": [("sudo is not installed. Install it? [Y/n]:", "command() { [[ \"$2\" != sudo ]]; }; nosudo_need_sudo && rm x", {})],
}


class EveryScript(TempCase):
    def press(self, script, text, code, before, key):
        stubs = {name: "exit 0" for name in CHANGES if name not in ("rm", "sed", "cp", "mv", "tee")}
        code = (f'MENU_FROM=; DIM=""; LOG_FILE=/dev/null\nrm() {{ echo "rm $*" >>"{self.tmp}/calls"; }}\ntrap \'echo "END $? home=$_MENU_HOME"\' EXIT\n'
                f"act() {{ {code}\n}}\nrc=0; act || rc=$?\nexit \"$rc\"")
        r = Script(f"apps/{script}.sh").run(code, stubs=stubs, keys=[*before, (text, key)], timeout=20)
        calls = self.tmp / "calls"
        return r, [c for c in r.calls if not READS.match(c)] + (calls.read_text().splitlines() if calls.exists() else [])

    def test_back_and_esc_leave_each_question_with_nothing_changed(self):
        for script, asks in ASKS.items():
            for text, code, options in asks:
                before = options.get("before", [])
                for key, name in (("<", "Back"), ("\033", "Esc")):
                    with self.subTest(script=script, question=text, key=name):
                        r, changed = self.press(script, text, code, before, key)
                        self.assertNotIn("still waiting", r.out)
                        self.assertNotRegex(r.out, r"unbound variable|command not found|syntax error|\[FAIL\]")
                        self.assertRegex(r.out, r"END (0|1|20|21|22|3) home=" + ("1" if name == "Esc" else "0"))
                        self.assertEqual(changed, [])
                        after = r.out[r.out.rindex(text):]
                        self.assertNotIn("[ASK?]", after.split("\n", 1)[1].split("Main menu")[-1], "it asks on")
                        self.assertEqual("Main menu" in r.out, "[y/N]" not in text and "[Y/n]" not in text or bool(before))

    def test_every_script_with_questions_is_here(self):
        asks = {f.stem for f in (ROOT / "apps").glob("*.sh") if "\n# >>> question\n" in f.read_text()}
        self.assertEqual(sorted(asks - ASKS.keys()), ["pve-nosub", "setup-filebrowser"])     # both ask outside a function: below

    def test_pve_nosub_changes_nothing_and_tells_the_menu_that_started_it(self):
        for key, env, rc in (("<", {}, 0), ("\033", {}, 0), ("<", {"MENU_FROM": ""}, 20), ("\033", {"MENU_FROM": ""}, 21), ("n\r", {"MENU_FROM": ""}, 20)):
            with self.subTest(key=key, env=env):
                r = Script("apps/pve-nosub.sh").main(
                    stubs={**{n: "" for n in CHANGES}, "pveversion": "echo pve-manager/9.1.1/abc"}, env=env, keys=[("Continue? [y/N]:", key)],
                    paths={"$EUID -eq 0": "0 -eq 0", "need_host\n\nPVE": "\nPVE", "/etc/os-release": self.write("os", "VERSION_CODENAME=trixie\n"),
                           "/etc/apt": self.tmp / "apt"})
                self.assertEqual((r.rc, r.calls), (rc, ["pveversion"]), r)

    def test_setup_filebrowser_keeps_what_is_there(self):
        for key in ("<", "\033", "\r"):
            with self.subTest(key):
                r = Script("apps/setup-filebrowser.sh").main(
                    stubs={**{n: "" for n in CHANGES}, "filebrowser": "", "ss": "", "sudo": "", "id": "echo 0"}, keys=[("Uninstall it? [y/N]:", key)],
                    paths={"$EUID": "0", "need_vm\n": "\n"})
                self.assertIn("installation retained", r.out)
                self.assertEqual((r.rc, [c for c in r.calls if re.match(r"rm|systemctl (stop|disable)", c)]), (0, []), r)

    def test_the_steps_of_the_hermes_install_go_one_back(self):
        code = ("MENU_FROM=; EXISTING_CTID=; HOST_DATA=/x; preflight() { :; }; run_data() { return 11; }; pick_template() { echo PICKED; exit 9; }; tg_steps() { :; }\n"
                "tg_connect() { question c 'Paste the bot token: ' || return 1; }\n"
                "menu() { _MENU_DONE=1; CHOICE=Google; if (( _MENU_HOME )); then CHOICE=Back; fi; }; menu_back() { :; }\n"
                "confirm_plan() { banner 'Step 4 of 4 - Review'; question c 'Start? [Y/n]: ' || return 1; }\naction_install; echo LEFT")
        go = [("Gemini API key", "key\r"), ("Set up Telegram now?", "y\r"), ("Paste the bot token", "tok\r"), ("Webapp username", "\r"), ("Webapp password", "longpassword\r")]
        steps = lambda r: [int(n) for n in re.findall(r"^  Step (\d) of 4", r.out, re.M)]
        run = lambda *keys: Script("apps/setup-hermes.sh").run(code, keys=keys, vars=("GEMINI_MODEL",))
        r = run(*go, ("Start?", "<"), ("Webapp username", "<"), ("Set up Telegram now?", "<"), ("Gemini API key", "\033"))
        self.assertEqual((steps(r), "LEFT" in r.out), ([1, 2, 3, 4, 3, 2, 1, 1], True), r)
        r = run(*go[:2], ("Paste the bot token", "<"), ("Set up Telegram now?", "n\r"), ("Webapp username", "\033"))
        self.assertEqual(steps(r)[:4], [1, 2, 2, 3], r)
        self.assertIn("LEFT", r.out)
        self.assertNotIn("PICKED", r.out)
        r = run(*go, ("Start?", "\r"))
        self.assertIn("PICKED", r.out)

    def test_the_python_parts_ask_the_same_way(self):
        part = re.compile(r"^class Back\(.*?^    raise KeyboardInterrupt\n", re.S | re.M)
        texts = {s: part.search(Script(f"apps/{s}.sh").text)[0] for s in ("setup-portainer", "setup-recovery")}
        self.assertEqual(texts["setup-portainer"], texts["setup-recovery"])
        py = self.write("ask.py", "import os, signal, subprocess\nE = os.environ\n" + texts["setup-recovery"] + """
try: print("GOT", repr(question("Port [81]: ", secret="S" in E)))
except Back as b: print("BACK", b.code)
except KeyboardInterrupt: print("STOP")
""")
        for env, key, want in ((" ", "82\r", "GOT '82'"), (" ", "\r", "GOT ''"), (" S=1", "a'b\\\r", 'GOT "a\'b\\\\"'), (" ", "<", "BACK 20"),
                               (" ", "\033", "BACK 21"), (" ", "\x03", "STOP")):
            with self.subTest(key=key, env=env):
                code = f'MENU_FROM=; trap : INT; QUESTION="$(question_code)"{env} python3 "{py}"'
                r = Script("apps/setup-recovery.sh").run(code, keys=[("Port [81]:", key)])
                self.assertIn(want, r.out)
                self.assertIn("Main menu", r.out)
        r = Script("apps/setup-recovery.sh").run(f'QUESTION="$(question_code)" python3 "{py}"')
        self.assertEqual(r.out, "GOT None\n", r)


if __name__ == "__main__":
    unittest.main()
