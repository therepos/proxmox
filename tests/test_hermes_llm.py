#!/usr/bin/env python3
# Purpose: Tests for hermes-llm.sh: the model settings it edits, its menus and the jobs it runs in the GPU VM
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_hermes_llm.py
# =============================================================================

import json
import unittest

from harness import Script, TempCase

PATH = "apps/hermes-llm.sh"
# pct exec <id> -- cmd: runs cmd here; docker exec ... hermes hermes <args>: HERMES_CLI decides
PCT = 'shift 3; exec "$@"'
DOCKER = 'while [ "$1" != hermes ]; do shift; done; shift; [ "$1" = hermes ] && shift; eval "${HERMES_CLI:-:}"'
# Menus without a terminal: every menu takes the next line of PICKS and shows its options
MENUS = '''
mapfile -t PICKS <<<"${PICKS:-}"; PICKN=0; declare -A KEYS=() PICK=()
menu() { printf 'row: %s\\n' "$@"; CHOICE="${PICKS[PICKN]:-Back}"; PICKN=$((PICKN + 1)); (( PICKN < 30 )) || exit 9; }
choose_long() { local s="$1"; shift; menu "$@" Back; }
banner() { :; }; busy() { :; }; menu_pause() { :; }; menu_leave() { exit 20; }
hermes_restart() { echo "restarted"; }
'''
# The model names cloud_aliases reads
NAMES = ("LLM_HAIKU", "LLM_SONNET", "LLM_OPUS", "OPENAI_MODEL", "OPENAI_STRONG", "VENICE_URL", "VENICE_MODEL", "VENICE_FREE",
         "OLD_SHORTCUT")


class LlmCase(TempCase):
    def setUp(self):
        super().setUp()
        (self.tmp / "data").mkdir()
        self.cfg = self.tmp / "data" / "config.yaml"
        self.dotenv = self.tmp / "data" / ".env"

    def sh(self, code, vars=(), stubs=None, env=None, config=None, dotenv=None, paths=None, strict=True, answer=None):
        """answer: what every question gets; None: no terminal."""
        if config is not None:
            self.cfg.write_text(config)
        if dotenv is not None:
            self.dotenv.write_text(dotenv)
        paths = {"/opt/hermes": self.tmp, **(paths or {})}
        if answer is not None:
            paths["/dev/tty"] = self.write("tty", answer + "\n")
        code = 'EXISTING_CTID=100; S_VM=""; LLM_CACHE=""; S_THINK=off; S_DEMAND=off\n' + code
        return Script(PATH).run(code, vars=("DATA_DIR", "CHAT_PLUGINS", *vars), strict=strict, env=env,
                                stubs={"pct": PCT, "docker": DOCKER, **(stubs or {})},
                                paths=paths, timeout=15)


class LocalCommand(LlmCase):
    def test_it_stays_after_telegram_is_disconnected(self):
        for name, dotenv, there, want in (("telegram", "TELEGRAM_BOT_TOKEN=1\n", False, 0), ("disconnected", "", True, 0),
                                          ("never had it", "", False, 1)):
            with self.subTest(name):
                plugin = self.tmp / "data/plugins/local/plugin.yaml"
                plugin.unlink(missing_ok=True)
                if there:
                    self.write("data/plugins/local/plugin.yaml", "name: local\n")
                self.assertEqual(self.sh("local_wanted", dotenv=dotenv).rc, want)


class StateLine(LlmCase):
    """hermes-llm.sh state: what Status shows of the local model."""
    ENV = "MODEL_LABEL='Qwen (official)'\nMODEL_ALIAS=q\nLAN_IP=10.0.0.8\nPORT=8080\nON_DEMAND=on\n"

    def line(self, rc, server="", reached=True):
        env = self.write("llama.env", self.ENV)
        return self.sh(f'''llm_state() {{ LLM_VM=130; LLM_DATA="$(cat "$LLM_ENV")"; L_THINK=on; L_CHAT=on; return {rc}; }}
llm_server_state() {{ echo "{server}"; }}; LLM_ENV="{env}"; llm_state_line''',
                       stubs={"docker": f"[[ \"$*\" == *curl*10.0.0.8:8080/health ]] && exit {0 if reached else 22}"}).out.strip()

    def test_each_state(self):
        for rc, server, reached, want in ((0, "on", True, "130|on|Qwen (official)|on|on|on|10.0.0.8"),
                                          (0, "on", False, "130|unreachable|Qwen (official)|on|on|on|10.0.0.8"),
                                          (0, "off", False, "130|off|Qwen (official)|on|on|on|10.0.0.8"),
                                          (0, "", False, ""), (3, "", False, ""),
                                          (4, "", False, "130|down|Qwen (official)|on|||10.0.0.8"),
                                          (4, "", True, "130|on|Qwen (official)|on|||10.0.0.8")):
            with self.subTest(rc=rc, server=server, reached=reached):
                self.assertEqual(self.line(rc, server, reached), want)

    def test_the_server_is_judged_by_health_alone(self):
        unit = self.write("llama.service", "")
        env = self.write("env", "PORT=8080\n")
        for active, restarts, health, busy, want in (("active", 0, 0, 3, "on"), ("active", 0, 22, 3, "loading"),
                                                     ("active", 2, 22, 3, "failed"), ("activating", 1, 22, 3, "failed"),
                                                     ("inactive", 0, 22, 3, "off"), ("inactive", 0, 22, 0, "loading"),
                                                     ("failed", 0, 22, 3, "failed")):
            with self.subTest(active=active, restarts=restarts, busy=busy):
                r = self.sh('vm_exec() { shift; "$@"; }; llm_server_state 5',
                            paths={"/etc/llama/env": env, "/etc/systemd/system/llama.service": unit},
                            stubs={"curl": f"exit {health}", "systemctl": f"""case "$1" in is-active) exit {busy} ;;
show) printf 'ActiveState={active}\\nNRestarts={restarts}\\n' ;; esac"""})
                self.assertEqual(r.out.strip(), want, r)
                self.assertTrue(all("/health" in c for c in r.calls if c.startswith("curl")), r)
        self.assertEqual(self.sh('vm_exec() { shift; "$@"; }; llm_server_state 5',
                                 paths={"/etc/systemd/system/llama.service": self.tmp / "none"}).out, "")


class MainModel(LlmCase):
    def fields(self, config):
        r = self.sh('IFS="|" read -r p m b <<<"$(cfg_model 1)"; echo "[$p][$m][$b]"', config=config)
        return r.out.strip()

    def test_all_fields(self):
        self.assertEqual(self.fields('model:\n  provider: "anthropic"\n  default: claude-x\n'), "[anthropic][claude-x][]")

    def test_the_address_of_a_named_provider_is_found(self):
        self.assertEqual(self.fields("model:\n  provider: local\n  default: q\nproviders:\n  local:\n    base_url: http://h:1/v1\n"),
                         "[local][q][http://h:1/v1]")

    def test_empty_fields_keep_their_place(self):
        self.assertEqual(self.fields("model:\n  provider: custom\n  base_url: http://h:1/v1\n"), "[custom][][http://h:1/v1]")
        self.assertEqual(self.fields("model:\n  default: claude-x\n"), "[][claude-x][]")

    def test_roles_with_a_model_but_no_provider(self):
        r = self.sh('roles_read; echo "[$R_MAIN_P][$R_MAIN_M]"', config="model:\n  default: claude-x\n")
        self.assertEqual(r.out, "[][claude-x]\n", r)

    def test_unset_touches_only_the_model_block(self):
        self.sh("cfg_model_unset 1 base_url key_env", config=(
            "model:\n  provider: local\n  base_url: http://old\nproviders:\n  local:\n    base_url: http://h\n"))
        self.assertEqual(self.cfg.read_text(),
                         "model:\n  provider: local\nproviders:\n  local:\n    base_url: http://h\n")

    def test_dropping_an_entry_leaves_the_rest(self):
        self.sh("cfg_drop_entry 1 providers old", config=(
            "a: 1\nproviders:\n  old:\n    base_url: x\n  local:\n    base_url: y\nb:\n  old:\n    c: 2\n"))
        self.assertEqual(self.cfg.read_text(), "a: 1\nproviders:\n  local:\n    base_url: y\nb:\n  old:\n    c: 2\n")

    def test_an_emptied_section_goes_too(self):
        self.sh("cfg_drop_entry 1 providers old", config="a: 1\nproviders:\n  old:\n    base_url: x\nb: 2\n")
        self.assertEqual(self.cfg.read_text(), "a: 1\nb: 2\n")


class Fallback(LlmCase):
    def test_set_twice_leaves_one_block(self):
        r = self.sh("backup_model_set 1 openrouter a/b; backup_model_set 1 anthropic c; backup_model_get 1",
                    config="model:\n  provider: local\nfallback_providers: []\nend: 1")
        self.assertEqual(r.out, "c (anthropic)\n", r)
        self.assertEqual(self.cfg.read_text(), "model:\n  provider: local\nend: 1\n"
                         "fallback_providers:\n  - provider: anthropic\n    model: c\n")

    def test_old_and_new_blocks_both_go_in_any_order(self):
        new = "fallback_providers:\n- provider: a\n  model: b\n"
        old = "fallback_model:\n  provider: openrouter\n  model: old\n"
        for blocks in (new + old, old + new):
            with self.subTest(blocks):
                r = self.sh("backup_model_clear 1", config="model:\n  provider: local\n" + blocks + "end:\n  x: 1\n")
                self.assertEqual((r.rc, self.cfg.read_text()), (0, "model:\n  provider: local\nend:\n  x: 1\n"), r)


class Keys(LlmCase):
    def test_a_key_gets_its_own_line(self):
        r = self.sh("fb_key_save 1 OPENAI_API_KEY sk-new", dotenv="OPENAI_API_KEY=sk-old\nTOKEN=123:abc")
        self.assertEqual(self.dotenv.read_text(), "TOKEN=123:abc\nOPENAI_API_KEY=sk-new\n", r)
        self.assertEqual(self.dotenv.stat().st_mode & 0o777, 0o600)
        self.assertNotIn("sk-new", "\n".join(r.calls))

    def test_first_key_in_an_empty_file(self):
        self.sh("fb_key_save 1 OPENAI_API_KEY k")
        self.assertEqual(self.dotenv.read_text(), "OPENAI_API_KEY=k\n")

    def test_saved_routes(self):
        r = self.sh("saved_cloud_routes 1 | cut -d'|' -f1", vars=("LLM_SONNET", "OPENAI_MODEL", "BACKUP_MODEL", "GEMINI_MODEL"),
                    dotenv="GOOGLE_API_KEY=g\nOPENROUTER_API_KEY=\nANTHROPIC_API_KEY=a\n")
        self.assertEqual(r.out, "anthropic\ngemini\n", r)

    def test_openrouter_key_is_not_an_argument(self):
        r = self.sh("openrouter_check sk-secret a/b", stubs={
            "curl": f'cat > "{self.tmp}/stdin"; printf "{{}}\\n200"'})
        self.assertEqual(r.rc, 0, r)
        self.assertNotIn("sk-secret", "\n".join(r.calls))
        self.assertEqual((self.tmp / "stdin").read_text(), 'header = "Authorization: Bearer sk-secret"\n')


class SmokeTest(LlmCase):
    CODE = 'TG_TOKEN=""; TG_USERID=""; smoke_test 1'

    def test_the_repeated_question_is_not_a_reply(self):
        r = self.sh(self.CODE, env={"HERMES_CLI": 'echo "Query: $3"; echo "Error: HTTP 401 invalid x-api-key"; exit 1'})
        self.assertEqual(r.rc, 1, r)
        self.assertNotIn("[ OK ]", r.out)

    def test_a_real_reply_passes(self):
        for reply in ("Hermesready", "**hermesready**", "Hermes-ready", "hermes_ready."):
            with self.subTest(reply):
                r = self.sh(self.CODE, env={"HERMES_CLI": f'echo "Query: $3"; echo "  {reply}"'})
                self.assertEqual(r.rc, 0, r)


class Providers(LlmCase):
    def test_the_daily_model_leads_for_main_and_another_for_fallback(self):
        r = self.sh('for x in main fallback; do fallback_models anthropic "$x"; done; echo "$LLM_HAIKU $LLM_SONNET"', vars=NAMES)
        main, fallback, want = (line.split() for line in r.out.splitlines())
        self.assertEqual([main[0], fallback[0]], want, r)

    def test_only_private_venice_models_with_tools_are_listed(self):
        def model(name, privacy="private", tools=True, **spec):
            return {"id": name, "created": 1, "model_spec": {"name": name.upper(), "privacy": privacy,
                                                             "capabilities": {"supportsFunctionCalling": tools}, **spec}}
        models = json.dumps({"data": [model("a"), model("b", "anonymized"), model("c", tools=False), model("d", offline=True)]})
        curl = 'case "$*" in *rate_limits*) cat >/dev/null; printf "{}\\n%s" "$CODE" ;; *models*) printf "%s" "$MODELS" ;; esac'
        for code, out, rc in (("200", "a|A\n", 0), ("401", "", 1), ("500", "", 2)):
            with self.subTest(code):
                r = self.sh("fb_list_models venice k", vars=NAMES, stubs={"curl": curl}, env={"CODE": code, "MODELS": models},
                            strict=False)
                self.assertEqual((r.out, r.rc), (out, rc), r)

    def test_a_new_venice_key_adds_its_shortcuts(self):
        r = self.sh(MENUS + 'fb_list_models() { echo "m|M"; }; key_enter venice Venice VENICE_API_KEY "x > y"', vars=NAMES,
                    dotenv="", config="model:\n  provider: anthropic\n", answer="v123456", env={"HERMES_CLI": ":"})
        self.assertEqual(r.rc, 0, r)
        self.assertIn("VENICE_API_KEY=v123456", self.dotenv.read_text())
        self.assertIn("model_aliases.uncensored.model", "\n".join(r.calls))
        self.assertIn("restarted", r.out)
        self.assertNotIn("v123456", r.out + "\n".join(r.calls))


class ProviderScreen(LlmCase):
    CODE = MENUS + '''
CFG_FRESH=1
fb_list_models() { echo "m1|M1"; echo "m2|M2"; }
fallback_models() { echo m1; }
role_apply() { echo "apply $1 $2 $3"; }
provider_screen fallback anthropic Anthropic ANTHROPIC_API_KEY "x > y"; echo "left"'''

    def screen(self, *picks, cur="m1"):
        return self.sh(self.CODE, env={"PICKS": "\n".join(picks)}, dotenv="ANTHROPIC_API_KEY=k123\n",
                       config=f"fallback_providers:\n  - provider: anthropic\n    model: {cur}\n")

    def test_back_in_the_model_list_returns_to_the_screen(self):
        r = self.screen("Model", "Back", "Back")
        self.assertEqual(r.rc, 0, r)
        self.assertTrue(r.out.endswith("left\n"), r)
        self.assertNotIn("apply", r.out)

    def test_back_does_not_apply_an_earlier_pick(self):
        r = self.screen("Model", "m2", "Model", "Back", "Back")
        self.assertEqual(r.out.count("apply fallback anthropic m2"), 1, r)

    def test_only_another_model_is_applied(self):
        self.assertNotIn("apply", self.screen("Model", "m1", "Back").out)


class MainScreen(LlmCase):
    """Models > Main > a provider: the model chosen is the main one at once."""
    CODE = MENUS + '''
CFG_FRESH=1; LISTRC="${LISTRC:-0}"
fb_list_models() { [[ "$LISTRC" == 0 ]] || return "$LISTRC"; echo "m1|M1"; echo "m2|M2"; }
fallback_models() { echo m1; }
openrouter_check() { echo "check $2"; return "${ORRC:-0}"; }
role_apply() { echo "apply $1 $2 $3"; printf 'model:\\n  provider: %s\\n  default: %s\\n' "$2" "$3" > "$CFG"; }
IFS='|' read -r p label var <<<"$WHO"
provider_screen main "$p" "$label" "$var" "x > y"; echo "left"'''
    LOCAL = "model:\n  provider: local\n  default: qwen\n"
    IN_USE = "model:\n  provider: anthropic\n  default: m1\n"

    def screen(self, *picks, config=LOCAL, who="anthropic|Anthropic|ANTHROPIC_API_KEY", key="k123", **kw):
        return self.sh(self.CODE, config=config, dotenv=f"{who.split('|')[2]}={key}\n" if key else "", strict=True,
                       env={"PICKS": "\n".join(picks), "CFG": str(self.cfg), "WHO": who, **kw.pop("env", {})}, **kw)

    def test_the_chosen_model_becomes_main_at_once(self):
        r = self.screen("Model", "m2", "Back")
        self.assertEqual(r.out.count("apply main anthropic m2\n"), 1, r)
        before, after = r.out.split("apply main anthropic m2\n")
        self.assertIn("[INFO] Main now: qwen (Local)\nrow: Model\n", before)
        self.assertIn("[ OK ] Main now: m2 (Anthropic)\nrow: Model|m2\n", after)
        self.assertNotIn("Set as main", r.out)

    def test_back_or_the_model_in_use_changes_nothing(self):
        for pick, config in (("Back", self.LOCAL), ("Back", self.IN_USE), ("m1", self.IN_USE)):
            with self.subTest(pick, config=config):
                r = self.screen("Model", pick, "Back", config=config)
                self.assertTrue(r.out.endswith("left\n"), r)
                self.assertNotIn("apply", r.out)
                self.assertEqual(self.cfg.read_text(), config)

    def test_a_rejected_key_switches_nothing(self):
        r = self.screen("Model", "m1", "Back", env={"LISTRC": "1"})
        self.assertIn("rejected the key", r.err, r)
        self.assertNotIn("row: m1", r.out)
        self.assertNotIn("apply", r.out)

    def test_an_unreachable_provider_still_offers_the_recommended_model(self):
        r = self.screen("Model", "m1", "Back", env={"LISTRC": "2"})
        self.assertIn("apply main anthropic m1\n", r.out, r)

    def test_openrouter_is_tried_first(self):
        for rc, applied in (("0", True), ("1", False), ("2", True)):
            with self.subTest(rc):
                r = self.screen("Model", "m2", "Back", who="openrouter|OpenRouter|OPENROUTER_API_KEY", env={"ORRC": rc})
                self.assertIn("check m2\n", r.out, r)
                self.assertEqual("apply main openrouter m2" in r.out, applied, r)

    def test_without_a_key_it_is_asked_for_once(self):
        r = self.screen("Model", "m2", "Back", key="", answer="k999")
        self.assertIn("row: API key|none\n", r.out, r)
        self.assertEqual(r.out.count("Key accepted"), 1, r)
        self.assertIn("apply main anthropic m2\n", r.out)


class MainLocalScreen(LlmCase):
    """Models > Main > Local: a downloaded model chosen under Model becomes main."""
    LIST = "q|Qwen|running|20\ng|Gemma|downloaded|9"
    CLOUD = "model:\n  provider: anthropic\n  default: c\n"
    LOCAL = "model:\n  provider: local\n  default: q\n"

    def screen(self, *picks, config=CLOUD, vm="5", list_=LIST):
        return self.sh(MENUS + f'''llm_summary() {{ S_VM="{vm}"; S_LABEL=Qwen; S_ACTIVE=1; S_LIST="$LIST"; }}; CFG_FRESH=1
action_local_llm() {{ echo "point main=$LLM_MAIN"; printf 'model:\\n  provider: local\\n  default: q\\n' > "$CFG"; }}
llm_switch_to() {{ echo "$1 $2 main=$LLM_MAIN"; }}
local_main_screen; echo left''', config=config, env={"PICKS": "\n".join(picks), "CFG": str(self.cfg), "LIST": list_})

    def test_the_running_model_becomes_main_without_a_switch(self):
        r = self.screen("Model", "Qwen", "Back")
        self.assertIn("[INFO] Main now: c (Anthropic)\nrow: Model\n", r.out, r)
        self.assertEqual(r.out.count("point main=1\n"), 1)
        self.assertNotIn("switch q", r.out)
        self.assertIn("[ OK ] Main now: q (Local)\nrow: Model|q\n", r.out)

    def test_another_model_is_switched_to_first(self):
        r = self.screen("Model", "Gemma", "Back")
        self.assertIn("5 switch g main=1\n", r.out, r)
        self.assertNotIn("point", r.out)

    def test_back_or_the_model_in_use_changes_nothing(self):
        for picks, config in ((("Model", "Back", "Back"), self.CLOUD), (("Model", "Qwen", "Back"), self.LOCAL)):
            with self.subTest(picks):
                r = self.screen(*picks, config=config)
                self.assertTrue(r.out.endswith("left\n"), r)
                self.assertNotRegex(r.out, "point|switch g")

    def test_without_a_list_the_local_model_is_looked_for(self):
        r = self.screen("Model", "Back", vm="", list_="")
        self.assertIn("point main=1\n", r.out, r)


class ModelChoice(LlmCase):
    # setup-llama.sh presets as it behaves on the host: the models folder adds its own names
    PRESETS = '''echo 'Good|Good (official)|'; echo 'Small|Small one|'
[ "${MOUNT_POINT:-/mnt/sec}" != /mnt/sec ] || echo 'gpt|gpt|downloaded' '''

    def choose(self, answer, *picks):
        return self.sh(MENUS + 'LLAMA_URL=x; llm_choose_model; echo "preset=$LLM_PRESET"',
                       answer=answer, env={"PICKS": "\n".join(picks), "SRC": self.PRESETS},
                       stubs={"curl": 'printf %s "$SRC"'})

    def test_only_models_the_installer_knows(self):
        r = self.choose("n", "Small")
        self.assertIn("row: Small|Small one\n", r.out, r)
        self.assertNotIn("gpt", r.out)
        self.assertIn("preset=Small\n", r.out)

    def test_the_state_is_not_part_of_the_name(self):
        r = self.sh('question() { echo "$2"; }; LLAMA_URL=x; llm_choose_model', answer="", env={
            "SRC": "echo 'Good|Good (official)|downloaded'"}, stubs={"curl": 'printf %s "$SRC"'})
        self.assertIn("Recommended model: Good (official). Use it?", r.out, r)


class Jobs(LlmCase):
    """One background job at a time in the VM (LLM_LAUNCH, llm_run)."""

    def launch(self, args, running):
        return self.sh(f'''LLM_ARGS="{running}" sleep 20 >/dev/null 2>&1 & echo $! > "{self.tmp}/pid"
until tr '\\0' '\\n' < /proc/$!/environ | grep -q '^LLM_ARGS='; do sleep 0.05; done; rc=0
bash -c "$LLM_LAUNCH" _ runner url "" "" "{args}" || rc=$?; kill $!; echo "rc=$rc"''', vars=("LLM_LAUNCH",), stubs={
            "systemctl": f'[ "$1" = show ] && cat "{self.tmp}/pid"; exit 0', "systemd-run": ""},
            paths={"/var/lib/hermes-llama": self.tmp / "state", "/var/log/hermes-llama.log": self.tmp / "log"})

    def test_the_same_job_is_followed(self):
        r = self.launch("switch A", "switch A")
        self.assertEqual(r.out, "rc=0\n", r)
        self.assertFalse([c for c in r.calls if c.startswith("systemd-run")])

    def test_another_job_is_reported_as_busy(self):
        for args in ("switch A", "install"):
            with self.subTest(args):
                r = self.launch(args, "switch A-2")
                self.assertEqual(r.out, "rc=3\n", r)
                self.assertFalse((self.tmp / "log").exists())

    def test_nothing_running_starts_the_job(self):
        r = self.sh('bash -c "$LLM_LAUNCH" _ runner url "" "" "switch A"', vars=("LLM_LAUNCH",),
                    stubs={"systemctl": "exit 3", "systemd-run": ""},
                    paths={"/var/lib/hermes-llama": self.tmp / "state", "/var/log/hermes-llama.log": self.tmp / "log"})
        self.assertTrue(any("LLM_ARGS=switch A" in c for c in r.calls), r)

    def run_job(self, launch, rc=0):
        return self.sh(f'''LLM_LAUNCH=x; LLM_RUNNER=x; LLAMA_URL=x
vm_exec() {{ return {launch}; }}
llm_follow() {{ echo followed; LLM_RC={rc}; }}
llm_wait_agent() {{ :; }}; sleep() {{ :; }}
rc=0; llm_run 5 "switch A" || rc=$?; echo "rc=$rc"''', stubs={"qm": ""})

    def test_a_cloud_main_model_keeps_answering_during_a_switch(self):
        for provider, want in (("anthropic", "Anthropic keeps answering"), ("local", "Hermes cannot reply")):
            r = self.sh('llm_switch_to 5 "switch A" A', answer="n", config=f"model:\n  provider: {provider}\n")
            self.assertIn(want, r.out + r.err, r)

    def test_busy_is_no_success(self):
        r = self.run_job(3)
        self.assertEqual(r.out, "rc=2\n", r)
        self.assertIn("busy", r.err)

    def test_a_reboot_is_asked_for_twice_at_most(self):
        r = self.run_job(0, rc=10)
        self.assertTrue(r.out.endswith("rc=1\n"), r)
        self.assertEqual(len(r.calls), 2)

    def test_a_switch_that_did_not_happen_leaves_hermes_alone(self):
        for rc in (1, 2):  # 1 also when contact is lost: what the VM runs then is not known here
            with self.subTest(rc):
                r = self.sh(f'''backup_model_get() {{ :; }}; llm_refresh() {{ echo read again; }}
llm_point_hermes() {{ echo pointed; }}
llm_run() {{ return {rc}; }}
llm_switch_to 5 "switch A" A || echo "rc=$?"''', answer="y")
                self.assertIn("read again\nrc=1", r.out, r)
                self.assertNotIn("pointed", r.out)
                self.assertNotIn("previous model", r.err)

    def poll(self, *answers):
        for i, a in enumerate(answers):
            self.write(f"poll/{i}", a)
        return self.sh(f'''LLM_POLL=x; sleep() {{ :; }}; busy() {{ :; }}
vm_exec() {{ set -- "{self.tmp}"/poll/*; cat "$1"; (( $# == 1 )) || mv "$1" "{self.tmp}/seen"; }}
rc=0; llm_follow 5 || rc=$?; echo "rc=$rc LLM_RC=$LLM_RC"''')

    def test_the_exit_code_is_read_after_the_last_lines(self):
        r = self.poll("one\n@@hermes 1 - - active", "two\n@@hermes 2 - 10 inactive", "three\n@@hermes 3 - 10 inactive")
        self.assertEqual(r.out, "one\ntwo\nthree\nrc=0 LLM_RC=10\n", r)

    def test_a_job_that_vanished_is_a_failure(self):
        r = self.poll("@@hermes 0 - - inactive", "@@hermes 0 - - inactive")
        self.assertIn("rc=1", r.out, r)

    def test_vm_exec_returns_the_guest_exit_code(self):
        for reply, want in (('{"exitcode": 7, "out-data": "hi"}', "hi7"), ("{}", "1")):
            with self.subTest(reply):
                r = self.sh('rc=0; vm_exec 5 x || rc=$?; echo "$rc"', stubs={"qm": f"echo '{reply}'"})
                self.assertEqual(r.out.strip(), want)
        r = self.sh('rc=0; vm_exec 5 x || rc=$?; echo "$rc"', stubs={"qm": "exit 1"})
        self.assertEqual(r.out, "125\n")


class ModelList(LlmCase):
    TWINS = "big|Big|running|20\ngemma-9b|gemma-9b|downloaded|5\ngemma-9b|gemma-9b|downloaded|9\n"

    def test_equal_labels_become_different(self):
        self.write("list", self.TWINS)
        r = self.sh(f'''vm_exec() {{ [[ "$2" != bash ]] || echo Big; }}
llm_vm_cmd() {{ cat "{self.tmp}/list"; }}
llm_scan 5; printf '%s\\n' "$S_LIST"; echo "$S_N"''')
        self.assertEqual(r.out, "big|Big|running|20\ngemma-9b|gemma-9b (1)|downloaded|5\n"
                         "gemma-9b|gemma-9b (2)|downloaded|9\n3\n", r)

    def remove(self, list_, *picks, switching=False):
        return self.sh(MENUS + f'''vm_exec() {{ {"true" if switching else "return 3"}; }}
llm_vm_cmd() {{ echo "vm: $*" >&2; }}
S_LIST="$LIST"; S_PRESETS=""; llm_remove 5; echo "left:"; echo "$S_LIST"''',
                       answer="y", env={"LIST": list_, "PICKS": "\n".join(picks)})

    A = "big|Big|running|20\na|A|downloaded|5\nb|B|downloaded|9"

    def test_removes_the_picked_model(self):
        r = self.remove(self.A, "B", "Back")
        self.assertIn("vm: 5 remove b\n", r.err)
        self.assertIn("left:\nbig|Big|running|20\na|A|downloaded|5\n", r.out, r)

    def test_remove_all_keeps_the_running_model(self):
        r = self.remove(self.A, "Remove all")
        self.assertEqual([ln for ln in r.err.splitlines() if ln.startswith("vm:")], ["vm: 5 remove a", "vm: 5 remove b"], r)
        self.assertIn("2 models removed, 14 GB freed", r.out)

    def test_nothing_is_removed_during_a_switch(self):
        for pick in ("A", "Remove all"):
            r = self.remove(self.A, pick, "Back", switching=True)
            self.assertNotIn("vm:", r.err, r)

    def test_a_name_the_vm_would_take_for_another_model_is_refused(self):
        twins = "gemma|gemma (1)|downloaded|5\nGemma|gemma (2)|downloaded|9"
        r = self.remove(twins, "gemma (2)", "Back")
        self.assertNotIn("vm:", r.err, r)
        r = self.remove(twins, "gemma (1)", "Back")
        self.assertIn("vm: 5 remove gemma\n", r.err, r)
        self.assertIn("left:\nGemma|gemma (2)|downloaded|9\n", r.out)


class Download(LlmCase):
    def download(self, fits, pick):
        return self.sh(MENUS + '''
llm_vm_cmd() { [[ "$2" != fits ]] || printf '%s\\n' "$FITS"; }
llm_switch_to() { echo "switch: $2"; }
S_PRESETS="a|A|running"; llm_download 5''', answer="o/repo-GGUF", env={"FITS": "@@fit 24 64\n" + fits, "PICKS": "Other model\n" + pick})

    def test_a_path_with_shell_characters_is_not_offered(self):
        r = self.download("'$(touch$IFS/tmp/x)'/m-Q4.gguf|5|rec\nq/n-Q4.gguf|6|\nwith space.gguf|7|", "n-Q4.gguf")
        self.assertNotIn("m-Q4", r.out, r)
        self.assertNotIn("with space", r.out)
        self.assertIn("switch: switch o/repo-GGUF q/n-Q4.gguf\n", r.out)

    def test_nothing_usable_returns_to_the_menu(self):
        r = self.download("$(x).gguf|5|rec", "Back")
        self.assertEqual(r.rc, 0, r)
        self.assertNotIn("switch:", r.out)

    def test_a_long_list_uses_pages(self):
        code = MENUS.replace("menu \"$@\" Back; }", 'if (( $# == 40 )); then echo paged; fi; menu "$@" Back; }')
        r = self.sh(code + '''
llm_vm_cmd() { [[ "$2" != fits ]] || { echo "@@fit 24 64"; for i in {1..40}; do echo "f$i.gguf|$i|"; done; }; }
llm_switch_to() { echo "switch: $2"; }
S_PRESETS="a|A|running"; llm_download 5''', answer="o/r", env={"PICKS": "Other model\nf40.gguf"})
        self.assertIn("paged\n", r.out, r)
        self.assertIn("switch: switch o/r f40.gguf\n", r.out)


class LocalMenu(LlmCase):
    def test_a_silent_guest_agent_is_waited_for_once(self):
        r = self.sh(MENUS + '''ensure_host_deps() { :; }; llm_summary() { :; }; LLM_ENV=/nonexistent
llm_pick_vm() { echo picked; LLM_VM=5; }
llm_vm_ready() { echo "waited for $1"; return 3; }
local_model_menu || true''')
        self.assertEqual((r.out.count("picked"), r.out.count("waited")), (1, 1), r)

    def test_the_saved_settings_are_used_then(self):
        self.write("env", "PORT=1\n")
        r = self.sh(MENUS + f'''ensure_host_deps() {{ :; }}; llm_summary() {{ :; }}; LLM_ENV="{self.tmp}/env"
llm_pick_vm() {{ LLM_VM=5; }}; llm_vm_ready() {{ return 3; }}
llm_point_hermes() {{ echo "port $(llm_val PORT) vm $LLM_VM"; }}
local_model_menu''')
        self.assertIn("port 1 vm 5\n", r.out, r)

    def main_screen(self, active):
        return self.sh(MENUS + f'''provider_rows() {{ :; }}; S_VM=5; S_LABEL=Qwen; S_ACTIVE={active}
llm_summary() {{ :; }}; CFG_FRESH=1; FB_PROVIDERS=()
main_menu''', config="model:\n  provider: local\n  default: q\n", env={"PICKS": "Local\nBack\nBack"})

    def test_main_shows_a_stopped_server_as_stopped(self):
        r = self.main_screen(0)
        self.assertIn("row: Local|[on]   stopped in VM 5\n", r.out, r)
        self.assertNotIn("running in", r.out)

    def test_main_shows_a_running_server_as_running(self):
        r = self.main_screen(1)
        self.assertIn("row: Local|[on]   running in VM 5\n", r.out, r)
        self.assertIn("Qwen running in VM 5", r.out)


class GpuLine(LlmCase):
    """The status line of Models > Local: is the model on the GPU right now."""

    def gpu(self, props, active=True):
        """llm_gpu with the VM's commands as stubs; its question runs here as it would in the VM."""
        env = self.write("env", "LLAMA_API_KEY=k\nPORT=1\n")
        return self.sh('vm_exec() { shift; "$@"; }; llm_gpu 5', paths={"/etc/llama/env": env}, stubs={
            "systemctl": "exit 0" if active else "exit 3",
            "curl": f"cat >/dev/null; echo \"$*\" >&2; echo '{props}'" if props is not None else "cat >/dev/null; exit 28"})

    def test_what_the_server_says(self):
        for props, want in (('{"is_sleeping": true}', "free"), ('{"is_sleeping": false}', "loaded"), ("{}", "loaded"),
                            (None, "silent"), ("<html>", "silent"), ("", "silent")):
            with self.subTest(props):
                self.assertEqual(self.gpu(props).out, want + "\n")
        self.assertEqual(self.gpu("{}", active=False).out, "stopped\n")
        self.assertEqual(self.sh("vm_exec() { return 125; }; llm_gpu 5").out, "down\n")

    def screen(self, *states, demand="on"):
        return self.sh(MENUS + f"""ensure_host_deps() {{ :; }}; llm_summary() {{ :; }}; llm_server() {{ :; }}
S_VM=5; S_LABEL=Qwen; S_ACTIVE=1; S_LIST="q|Qwen|running|20"; S_DEMAND={demand}
llm_gpu() {{ sed -n 1p "{self.tmp}/gpu"; sed -i 1d "{self.tmp}/gpu"; }}; printf '%s\\n' {" ".join(states)} >"{self.tmp}/gpu"
local_model_menu""", env={"PICKS": "Configure llama.cpp\nBack"})

    def test_it_is_asked_again_each_time_the_screen_shows(self):
        r = self.screen("loaded", "free")
        self.assertRegex(r.out, r"(?s)On the GPU: Local model on llama.cpp in VM 5\n.*GPU free: Local model loads at the next message\n")

    def test_no_answer_never_reads_as_free(self):
        r = self.screen("silent", "down")
        self.assertIn("Not answering yet: Local model on llama.cpp in VM 5\n", r.out, r)
        self.assertIn("VM 5 is not answering\n", r.err)
        self.assertNotIn("GPU free", r.out)
        self.assertIn("On the GPU", self.screen("silent", "loaded", demand="off").out)

    def test_a_server_stopped_elsewhere_shows_as_stopped(self):
        r = self.screen("stopped", "stopped")
        self.assertIn("[INFO] Server llama.cpp is off\n", r.out, r)
        self.assertNotIn("Qwen in VM", r.text)


class Server(LlmCase):
    """Models > Local > Configure llama.cpp: the switch of the llama.cpp server."""

    def server(self, active, answer):
        return self.sh(MENUS + f"""roles_read() {{ R_MAIN_P=anthropic; R_FB_P=""; }}; S_SERVER="b1 in VM 5"; S_ACTIVE={active}
vm_exec() {{ echo "vm: $*" >&2; }}; llm_server 5""", env={"PICKS": "Server\nBack"}, answer=answer)

    def test_off_asks_and_on_does_not(self):
        r = self.server(1, "y")
        self.assertIn("vm: 5 systemctl stop llama\n", r.err, r)
        self.assertRegex(r.out, r"(?s)row: Server\|\[on\]\n.*row: Server\|\[off\]\n")
        r = self.server(1, "n")
        self.assertNotIn("stop llama", r.err, r)
        r = self.server(0, "")
        self.assertIn("vm: 5 systemctl start llama\n", r.err, r)
        self.assertRegex(r.out, r"(?s)row: Server\|\[off\]\n.*row: Server\|\[on\]\n")


class Switches(LlmCase):
    """Load on demand and Thinking mode, in Models > Local and Models > Main > Local."""

    def menu(self, menu, *picks, demand="off", think="on", rc=0, answer=None):
        return self.sh(MENUS + f'''ensure_host_deps() {{ :; }}; llm_summary() {{ :; }}; cfg_load() {{ :; }}; main_now() {{ :; }}
S_VM=5; S_LABEL=Qwen; S_ACTIVE=0; S_LIST="q|Qwen|running|20"; S_DEMAND={demand}; S_THINK={think}; R_MAIN_P=anthropic
llm_run() {{ echo "ran: $2"; return {rc}; }}; llm_refresh() {{ echo refreshed; }}
llm_vm_cmd() {{ echo "ran: $2 $3"; }}; step() {{ shift; "$@"; }}; llm_wait_model() {{ :; }}; llm_effort() {{ echo "effort: $5"; }}
vm_exec() {{ echo "LAN_IP=x"; }}; llm_gpu() {{ if (( S_ACTIVE )); then echo loaded; else echo stopped; fi; }}
{menu}''', vars=("STEPS_LOG",), env={"PICKS": "\n".join(picks)}, answer=answer)

    def test_both_screens_switch_it_on_without_a_question(self):
        for menu in ("local_model_menu", "local_main_screen"):
            with self.subTest(menu):
                r = self.menu(menu, "Load on demand", "Back")
                self.assertIn("row: Load on demand|[off]  always on the GPU\n", r.out, r)
                self.assertIn("ran: on-demand on\n", r.out)
                self.assertIn("row: Load on demand|[on]   off GPU after 15 min idle\n", r.out)
                self.assertRegex(r.out, "On the GPU: Local model on llama.cpp in VM 5|Qwen on demand in VM 5")  # a stopped server runs again

    def test_off_asks_first(self):
        r = self.menu("local_model_menu", "Load on demand", "Back", demand="on", answer="n")
        self.assertNotIn("ran:", r.out, r)
        r = self.menu("local_model_menu", "Load on demand", "Back", demand="on", answer="y")
        self.assertIn("ran: on-demand off\n", r.out, r)

    def test_a_failure_reads_the_vm_again(self):
        r = self.menu("local_model_menu", "Load on demand", "Back", rc=1)
        self.assertIn("refreshed\n", r.out, r)
        self.assertNotIn("Load on demand|[on]", r.out)

    def test_a_busy_vm_changes_nothing(self):
        r = self.menu("local_model_menu", "Load on demand", "Back", rc=2)
        self.assertNotRegex(r.out, r"refreshed|Load on demand\|\[on\]")

    def test_thinking(self):
        r = self.menu("local_model_menu", "Thinking mode", "Back", answer="y")
        self.assertIn("ran: thinking off\n", r.out, r)
        self.assertIn("effort: off\n", r.out)
        self.assertIn("row: Thinking mode|[off]\n", r.out)
        r = self.menu("local_model_menu", "Thinking mode", "Back", answer="n")
        self.assertNotIn("ran:", r.out, r)

    def test_fixed_options_come_before_the_models(self):
        r = self.menu("local_model_menu", "Remove a model", "Back")
        self.assertEqual(r.out.split("row: Back")[0], """[INFO] Server llama.cpp is off
row: Download a model
row: Remove a model
row: Load on demand|[off]  always on the GPU
row: Thinking mode|[on]
row: Configure llama.cpp
row: --|Models
row: Qwen|[on]   20 GB
""", r)
        self.assertIn("Nothing to remove", r.out)          # only the running model is there

    def test_many_models_use_pages(self):
        code = MENUS + """ensure_host_deps() { :; }; llm_summary() { :; }; llm_switch_to() { echo "switch: $2"; }
S_VM=5; S_LABEL=m1; S_ACTIVE=1; S_LIST="$(for i in {1..30}; do echo "n$i|m$i|$( ((i > 1)) && echo downloaded || echo running)|$i"; done)"
llm_gpu() { echo asked >&2; echo loaded; }; menu_per() { echo 26; }; local_model_menu"""
        r = self.sh(code, env={"PICKS": "More\nm30\nBack\nBack"})
        self.assertEqual(r.rc, 20, r)                      # Back on page 2 shows page 1, there it leaves
        self.assertEqual(r.out.count("row: --|Models, page 1 of 2\n"), 2, r)
        self.assertEqual(r.out.count("row: --|Models, page 2 of 2\n"), 2)
        self.assertIn("switch: switch n30\n", r.out)
        self.assertEqual(r.out.count("row: More\n"), 2)
        self.assertEqual(r.err.count("asked"), 2)          # as it opens and after the switch, not for a page

    def test_the_vm_says_how_they_are(self):
        r = self.sh('''vm_exec() { [[ "$*" != *MODEL_LABEL* ]] || echo "Qwen (official)|on|on"; }; llm_vm_cmd() { :; }
llm_scan 5; echo "$S_LABEL/$S_THINK/$S_DEMAND"''')
        self.assertIn("Qwen (official)/on/on\n", r.out, r)

    def test_main_names_it(self):
        r = self.sh(MENUS + '''provider_rows() { :; }; S_VM=5; S_LABEL=Qwen; S_ACTIVE=1; S_DEMAND=on; llm_summary() { :; }
CFG_FRESH=1; FB_PROVIDERS=(); main_menu''', config="model:\n  provider: anthropic\n  default: c\n")
        self.assertIn("row: Local|[off]  on demand in VM 5\n", r.out, r)


class PointHermes(LlmCase):
    SETTINGS = "LLAMA_API_KEY='k'\nLAN_IP='192.0.2.1'\nPORT='8080'\nMODEL_ALIAS='q'\nMODEL_LABEL='Qwen'\nCTX='1000'\n"
    LOCAL = "providers:\n  local:\n    base_url: http://192.0.2.1:8080/v1\n"

    def point(self, config, fail_on="", main="", strict=True):
        cli = f'case "$3" in {fail_on or "none"}) exit 1 ;; esac; echo "set $3" >> "{self.tmp}/set"'
        return self.sh(MENUS + '''llm_effort() { :; }; llm_tools() { :; }; smoke_test() { :; }; local_fallback() { :; }
llm_point_hermes; echo finished''', config=config, dotenv="", stubs={"curl": ""}, strict=strict,
                       env={"HERMES_CLI": cli, "LLM_DATA": self.SETTINGS, "LLM_MAIN": main})

    def test_a_failed_setting_is_reported(self):
        for key in ("LLAMA_API_KEY", "providers.local.default_model", "model.default"):
            for strict in (True, False):
                with self.subTest(key, strict=strict):
                    r = self.point("model:\n  provider: local\n  default: q\n" + self.LOCAL, fail_on=key, strict=strict)
                    self.assertEqual(r.rc, 1, r)
                    self.assertIn("[FAIL]", r.err)
                    self.assertNotIn("by default", r.out)

    def test_a_missing_provider_is_added_when_hermes_refuses_the_setting(self):
        r = self.point("model:\n  provider: local\n", fail_on="providers.*")
        self.assertEqual(r.rc, 0, r)
        self.assertIn("providers:\n  local:\n", self.cfg.read_text())

    def test_a_model_without_a_provider_stays_main(self):
        r = self.point("model:\n  default: claude-x\n" + self.LOCAL)
        self.assertIn("Main stays claude-x", r.out, r)
        self.assertNotIn("model.provider", (self.tmp / "set").read_text())

    def test_the_same_server_under_an_old_name_becomes_local(self):
        r = self.point("model:\n  provider: custom\n  base_url: http://192.0.2.1:8080/v1\n" + self.LOCAL)
        self.assertIn("set model.provider", (self.tmp / "set").read_text(), r)
        self.assertEqual(self.cfg.read_text(), "model:\n  provider: custom\n" + self.LOCAL)


class Shortcuts(LlmCase):
    KEYS = "ANTHROPIC_API_KEY=a\nOPENAI_API_KEY=\nVENICE_API_KEY=v\n"

    def sets(self, r):
        return [c.split("config set model_aliases.", 1)[1] for c in r.calls if c.startswith("docker") and "config set model_aliases." in c]

    def test_an_old_model_and_a_missing_one_are_set_and_the_rest_left(self):
        opus = self.sh('echo "$LLM_OPUS"', vars=("LLM_OPUS",)).out.strip()
        r = self.sh("cloud_shortcuts 1", vars=NAMES, dotenv=self.KEYS, env={"HERMES_CLI": ":"}, config=(
            "model:\n  default: q\nmodel_aliases:\n  sonnet:\n    provider: anthropic\n    model: old\n"
            f"  opus:\n    model: '{opus}'\n    provider: anthropic\n  local:\n    provider: local\n    model: q\nz:\n  a: 1\n"))
        self.assertEqual(r.rc, 0, r)
        self.assertEqual([s.split()[0] for s in self.sets(r)], [f"{n}.{k}" for n in ("haiku", "sonnet", "deepseek", "uncensored")
                                                                for k in ("provider", "model")], r)

    def test_up_to_date_changes_nothing(self):
        have = self.sh("cloud_aliases 1", vars=NAMES, dotenv=self.KEYS).out.split("\n")[:-1]
        config = "model_aliases:\n" + "".join("  {}:\n    provider: {}\n    model: {}\n".format(*h.split()) for h in have)
        r = self.sh("cloud_shortcuts 1", vars=NAMES, dotenv=self.KEYS, env={"HERMES_CLI": ":"}, config=config)
        self.assertEqual((len(have), r.rc, self.sets(r)), (5, 0, []), r)

    def test_a_venice_key_adds_the_provider_once(self):
        for config, added in (("model:\n", True), ("providers:\n  venice:\n    base_url: https://v\n", False)):
            with self.subTest(added=added):
                r = self.sh("cloud_shortcuts 1", vars=NAMES, dotenv=self.KEYS, env={"HERMES_CLI": ":"}, config=config)
                self.assertEqual(any("config set providers.venice.base_url" in c for c in r.calls), added, r)

    def test_the_old_shortcut_goes_without_a_venice_key_but_not_the_owners_own(self):
        block = "model_aliases:\n  deepseek:\n    provider: openrouter\n    model: {}\nz: 1\n"
        for model, left in (("deepseek/deepseek-v4.1-flash", "z: 1\n"), ("deepseek/other", block.format("deepseek/other"))):
            with self.subTest(model):
                self.sh("cloud_shortcuts 1", vars=NAMES, dotenv="OPENROUTER_API_KEY=r\n", env={"HERMES_CLI": ":"},
                        config=block.format(model))
                self.assertEqual(self.cfg.read_text(), left)

    def test_no_key_no_shortcut(self):
        r = self.sh("cloud_shortcuts 1", vars=NAMES, dotenv="TELEGRAM_BOT_TOKEN=1\n", config="model:\n")
        self.assertEqual((r.rc, self.sets(r)), (0, []), r)

    def test_a_refused_setting_is_an_error(self):
        r = self.sh("cloud_shortcuts 1 || echo failed", vars=NAMES, dotenv=self.KEYS, config="", env={"HERMES_CLI": "exit 1"})
        self.assertEqual(r.out, "failed\n", r)

    def test_a_cloud_main_model_drops_the_local_limits_and_gets_its_shortcuts(self):
        r = self.sh(MENUS + 'smoke_test() { :; }; R_MAIN_P=local; role_apply main anthropic "$LLM_SONNET" Anthropic', vars=NAMES,
                    dotenv=self.KEYS, env={"HERMES_CLI": ":"}, config=(
                        "model:\n  default: q\n  provider: local\n  context_length: 65536\n"
                        "providers:\n  local:\n    context_length: 65536\n"))
        self.assertEqual(r.rc, 0, r)
        self.assertEqual(self.cfg.read_text(), "model:\n  default: q\n  provider: local\nproviders:\n  local:\n    context_length: 65536\n")
        self.assertIn("sonnet.model", "\n".join(self.sets(r)))


class ChatPlugins(LlmCase):
    def test_a_change_to_either_plugin_is_seen(self):
        for name in ("uncensored-guard", "local", "daily-chat"):
            with self.subTest(name):
                self.write(f"data/plugins/{name}/__init__.py", "one")
                before = self.sh("chat_plugin_sum").out
                self.write(f"data/plugins/{name}/__init__.py", "two")
                self.assertNotEqual(before, self.sh("chat_plugin_sum").out)


class Effort(LlmCase):
    def effort(self, current, think, *accepted):
        return self.sh(f'''hermes_effort() {{ echo "{current}"; }}
effort_ok() {{ [[ " {" ".join(accepted)} " == *" $4 "* ]]; }}
llm_effort 1 http://h k my.model {think}''', env={"HERMES_CLI": ":"})

    def sets(self, r):
        return [c.split("config set ", 1)[1] for c in r.calls if c.startswith("docker") and "config set" in c]

    def test_levels(self):
        for cur, think, accepted, want in (
                ("medium|medium|1", "on", ("low", "high"), ["agent.reasoning_overrides.my-model low"]),
                ("medium|medium|1", "off", ("none", "low"), ["agent.reasoning_overrides.my-model none"]),
                ("low|low|1", "on", ("low", "high"), []),
                ("medium|medium|0", "on", ("high",), ["agent.reasoning_effort high"]),
                ("medium|medium|1", "on", (), [])):
            with self.subTest(cur, think=think, accepted=accepted):
                r = self.effort(cur, think, *accepted)
                self.assertEqual(self.sets(r), want, r)
                self.assertEqual("refuses" in r.err, not accepted)


if __name__ == "__main__":
    unittest.main()
