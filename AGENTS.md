# Agent rules

Personal Proxmox homelab repo: one-click installers and host tools.
Browser tools live in `therepos/extensions`, Windows scripts in `therepos/windows`,
MCP servers in `therepos/mcp` (Docker images, deployed via `therepos/docker`).
Scripts are fetched raw from GitHub `main` and run on the PVE host, so `main` must always work.

<!-- BEGIN shared: only edit in therepos/.github -->
## Shared rules

Only edit in therepos/.github.
These apply in every therepos repo. This repo's own rules, outside this section, win where they differ.

### Owner

- The owner is non-technical. Discuss first and show a plan or mock; change nothing until the owner says "build".
- Answer with the conclusion in plain words, one to three sentences. Explain only when asked.
- Say what was verified and what was not, and name what the owner should try: most things cannot be tested from here.
- When the owner corrects a name, wording or format, apply it everywhere in the same change and record the rule
  in AGENTS.md, so it is not corrected twice.
- Before adding a rule to a repo, read the shared rules: if it is already there, add nothing; if it holds for
  every repo, add it in therepos/.github.
- When a new technical term comes up, propose a one-line entry for GLOSSARY.md in therepos/.github: it is the owner's
  recall aid for technical words, not for everyday ones.
- On a voice call, do not read results aloud: say they are in the chat, and keep the talk for discussing the approach.

### Documents

- Recall notes are written for the owner: README.md, docs/ and guides. Rules are written for assistants: AGENTS.md.
- History, reasons and plans go in AGENTS.md or log.md, never in recall notes.
- Recall notes start at `## Usage` with no title, use `##` headings only, and end with References, then Resources.
- Usage is one line: what it does and where.
- A tree shows names only, with nothing beside the lines. Notes go under the tree, in its order, as
  `- **label** - text`.
- A note is one line, about 100 characters and 180 at most. It opens with a plain word, never code.
- A note says what the item is for, or the one thing easily forgotten. Leave out what the name already says.
- `ci-readme.yml` checks recall notes with `.github/scripts/lint-readme.py` from therepos/.github.

### Files

- AGENTS.md sits at the repo root. CLAUDE.md holds only `@AGENTS.md`, so every assistant reads the same rules.
- Workflows are named `ci-<name>.yml`. Helpers used only by workflows live in `.github/scripts/`.
- Interface text is for non-technical users: short labels, no jargon, errors that say what to do.

### App icons

- A guide, not a formula: the owner likes an icon that feels subtly raised without trying hard.
- The mark is flat: one bold shape in few colours, with no glow, gradient or depth drawn on it.
- The raised feel comes from the tile: choose one whose edge the phone can show. A dark tile fades softly from
  top to bottom and is never pure black, which hides the edge.
- Draw it at the scale of the other therepos icons, and mock it beside them on a light and a dark wallpaper
  before building.

### Safety

- Never commit tokens, passwords, LAN IPs, serial numbers, MAC addresses or personal data: most repos are public.
  Write `<host-ip>` in examples.
- No AI model names in commits, comments or docs.
- Push to `main` only as this repo's own rules say; with no rule, ask first. In some repos a push to `main`
  publishes a release.
- Run negative tests on a temp copy, never via `git checkout`, which drops uncommitted edits.
- Check each edit landed before reporting it.
- In cloud sessions use `gh api repos/...`: `gh pr` and other GraphQL commands are blocked there.
<!-- END shared -->

## Layout

- Root: docs only (`AGENTS.md`, `CLAUDE.md`, `README.md`, `log.md`), plus `apps/`, `scripts/`, `tests/`, `docs/`, `sites/`, `.github/`.
- Readmes (README.md and docs/) follow Shared rules > Documents; README.md is the model. Also: a name that needs code
  marks (`<id>.pw`) goes in the text after a plain label, such as its folder (`- **root** - `, then the file and what
  it is); Usage never says how to fetch or run the script, which README.md says once. Leave out steps the script asks
  or shows itself, how it works inside, file modes and defaults. Sub-notes follow the tree: an item inside another
  that has a note is indented 2 spaces under it, and a submenu with noted options gets a note of its own. Arguments
  come after the recap, in code marks: `**Settings** - stream quality and a fixed address: ` then `settings [performance|ip]`.
  The checker's master copy is `.github/scripts/lint-readme.py` in `therepos/.github`, which other repos call.
  `scripts/lint-readme.py` here is a copy of it, kept so lint and the tests run offline (`--fix` joins wrapped and
  converts numbered notes): change both together, with the `readme` skill in `therepos/skills`.
- README.md: Usage, Structure (repo tree), Shared (the blocks of sync-codes.sh), References.
- `docs/`: one readme per setup script, `<setup-name>.md`: Usage, a Structure tree (the menu), an App
  tree (where things live), and a Commands tree when the app adds chat commands, linked from
  README.md > References. It explains only its own app and
  never mentions other setup scripts.
- `apps/`, flat. Main scripts, run by users and listed on the script page: `setup-<app>.sh` (menu-driven
  installer, run as root on the PVE host; docker-related ones such as `setup-portainer.sh` run on the Docker VM)
  and `report-<subject>.sh`. Supporting scripts, run only by a main script: `<app>-<whatitdoes>.sh`
  (`hermes-data.sh`, `pve-nosub.sh`, `vm-disk.sh`), named after the `setup-<app>.sh` that owns it; another
  main script may call it too (`setup-vm.sh` > NVIDIA driver runs `pve-gpu.sh`). Each part is one lowercase
  word. Lint checks the names.
- A script in `apps/` should stay at or under 100000 bytes (lint warns): move a large feature or embedded file out
  instead, e.g. `hermes-llm.sh`, `hermes-accounts.sh`, or `hermes-github.py`, the Python
  helper setup-hermes downloads into the container (line 2 `# Run by setup-hermes.sh, ...`; lint checks only `.sh`).
- A renamed main script keeps its old file as a stub (`# Moved: <new>.sh` in the header; the script page leaves it off)
  that runs the new one with the same arguments, as timers, shortcuts and older installers fetch the old address; the
  new script moves an old install on its first run (`setup-backup.sh` became `setup-recovery.sh`: `migrate_name`
  moves `/etc` and `/var/lib` folders, units, the udev rule and the shortcut).
- A script is a main script only when users start it themselves. Host-only features belong to `setup-pve.sh`
  (`pve-*.sh`), anything that exists to serve a VM to `setup-vm.sh` (`vm-*.sh`); a script with a host side and
  a VM side detects where it runs and is offered in the menu of each side.
- Docker compose files live in the private repo `therepos/docker` as `<name>-compose.yml`;
  deploy them with `apps/setup-portainer.sh` (variables use `# hint:` comments)
- A Docker app's port, in an installer too, is the one the Ports list in `therepos/docker`'s README gives it (36XX
  Productivity: 3600 `firefly3`); a new app gets its port added to that list first.
- Images we build from a modified upstream app are named `<upstream>-mod` (repo, image `ghcr.io/therepos/<upstream>-mod`,
  container), e.g. `metube-mod`. Each keeps a `VERSION` file (CI tags `:<version>` and `v<version>`), shows
  `<upstream>-mod v<version> · <Upstream> <version>` in its UI, and ships `<upstream>-compose.yml` and
  `<upstream>.env`; its compose is the same file as `therepos/docker`'s, so change both together.
- `scripts/`  repo helpers, never run by users (docs generator, shared-block sync, lint). Header like the installers but
  without the bootstrap: line 2 `# Purpose:`, a `# ===` fence, a terse `# Usage:` block, a closing fence.
- `tests/`  `test_<script without its dash>.py`, Python standard library only, header like `scripts/`. `harness.py` runs
  one function of a script (`Script("apps/x.sh").run("code", stubs={"qm": "echo ok"}, paths={"/etc/pve": tmp})`) or the
  whole of it (`.main("arg")`) with stub commands first on `PATH`, no terminal (or with `keys=[("Port", "81\r")]` on one, pressing each once its text shows) and temp paths, and imports a Python helper
  (`load_py`). A test never reaches the network or a real path: stub every command that would. `ci-test.yml` runs them on
  every PR and push. A bug fix comes with a test that fails without it.
- `sites/<project>/`: public pages Cloudflare publishes from `main` (`wrangler.jsonc` and `public/`), the same setup as
  `mcp-tasks/site` in `therepos/mcp`. The folder has the Cloudflare project's name; there: deploy command
  `npx wrangler deploy`, root directory `/sites/<project>`, watch path `sites/<project>/*`, preview builds off. Routes
  stay on the Cloudflare project. `hermes-privacy` is the privacy policy Google asks for; it keeps
  `html_handling: none`, as only `/privacy.html` is routed to it and the rest of that hostname is Hermes.
  `docs/sites.md` is the owner's guide to them; keep it in step.
- The script page (therepos.github.io/proxmox) is built by CI from each script's lines 2-4 with
  `scripts/docgen-pages.py` and deployed to GitHub Pages; nothing is committed.
- Script page: title `Proxmox Scripts`, one row per script (name with its version below, purpose, icon buttons: copy command and
  download; hover text `Copy command` / `Download .sh`), GitHub icon link in the footer.
  The row name is the script's own `# Name:` line (lint checks): Title Case words, acronyms and product
  names as spelled (`LM Sensors`, `GitLab`); as in `Report System`, `VM Create`.
  A supporting script has no bootstrap; line 2 is `# Run by setup-<app>.sh, menu option "<option>". Not run directly.`
  and it is left off the page.

## Installers

Each script is standalone: it runs via `bash <(wget ...)` and sources nothing.

- Name: `setup-<subject>.sh`. `setup-vm.sh` calls app steps by that name (`docker` -> `setup-docker.sh`).
- Header: line 2 the bootstrap, `# bash <(wget -qLO- <raw URL of this file>?$(date +%s))`, line 3 `# Name: <display name>`,
  line 4 `# Purpose: <one line>` (the docs generator reads both), then a `# ===` fence. Optional terse `# Usage:` / `# Note:` lines below.
- Version: the first line after the header is `SCRIPT_VERSION="yyyy.mm.dd.n"` (every script in `apps/`, UTC date).
  `scripts/lint.sh --fix` adds it and gives a new one to every script that changed since the base (`n` counts up within
  a day); lint fails a changed script that kept its old version. A change to a supporting script (`apps/<app>-*.sh|py`)
  counts as a change to its `setup-<app>.sh` too, so that banner shows whether this run fetched the latest of every part. The banner of the main menu shows it dimmed after the
  title (`Portainer  v2026.12.20.1`), so a rerun shows whether the latest copy came from GitHub.
- Then `set -euo pipefail` and the shared blocks; the `root` block, with `SCRIPT_URL` above it, is the root check.
- Shared blocks: the regions between `# >>> <name>` and `# <<< <name>` are copies of the blocks in
  `scripts/sync-codes.sh` (`admonition` = ok/info/warn/fail, banner, the live line (`live_line`, `busy`/`busy_done`) and the machine check `need_host`/`need_vm`, `menu` = the menu helper, `question` = below, `shortcut` = below,
  `steps` = the steps of long installs, `autofix` = the permission auto-fix cron job, `root` = below). Never edit inside the
  markers; edit the block in `sync-codes.sh`, then run it or `scripts/lint.sh --fix`. Per-script code goes outside.
  Shared look and behaviour belongs in a block, so changing it never touches a script's features.
- Status and instruction lines are terse: no filler such as "the copy of" or "then Enter" (`Restore paperless 2026-12-01`,
  `A key opens an item. Space marks several`).
- Output only through `ok`, `info`, `warn`, `fail` (`fail` exits). On a screen with messages all other text (a line that
  goes on, a list, a summary before a question, log lines) starts under the message text, 7 in, through `cont`
  (admonition block), never typed spaces (lint checks, `--fix` turns plain lines into it): `cont "  - item"` for a list,
  `cont --whole "<command or address>"` for what is copied, `<command> | cont` for output of a program. Only a page that is
  a title and plain text (Guide, `--help`) keeps its 2 in. A command that has a fallback or a message for its failure
  prints no error of its own (`curl -fsL`, without `-S`), and a message names what was done, not what was tried first. Each message
  is one line of at most 72 characters after the tag (lint checks the literal text): a summary, not a list of items
  (`USB drive: 5 items saved, 5.0 MB new`); details go to History, a log or a `Full report` option.
- A screen is 79 wide: the 7 of the tag and the 72 of a message. The rules of a title and of a menu are that wide, so
  no written message runs past them. In a window narrower than 80 columns all of it narrows to the window (`_screen`,
  read for every title). A message that grows past the width with its values (a path, a list of versions) goes on
  under its own text, cut at a space; `_put` in the admonition block does that, never a script by hand.
- Say each thing once. An action on several items ends with one line and a count (`Completed: 9 commands added`), not a line per
  item, unless items can fail one by one; then only those that failed get their own line. Leave out what the title or
  status line already says (where the commands show). No closing lines that repeat the steps above them: a last
  `... ready` line is itself a step that checks it. Before adding a message, ask what the user would do differently
  after reading it; if nothing, drop it.
- Colours are the 16 standard terminal colours, the same as therepos/windows except `[ASK?]`: banner Cyan, `[INFO]` Gray, `[WARN]`
  Yellow, `[FAIL]` Red, `[ OK ]` Green, `[ASK?]` Magenta (bright, so a question stands out; never
  the amber of `[WARN]`), rules and dimmed options DarkGray.
- Every screen's title is the whole path from the main menu of its script: `Hermes > Connector > Google > Status`, a step
  of a wizard and the end of an install too (`Hermes > Install > Step 2 of 4: Telegram`, `Immich > Install > Completed`).
  The main menu's title is the script's name alone, with its version. The path starts at `$_TOP`: set once under the
  shared blocks (`: "${_TOP:=Hermes}"`), or, in a script started from a menu, the path of that screen. So every title is
  `banner "$_TOP > Settings"` (lint checks). One wider than the screen loses its middle steps
  (`Recovery > ... > Browse > immich`); the helper does that, and `_MENU_TITLE` keeps the whole path.
- Screen titles use `banner "$_TOP > Title"` (admonition block): a `====` line, the title, a `====` line. A menu screen is
  `banner`, one status line (`ok`/`info`), then `menu`. Option titles are short and self-explanatory.
  A note beside an option stays only when it helps the user decide. A current value (`"Port|8080"`) or what a choice costs
  (`always on the GPU`) does; what an option is or does (`smarter, slower`) does not. Group related options in a submenu instead. An option that
  turns something on or off shows its state beside its name (`"Shortcut|[on]"`, the helper draws `[on]` green and
  `[off]` dimmed); choosing it flips it on the same screen: the
  row shows the result, so its branch ends with `menu_stay` (menu block; lint checks), which shows the menu again at once
  with no stop, a cancelled question too. Only a warning (`warn`), or a result to read that the screen does not
  show, keeps the stop. A cancelled question, an empty answer or a kept value
  ends with `cancelled` (`cancelled "Batch size unchanged"`; lint checks), never `info "Cancelled."`, and a new value the
  screen's status line shows ends with `menu_stay`: both show the menu again at once. Turning off asks `[y/N]` first only when the same key does not bring it
  straight back (a token or folder to enter again, a restart, a service that stops); never for a Webmin button or No sudo.
  A switch never opens a menu of its own (lint checks): what belongs to it while it is on is a row beside it (`GitHub token`).
  The same holds at every depth: a submenu stays open until Back, and a value set, a cancelled question or an empty answer
  shows the menu it came from again, never ends the script or falls back to a menu higher up. A list where one item is in use (models,
  providers) marks it the same way: `[on]` for that item, `[off]` for the rest, never words such as `running`.
- A Status screen is a list of checks: one `ok`/`warn`/fail line per check stating only the result, then a count
  (`8 passed, 1 warning, 1 failed`), then `To fix:` with one numbered line per problem: its name, what is wrong, what to
  do (`2. Config: config.yaml cannot be read. Choose Update to repair it.`). Several things wrong in one check are as many
  lines. There is no report behind it: what the user needs is on the screen, the rest is in the log.
  Settings that are neither right nor wrong share one `info` line.
  It shows only what is set up: a part that was never set up, or is switched off, gets no line, warning or note (never
  `Telegram off` or `Sandbox none`). Half set up, expired or not reachable is a problem, with its step under `To fix:`.
  Advice goes in the guide. A check whose result is a value names it first: `Shared folder: /mnt/x, read and write`.
  A group of switches is one state, never its names: `Custom commands on`, `Custom commands on: 7 of 9`.
- A status line whose result is a list shows one item a line, never commas: the first item beside its heading, the rest
  under it, and the items of every list on that screen in one column. `listed ok "Commands:" 9 "${names[@]}"`
  (admonition block; lint checks) does it, 9 being the longest heading of the screen. An item may have a second column
  (an address, or what is wrong: `sign-in expired`, `missing`, which makes the line `[FAIL]`):

  ```
  [ OK ] Commands: /gc
                   /gcal
  [ OK ] Skills:   gmail-accounts
  [ OK ] Accounts: owner      name@example.com
                   secondary  other@example.com
  ```

- Menus use the helper: `menu "Install" "Status" "Back"`, then
  `case "$CHOICE" in Install) ...;; Status) ...;; Back) ...;; esac`, matching on names, never numbers.
  Three keys are the same on every screen, so users learn them once: Esc is `Back`, one screen at a time, `>` or Right
  arrow is `More`, and `0` exits the script (from a supporting script too). `<` and Left arrow go back as well, which no
  screen shows. Nothing jumps to the main menu. Every screen but the
  main menu has `Back`, a picker inside an action too (Back cancels it); the main menu is the one menu without
  `Back`, marked by a `# Main menu` line above the call (lint checks), and holds at most 9 options, so every key is a
  number (lint checks): group related ones in a submenu, as Connector in `setup-hermes.sh`. On it Esc does nothing. The
  helper draws `More` (`>`) and `Back` (`Esc`) last, More above Back, whatever order the caller gives, then `0 Exit`.
  It shows each key as a DarkGray block 5 wide with the key centred, so `Esc` fits the same column (keys 1-9, then a-z) with `0 Exit` last, dims the labels of
  `Back`, `More` and `Exit`, and shows `Choose 0-N [x]:`, x being the key Enter picks; one keypress picks. Up/Down move
  a highlight (the row's key a White block, `>` without colours; the same in therepos/windows) that starts on the last
  choice and is redrawn in place; Space picks the highlighted row and
  Enter picks it too, so Enter repeats the last choice; with no last choice nothing is highlighted, so a stray Enter
  does nothing. Left arrow picks `Back` and Right arrow `More` (nothing on a menu without them; the same in
  therepos/windows). `Back` and `More` show `Esc` and `>` in their key block; the other rows are keyed
  1, 2, 3 ... skipping them, so the range leaves them out (`Choose 0-2`). `MENU_DEFAULT=<option>` on the line before `menu` makes Enter pick that option instead while the
  highlight is on a checklist item (`[on]`/`[off]`) or nowhere, so in a checklist Space toggles the highlighted item
  and Enter finishes, and Enter on another row (`All`, `Add a folder`) picks that row; after `menu`, `_MENU_VIA` is `key`, `space` or
  `enter`, for a list where a key opens a row and Space marks it (Restore in `setup-recovery.sh`); there the highlight starts on the first item when there is
  no last choice, so Space works at once. After a pick the helper waits 0.3 s to drop an
  Enter typed out of habit, so it never answers a prompt; `Back`, `More`, Space and the on/off rows of a checklist go on
  at once and the next menu ignores that Enter instead (`MENU_QUICK=1` on the line before `menu` does the same for a list
  of switches that ask nothing, as in Webmin's Custom Commands). `MENU_MULTI=1` on the line before `menu` lets Shift+Up/Down extend the
  highlight to a range (every row in it highlighted, `>` on each without colours); Space on a range sets
  `CHOICE=__RANGE__` and `MENU_RANGE` to its option names, the range stays highlighted when the menu shows again, and
  a plain arrow or a key ends it. The cursor is hidden while the rows are redrawn in place (some terminals leave a
  block where it passed). Without `MENU_MULTI`, or where the terminal sends plain arrows for Shift, Shift+arrow
  moves like an arrow.
  Fixed options come first, in numbers (1, 2, 3). Items in a list that grows come after, in letters (a, b, c).
  The option `"--|Models"` does that: it draws a space, the heading and a line, and the rows after it are keyed a, b, c
  (at most 26, with at most 9 before it: one key each). Under the last letter stands a dashed line, then `More` and
  `Back`, so those two are not part of the list; a menu with only numbers has no line or gap there. The prompt follows what is
  shown (`Choose 0-5 or a-b`). A fixed option keeps its number: it always shows, and says so when it has nothing to do.
  First of all, with no fixed option before it, it gives the letters alone and no heading is drawn. `choose_long` gives
  letters by itself and takes fixed options and a heading too (`choose_long "<status>" "New account" "--|Accounts"
  "${opts[@]}"`). Lint refuses a list picked from without it (`# Fixed options` above the menu for one that cannot grow,
  such as the cloud providers). What follows a switch (`always on the GPU`) and a size in
  the same menu start in one column: no padding in front of the size.
  A generated option list (`menu "${opts[@]}" "Back"`) is handled by a `*)` branch. Menus hold at most 35 options (26 as letters):
  a list that can grow (accounts, items, copies) goes through `choose_long "<status>" "${opts[@]}"` (menu block)
  instead, which pages it to fit the terminal (`menu_per`, at most 26 per page) with `More` for the next page, `Back` to the previous one and `Page 1 of 2` on
  the status line; never split a list into ranges. Never print a menu by hand
  (lint checks); a picker inside a `$( )` cannot use it, so set a global instead.
- Picking several items from a list is a checklist, never a run of questions or a value stepped through more than two
  states: its key, or Space on the highlighted row, turns one item on or off (`"name|[on]  size"`) and redraws the
  list with the highlight kept on it; `All`, `None` and `Done` come first as 1, 2 and 3 and the items after them as
  letters. `All` and `None` change every item (the standard names, the same in therepos/windows; never `All on`/`All off` or `Add all`/`Remove all`), the status line counts what is on (with
  nothing on, it says Space or a key turns an item on or off and Enter is done), and `MENU_DEFAULT=Done` on the line
  before `menu` makes Enter finish. With `MENU_MULTI=1` too, Shift+Up/Down marks a range and Space turns all of it on,
  or off when all of it was on.
  Changes save as they are made. A second property of the items gets its own short checklist.
- Menus loop: the main menu until `0 Exit`, a submenu until `Back` (or Esc), so changing several things never needs another
  run. What users change often (each backup destination and what it backs up) sits one step from the main menu
  (Backup > USB), not under Settings.
- One title per screen. A choice other than Back clears the screen under `banner "<title> > <choice>"`, so an action needs
  no banner of its own for that path; its own first banner replaces it (only blank lines may come before it).
  Never draw a title by hand (`echo` plus a `====` line; lint checks).
  A supporting script started from a menu choice is run with `MENU_ROW="$_MENU_ROW" MENU_FROM="$_MENU_TITLE"`: its `$_TOP`
  is then the path of the screen the choice opened (lint checks), and its first banner replaces that one instead of
  adding a second title. Its first menu's Back runs `menu_leave` (exit 20), never `exit 20` (lint checks); its `0` exits
  22. The caller hands the exit code to `menu_sub "$rc"` (menu block), which acts on
  it as the same key there: Back shows the caller's menu again with no stop, 0 exits; `menu_sub` returns 1 for any other
  code (`hermes-llm.sh`, `hermes-sandbox.sh`).
  When the loop comes back to the same menu banner after output (other than an on/off row, `menu_stay`), the helper first
  shows a dashed line and the rows `Esc Back` and `0 Exit`, drawn like a menu with Back highlighted, so Esc and Enter
  show the menu again (`1` too, from habit),
  so the result is the last thing on screen. An action that returns to a screen with another title (Remove
  destination in `setup-recovery.sh`) calls `menu_pause` after its output for the same stop; one that goes straight on
  to a screen whose status line says what happened (setting up a destination opens its screen) calls `menu_back`.
  A banner inside an action is a plain heading.
- Confirm destructive actions with a typed `[y/N]` (`question`, needs Enter); menus never need Enter.
- A question is one short line of at most 72 characters that gives a count, never a list of names (lint checks):
  `Remove all 9 commands? [y/N]`. The names are on the screen it came from.
- Every question and typed value goes through `question [-s] <var> "Port [8080]: "` (question block; lint checks), `-s` for
  a hidden value, never `read </dev/tty`, `rm -i` or a prompt of Python's own. It puts the `[ASK?]` tag in front, so its
  text lines up with the messages; neither it nor a helper over it (`ask`, `yesno`, `askyn`) is given the tag or spaces.
  `Choose 0-N` under a menu keeps its 2 spaces. An entry to correct is a `warn`, never a plain `echo`.
- No question is a dead end. Under every one, `[y/N]`, `[Y/n]` and hidden values too, after an empty line, stands the row
  `Esc  Back`, drawn as on a menu and gone once it is answered. Esc goes back to the screen the question came from, also
  with something typed; `<` is a letter like any other, as it can be part of an answer. Enter alone keeps the value in
  brackets, or what the text says Enter does (`(Enter leaves it empty)`), and is Back where there is neither. So never
  `(Enter cancels)` in the text (lint checks).
- `question` returns 1 for Esc (`_BACK=1`) and 2 with no terminal, and every call says what happens then (lint checks):
  `|| { cancelled; return 0; }`. Back changes nothing: ask before the first change, undo what was made for the answer, or say
  what stays. It is never yes: where no terminal means yes, tell them apart with `_BACK`. Steps of a wizard go one step back.
  Inside `$( )` use the exit code, as `_BACK` is lost there. A Python part asks through the same
  function, its source passed in `QUESTION="$(question_code)"` (`setup-portainer.sh`, `setup-recovery.sh`).
- What the owner has left to do after a job that worked comes last, under `To fix:` after `Completed:`; the start only
  states the fact (`GPU not available. Photo analysis will use CPU.`), never an instruction while the job still runs.
- Status messages follow one standard here and in therepos/windows; change both together. Five tags, each 6 wide: `[ OK ]` done or
  as it should be, `[INFO]` a neutral fact or `Cancelled`, `[WARN]` take care, or an entry to correct,
  `[FAIL]` it did not work, `[ASK?]` a question or a value to type. The text says the result without repeating the tag (no `Done`, `ERROR`, `FAILED`,
  `Warning:`). The last line of a job with several steps or items starts with `Completed:` and gives what changed and what did
  not (`Completed: 1 command updated, 8 already up to date`, `Completed: updated in 1:20, 1 step failed` as `[WARN]`), never
  `1 of 9`, which reads as progress (lint checks); one plain action does not (`Shortcut added`). While something runs there is one live line, `[ /  ] 3 of 8  Label  0:15`: the turning `/` sits where
  the tag comes, the count only when the total is known, no drawn bar. It is replaced by `[ OK ] Label  0:15` or by
  `[FAIL]`, the last log lines and `Full log:`. Only `live_line` (admonition block; `live` in the Python of
  `setup-recovery.sh` and `setup-portainer.sh`) draws it, never a script's own spinner (lint checks).
- Every wait is live, new scripts included: `step` for the slow commands of an install, `working "Restarting X..."` for a
  single one between them (its `ok` ends it and shows the time; so do `info`, `warn`, `fail`, a banner, a menu and
  `step`), `busy`/`busy_done` for a read whose result is not a line. An `info "..."` ending in dots is refused (lint).
  Nothing else may print or ask while one runs: silence the command, or call `busy_done` first. Before a script or
  step that shows lines of its own, say what follows with a plain `info` without dots.
- Long installs run their slow commands (apt, builds, downloads, image pulls) as `steps <total> <log>` and
  `step "Label" cmd...` (steps block), which shows that live line. A step runs in a subshell: it must not prompt
  or set variables the script needs, and its `ok`/`warn` lines go to the log, so wrap commands, not whole features.
  `set -e` is off inside a function run as `step ... || fail`: end each of its commands that can fail with `|| return 1`.
  The live line shows on a terminal and in a Webmin button. Where no line can be redrawn (a scheduled run, output
  saved to a file) each step starts with `[INFO] 3 of 8  Label`, and `still working  0:15` follows every 15 s. Never send a
  step to `/dev/null`: that hides its start; `STEP_QUIET=1 step ...` drops only its output and closing line.
  A counted job leaves one line per step, so the lines add up to the total: `STEP_QUIET=2` for a step with output of its
  own, `step_skip "Label"` (`not needed`) for one that turned out unnecessary. A wait longer
  than a few seconds in anything a button runs is a step. A job that runs other scripts counts all their steps in one
  total: it passes `STEPS_OF` (all steps) and `STEPS_DONE` (those before it), and ends with a line that says it is finished.
- With no terminal a question takes the safe default. Only a wait for any key reads `</dev/tty` itself (`read -rsn1`).
- The example name of an account is `personal` everywhere, in prompts, messages and skills (`Account name (e.g. personal): `),
  never a family member.
- Text on screen never says `you` or `your` (lint checks): `point the Cloudflare tunnel at that address`. The Google
  account stored as `you` shows as `owner`.
- Users are non-technical: ask only what has no safe default. Messages say what happens or what is asked, without
  self-evident advice (where to keep a password) and without naming another script that shares a setting
  (`Alerts go to <address>.`, not `(settings shared with setup-recovery)`). An install's recommended settings are one
  form, never a `Use these?` question or a run of prompts: its screen is a menu with the action first and
  `MENU_DEFAULT` on it, each setting a row with its value (`"Data folder|<value>"`), then `Back`, and
  `MENU_EDIT=<check>` on the line before, so a chosen row is edited where it stands ("Enter saves, Esc cancels")
  and `menu_value <check> <row> <value>` takes the result (menu block); a value `<check>` refuses warns under the
  menu and the row stays open. Switches stay on/off rows. After the action row the title is the install's own again
  (`banner "$_TOP > Install"`), so the screens after it read `Firefly III > Install > Start fresh`, never
  `Install > Install` (Install in `setup-immich.sh`, `setup-firefly3.sh` and `setup-gitlab.sh`; a Settings value such as Firefly's Statements folder is edited the same way and applies at
  once, with no Save row). Older menus of settings (GitLab's Domain addresses, the sandbox settings of
  `hermes-sandbox.sh`) ask for the value on its own line; a setting's own screen replaces the screen before it
  (`menu_back` first when that one printed the same values). Do recommended steps without asking.
  What to back up or share (the user's own data) is never preselected: show the checklist empty and let them choose.
- No setting whose only effect is to break another feature: fix the safe behaviour and move old installs to it on the next Install.
- Installers whose result the user works with offer `Guide`: key addresses, how to log in, how to test it, how to undo.
- Webmin buttons (Tools > Custom Commands) are `/etc/webmin/custom/<id>.cmd` files with fixed IDs, so re-runs update
  them. Only `setup-webmin.sh` adds buttons, never another script: 17902000xx, plus the IDs older scripts gave
  (1790300001 Update Portainer, 17901000xx llama.cpp), so those buttons stay the same ones. Its menu option and
  screen are `Custom Commands`, as Webmin calls them. An app's buttons are listed only where that app is installed
  (or the button is already on, so it can be turned off). Titles are `<What> <Action>`
  in Title Case, with no colon or remark (`llama.cpp Pause`), except a button that updates an app, which is `Update <App>` (`Update Portainer`,
  `Update Hermes`, `Update ClaudeUbuntu`; `Update Commands` runs `setup-webmin.sh update`, which rewrites the buttons that are on
  and leaves the rest off), and one that reports, which is `Report <What>` (`Report System`, named for what it covers, the machine it runs on and on the host its guests, not for
  `report-pve.sh`, whose file name stays; `Report GPU`, `Report Network`, `Report Storage`). Each command is one `sh` line;
  a button that needs a choice gets Webmin dropdowns (type 9, options from a shell command that holds no `:`), never a
  prompt (USB Attach: drive and VM, `webmin-usb.sh`); a button that cannot work on that machine says why when clicked instead of being hidden. A button that checks
  something runs a script fetched on each click (`report-pve.sh`, or a supporting `webmin-<what>.sh` such as
  `webmin-gpu.sh`) whose output is a Status screen: `ok`/`warn`/fail lines, the count, then `To fix:`.
  A button's page cannot redraw a line, so `write_button` pipes the command through `live.pl` (`live_filter`, written beside
  the `.cmd` files; the button's output is HTML, `raw 1`): it escapes the text, colours the tags and shows only the
  last redraw of a line. `LIVE_PIPE` names that pipe, so `live_on` draws there and never into captured or saved output.
- Under `set -euo pipefail`, `v=$(cmd | grep ...)` with no match exits silently: add `|| true` inside `$( )` and check `v`.
  Run fetched scripts as `src=$(wget ...) || fail ...; bash <(printf '%s' "$src") <args>`: `bash <(wget ...)` succeeds on a
  failed download, and `bash -c "$src"` passes the script as one argument, which Linux caps at 131072 bytes (lint
  rejects `bash -c "$(wget`); systemd units that fetch a script run it the same way. In a Webmin `sh` line, wrap it: `bash -c 'if src=$(wget -qLO- "$0?..."); then bash <(printf %s "$src") <args>; else echo ...; fi' <url>`.
  `sudo bash <(...)` cannot work (sudo closes the pipe before bash reads it), so users never type sudo: a main
  script that is not root runs its latest copy again through `sudo` with the same arguments (`root` block, lint
  checks), and docs and messages never ask for `sudo` or `sudo -i`.
- Main scripts run again later (like `setup-pve.sh`) offer Settings > Shortcut via the `shortcut` block (on the main menu, as
  `"Shortcut|[$(shortcut_state)]  $(shortcut_name)"`, when Settings would hold nothing else; lint checks): a `.bashrc`
  command named after the script that runs the latest version from GitHub (set `SCRIPT_URL` above the block).
  Never save a local copy of a script; remove an old one on the next run. Next-step hints name the menu option
  ("run this again and choose Bind"), not a command that may not exist.
- A screen never repeats a slow read. Slow is anything that leaves the machine or starts another one's shell: an API
  on the internet, `pct exec`, `qm guest exec`, `docker exec`, `qm list`/`qm config`/`pct list`/`pveversion`, a
  download. A menu's status is read once per visit (a `fresh` flag set before the loop) and again only after a choice
  that can change it (Connect, Remove, Install, Update), never after one that only shows something (Status, Guide,
  Back from a submenu). A supporting script is downloaded once per run and kept in a variable (`run_llm`,
  `run_accounts`, `run_part`, `run_remote`). A guest's settings come from `/etc/pve/lxc/<id>.conf` and
  `/etc/pve/qemu-server/<id>.conf` (the lines above the first `[`), not from `pct`/`qm`, which take about a second a
  call (`find_ctid`, `find_vmid`). A credential that passed its check is not checked again in the run
  (`need_pat`, `need_token` in `setup-portainer.sh`). The same holds inside one run of a helper or report: one
  token refresh and one label list per run of `hermes-google`, and one read of the contacts for a whole batch
  preview (`_READS`; an apply reads live); in `llama-remote.py` one download of `setup-llama.sh` a minute, the model
  list kept 30 seconds (dropped when a switch starts, never kept during one) and a repo's `fits` 10 minutes
  (`_kept`), so `hermes-models` asks `/switch` straight away and takes its 409 as busy; in `report-pve.sh` `_memo
  <command>` keeps the first answer for the run (`qm`/`pct` `list` and `config`, `pvesm status`, `docker info`,
  the container list, upgradable packages). `scripts/lint.sh` checks every menu in one Python run. What may change outside the script and costs little (is the
  service running) stays live; a Status screen is always live. Any read that can take over a second shows
  `busy "Checking X..."` until `busy_done` (admonition block; `fail` ends it).
- Idempotent: detect existing state and skip; "nothing to do" exits 0. Restart a service only when its config changed.
- Prechecks: the wrong machine is refused with one `[FAIL]` line that says where to run it, never a `[WARN]` (which
  means take care) and never a paragraph: `need_host` (`Run this on the Proxmox host, not a VM or container.`) in a
  host-only script, `need_vm "Docker"` (`Run this on the Docker VM, not the Proxmox host.`; also `GPU`, `Ubuntu`) in a
  VM one, both in the `admonition` block with `is_pve_host`, the one host test (lint rejects a script's own). A check
  that stops the script is `fail`, not `warn` plus `exit`. Offer to install a missing prerequisite with its
  `setup-<subject>.sh` instead of only failing. Pass third-party installers their yes/force flag.
- Section dividers: `# --- Title ---` padded to 79 columns.
- Secrets go to files with mode 600 under `/root` or `/etc/<app>`; never echo them to logs.
- Containers are created with `--timezone host` so their clock (and cron) matches the PVE host.

Scripts run by `setup-vm.sh` (`vm-disk.sh`, `vm-share.sh`, `pve-gpu.sh`, docker, kasm, webmin) also:
- run unattended with `-y`/`--yes` or env vars;
- exit 0 on success, 10 when a reboot is needed (never reboot themselves), anything else on failure.

Scripts that act differently on host vs VM detect with
`is_pve_host` (admonition block) and expose a subcommand per side; they never ask the
user which side they are on.

A script that logs its run calls `log_to "$LOG_FILE"` (admonition block) right after its shared blocks, never its own `tee`
(lint checks): it keeps the colours and the live line on screen, in a Webmin button too, and leaves both out of the log.
Keep logs outside dirs cleaned at the end.

Backups go to the private repo `therepos/backups`, one folder per app, overwritten each run (git keeps history).
A restore confirms first, stops the app, restores, always starts it again, and says what is not restored (secrets).
App data (`/mnt/sec/apps`) belongs to `setup-recovery.sh` (restic, to a USB drive and/or OneDrive; too large for git):
`setup-recovery.sh restore <app>` exits 0 when restored, 3 when it has no backup for that app, anything else on failure
(including "backups unreachable", so callers never start an app empty by mistake); with `RESTORE_TO=<folder>` the
copy goes into that folder, for an app installed somewhere else than it was backed up from. On a terminal it first
shows `Restore <app>` with one row per destination (`USB  <newest copy>`, or `no copy`, `not plugged in`, `not
connected`), the newest copy named on the status line and picked by Enter; choosing one not connected connects it, and
Back exits 20 for the caller's `menu_sub`. The pick goes to `/var/lib/setup-recovery/restore-from`; `RESTORE_FROM=<d>`
skips the question, so `setup-portainer.sh` restores its stacks' data from where Portainer's came. Snapshots use the fixed host
`proxmox` so a rebuilt VM finds them; an empty folder is never backed up, so it can never become the latest copy.
Re-downloadable data (models, caches) is excluded via `EXCLUDES` and left in place by a restore.
`setup-recovery.sh` runs on the machine that holds the data (the PVE host, or a VM) with the same menu. On a host it
freezes containers inside guests through `qm guest exec`/`pct exec` (matched by the `/apps/<name>` tail of their bind
mounts), and copies host settings without keys into `/mnt/sec/apps/proxmox`. Containers of an app are paused for the
copy, or stopped when one runs a database image.
The main menu (title `Recovery`) is `Backup`, `Restore`, `History`, `Settings`, `Guide`, `Uninstall`, under one status
line per destination (`[ OK ] Last backup: USB drive 2026-12-09 05:44`; `never`, or `failed, last good <time>`).
Menu options and screen titles name a destination `USB` or `OneDrive` (`mlabel`); messages call the device `USB drive`.
Each destination is its own backup job, opened from Backup (`USB  <last backup>` and
`OneDrive  <last backup>` or `not set up`, always both, then `All` to back up to every destination) with Browse, Source,
Schedule, Retention, Backup (OneDrive also Reconnect) and Remove
destination, stored per destination as `SKIP_APPS_<d>`/`FOLDERS_<d>`, `SCHEDULE_<d>` and `RETAIN_<d>`. Not set up,
the main menu offers Backup, Restore and Guide; Restore there asks `Where are the backups?` (USB, OneDrive),
connects that one (its password; one without backups is refused, never created: `prepare_dest <d> restore`) with
nothing chosen or scheduled, and goes straight to the Restore list. Choosing a destination that is not set up connects it
(from Backup; password; a drive with backups asks for theirs) and opens its screen, whose first status line says what happened:
nothing is chosen (no recommended selection), backed up or scheduled until the user does it, a destination set up
before gets its own settings back, and a second destination copies the other one's Source and Retention (Schedule off).
Backup with nothing chosen points to Source; Browse with no copies says so.
Source is a folder browser: the top level lists the apps and media folders, each with how many of its items are on,
plus added folders as items of their own (Add a folder); a folder opens its items, a page at a time (`menu_per`), with More for the next
page, Back to the previous page or up, and All/None for that whole folder. New app folders are backed up, new media
folders are not until chosen; on OneDrive it warns when the choice is larger than the free space and never unticks
anything. Browse looks inside that destination's copies like a file manager (snapshot list read once per visit, engine
`copies` and `ls`): the apps and media folders, an item's newest copy with its folders and files (paged), Older
copies. Browse only looks (no single file or folder is taken out of a copy); a busy (locked) or
unreachable destination is one warning.
Schedule is Every day or Every week (Sunday) at a time, When plugged in (USB drive only) or Off; a daily or weekly one
is the timer `setup-recovery-<d>-schedule.timer` running `setup-recovery.sh run <d>`. The first schedule asks for the alert
email and warns when a VM of the host also runs scheduled backups. The USB drive is meant to stay unplugged: unless its
schedule is Off, a udev rule on its filesystem UUID starts `setup-recovery-usb.service` (`run usb`, `PLUGGED=1`) when it
is plugged in, which backs up when one is due (last good backup over 1 hour old for When plugged in, 20 hours for daily,
6.5 days for weekly, so it makes up for a timer run missed while unplugged), unmounts and emails "safe to unplug". A
timer run or Backup skips a missing drive without failing; scheduled runs remind by email after 30 days.
Retention is daily, weekly, monthly and yearly copies (`7 4 12 3` by default, one at least above 0). Fewer copies first
runs `restic forget --dry-run` with the current and the new numbers (engine `retention-preview`), says how many copies
the next backup deletes and how far back the oldest copy then goes, and asks `[y/N]`; when the destination is not
reachable it says so in general and asks the same. Remove destination says what is no longer backed up (for the last
one, that nothing is), asks first and keeps its settings (`SAVED_<d>=1`), so setting it up again brings them back;
with none left the main menu shows Not set up again. Uninstall is the full removal.
Every run, plug-in runs included, copies the host settings and updates the GitHub mirror first; scheduled runs do the
Sunday self-update and the weekly OK email at most once a week, and a destination is pruned when its last prune is over
6.5 days old. Every result of a run (scheduled, plug-in or from the menu) is appended to
`/var/lib/setup-recovery/history.jsonl` (last 200) with its items: `+` saved with its new MB, `-` empty and skipped,
`!` failed with the reason. History lists the last 20 results, newest last, as a menu (`<time>  Saved  <MB>
<destination>: N items`); choosing one shows that line and its items. Sizes in a column align right, so `MB` lines up; the
destination is padded and its count aligned right too (`USB drive:  32 items`, `GitHub:     14 repos`). Runs older than the file, and email problems,
come from `journalctl -u 'setup-recovery*'`; a journal line that names its items (`USB drive: +brave -foo`) shows as
`N items` and lists them without sizes. Settings holds Backup password, Alert email, GitHub repositories (on/off), GitHub token (while that is on) and Shortcut;
passing the USB drive to a VM is the host's Webmin buttons USB Attach and USB Detach (`webmin-usb.sh`). An install with the old single nightly timer moves on load:
every destination daily at its time (timer on), or the USB drive When plugged in and OneDrive Off (timer off).
Long lists (Restore's items and copies) go through `choose_long` (status line `32 items on the USB drive. Page 1 of
2`). Restore first asks which connected destination to restore
from (`USB  <last backup>`, `OneDrive  <last backup>`; an unplugged USB drive is left out, and with one connected it
is not asked), then reads only that destination's snapshot list, once (engine `backed-up <dest>`): looking in every
destination, or running restic once per item, is too slow on OneDrive. Its list is a paged checklist
(`All`, `None`, `Done`, then `name  [off]  <latest copy>` as letters, `More`, `Back`; status `A key opens an item. Space marks several`,
then `2 marked: a, b`): a key opens that one item at once (the common case, `_MENU_VIA`), Space or a Shift range marks
items, and Enter or `Done` goes on with the marked ones (title `> N items`); after `All`/`None` Enter is Done again.
Back from the next screens returns to the list with the marks kept. One item shows `Latest copy of <item>: <time>`,
several `N items: a, b`; both offer `Restore latest`, `Restore historical` and `Test this backup` (reads each copy back
in full, `restic dump` to nowhere). Historical lists one item's copies by time, or for several items the days with
copies (`2026-12-01  1 of 2 items`, engine `versions <dest> <path>...`, one read): each item restores its newest copy
of that day and one without a copy is left out and named. The restore then shows `Restore <item> <time>` (`Restore 2
items, latest`, `Restore paperless 2026-12-01, photoprism has none`) and asks where: `Where it runs now  <path>`
(`Where they run now`), first and picked by Enter, only when this machine's running containers use the app from another
folder than it was backed up from (engine `live-dir`: the bind source up to `/<name>`; guests' paths are left out),
puts the copy there; `Original folder  <path>`
(`Original folders` for several) overwrites the live folder (asks `[y/N]`, stops and starts its apps); `Another folder`
asks for a folder (default `/mnt/sec/restored`), refuses one inside an original folder, and saves each whole item there
as `<name>-<copy time yyyymmdd-HHMM>` (asks before replacing that folder). Restores show one live percentage line
(engine `unpack`, `restic restore --json`).
Every 30 days a successful backup is followed by `restic check` on a 2% sample; a `flock` keeps runs from overlapping.
Settings > GitHub repositories (`setup-recovery.sh`) keeps a mirror clone of every repository the owner's read-only token
lists in `/mnt/sec/apps/github/<owner>/<name>.git`, updated at the start of each run, so it is backed up and restored
like an app. A repository missing from a complete list moves to `deleted/` (and back when it returns); a failed list
or fetch changes nothing, is reported like a failed destination, and the backup still runs.
Google Drive is not offered: rclone's shared Google client is being retired and own client IDs are too technical.

`setup-hermes.sh` > Settings holds the on/off switch Shared folder, read live. A new switch goes there, not in its
feature's menu. The exception is a switch that holds for the local models only (Load on demand, Thinking mode): it sits in
Models > Local and Models > Main > Local, since under Settings it read as a setting for every model. Webapp login changes the login; the Webapp itself
has no switch. Older installs also get Move to host and Delete old there (`hermes-data.sh`), each only while there is
something to move or delete (`data_left`).
Status of `setup-hermes.sh` runs in this order: container and Hermes, then what it is connected to (Webapp, Hermes app,
Telegram, Browser, Google, Outlook, GitHub), the models, and last the jobs, Hermes' files and its folders. With no way to
chat at all (an older install without the Webapp) it says so. The accounts come from `hermes-accounts.sh state` and the
local model from `hermes-llm.sh state`, both read while `hermes doctor` runs, so they add hardly any wait. An account that
fails is named unless it is the only one or all of them fail. The local model has one line, in the role it has (main, fallback, else
`Local model`), and is asked only through `/health`, which leaves a sleeping model asleep; stopped with `/local off` it is
an `[INFO]` line, as that is a choice. `/local` and the uncensored rules show only when something is wrong with them; the rules
are also checked with a Venice key, whose models they limit too.

`setup-hermes.sh` sets two chat defaults at Install, and once at Update for older installs (marker
`/opt/hermes/.chat-defaults-1`, so later changes by the owner stay): `display.tool_progress off` (Telegram shows replies,
not tool steps) and `tools.tool_search.enabled false` (local models write the deferred-tool call as text instead of
making it, so every tool is offered directly). `platforms.telegram.extra.disable_link_previews true` (links stay clickable,
without a preview card) has its own marker `/opt/hermes/.chat-defaults-2`, set at Install, Update or opening Google.
Marker `/opt/hermes/.chat-defaults-3` holds the quick replies: `streaming.enabled true` (Telegram shows a reply while it is
written) and `auxiliary.compression.reasoning_effort none` (old chat is summarised without thinking; the local server
answers one request at a time, so a long summary holds up the next reply). A cloud model that cannot turn thinking off
ignores the second.

`setup-hermes.sh` > Connector > Telegram > Disconnect is for an owner who moved to the Hermes phone app (plugin
`hermes-mobile-app-connector`, platform `push`). Order matters, so no alert is ever lost: a test alert with `hermes send
--to push`, the owner's yes that it arrived (Hermes also reports success when the phone muted it), every scheduled job
that reports to Telegram moved with `hermes cron edit --deliver push` (never by editing `jobs.json`; a job with `origin`
made in Telegram would fail without the bot), a second read that none is left, and only then the `TELEGRAM_` lines out of
`.env`, `platforms.telegram.enabled false` and a restart. Anything that fails before that leaves Telegram connected.
The script never deletes the bot, only says how. Whether a phone is paired is read from `gateway_state.json`
(`app_state`, for Status), never from the pairing file, which holds keys.

The Webapp of `setup-hermes.sh` is the gateway's Hermes Webapp (always called Webapp, never Dashboard, in what the owner
reads; the file and variable names stay, as Hermes reads them). Install always turns it on and asks only for its login;
an older install that has it off keeps it off, also on Update, until Settings > Webapp login sets one.
Its port stays fixed (the owner agreed), so there is no setting for it. Status and the end of Install show the address,
with no line on tunnels or https (the owner knows). Hermes' phone and desktop apps cannot pass Cloudflare Access; that is in the guide
(Parts > Webapp), not in Status.
It is `webapp.enabled/host/port` in `config.yaml`, set through
`hermes config set` as Hermes' user: `0.0.0.0` and `DASH_PORT` 9119, not the retired `hermes dashboard` s6 service.
`dashboard.env` (the compose `env_file`) holds only the `HERMES_DASHBOARD_BASIC_AUTH_*` login, which the Webapp's
sign-in reads too; it never sets `HERMES_DASHBOARD=1`, which would start the old service on the same port. Update moves
older installs once (`dash_migrate`: Webapp settings, then the `HERMES_DASHBOARD=` line removed); Status reads the
login line.

`setup-hermes.sh` keeps Hermes data in the host folder `/mnt/sec/apps/hermes` (`HERMES_HOST_DATA`, or `APPS_DIR`/hermes),
so `setup-recovery.sh` backs it up like any app: an `mpN` mount at the same path in the LXC (setup-recovery links a container
to an app by the `/apps/<name>/` part of its bind source), the compose volume `- /mnt/sec/apps/hermes:/opt/data`, and
`/opt/hermes/data` a link to it, so every `${DATA_DIR}/data` caller (and `hermes-llm.sh`, `hermes-sandbox.sh`,
`report-pve.sh`) works unchanged; read its owner with `stat -L`. The folder belongs to host uid
100000 + Hermes' uid (the default unprivileged map), mode 700; cache folders (`cache .cache home/.cache .npm home/.npm
lsp logs`) get a `CACHEDIR.TAG`, so restic skips them. setup-recovery is Hermes' only backup; Update removes the nightly
GitHub job of older installs (`ghb_remove`). The data folder lives in the supporting
script `hermes-data.sh` (Settings: Move to host while the data is still on the LXC's disk, Delete old (with its size) while
a `data.pre-host-*` copy exists).
Move to host checks first (default idmap, empty target, free space), copies inside the LXC (owners map by
themselves), compares item count and bytes, keeps the old folder as `/opt/hermes/data.pre-host-<time>`, switches the
compose volume, checks Hermes runs and can write, and on any failure puts everything back. Install with data in the folder
(`config.yaml`) asks Keep data (its size and last change beside it) (settings, model and sign-ins kept; only the
Webapp login is asked) or Start fresh (the folder moves to `/mnt/sec/apps/.hermes-old-<time>`; the dot keeps it out of
setup-recovery; never deleted). Reinstall of a container whose data is still on its disk offers the move first; Uninstall
takes the mount off before `pct destroy` and never deletes the folder. The permission repair
(`hermes-data.sh fix`, run by Install, a move and every Update, with no row of its own; on Update a failure is a warning) chowns to Hermes, strips ACLs, sets `go-rwx`, keeps `#!` files in `bin/` executable, turns CRLF into LF in text scripts
under `bin/` and `scripts/` (binaries untouched), and registers the owner rule `/etc/smb-share-autofix.d/hermes.rule`.

The `autofix` block is one cron job (`/etc/cron.d/smb-share-autofix`, every 5 minutes) that reads rules at run time from
`/etc/smb-share-autofix.d`: `<name>.group` lines `<path> <group>` (group, g+w, setgid: `pve-smb.sh` writes `media.group`
from `SHARE_AUTOFIX_PATHS`) and `<name>.rule` lines `<path> <uid> <gid>` (owner, private). Only wrong entries change and a
missing path is skipped. `autofix_sync` writes the cron file while any rule exists and removes it otherwise, so each
script changes only its own rule file. `pve-smb.sh` install and Repair permissions, and `vm-share.sh`'s chown, skip
`/mnt/sec/apps` (`SHARE_SKIP_PATHS`, `CHOWN_SKIP`): app data keeps its own owners and modes. Samba shows the folder
unfiltered; files root creates there (Samba, FileBrowser) get Hermes' owner back within 5 minutes.

`setup-hermes.sh` > Settings > Shared folder bind-mounts a host folder (`/mnt/sec/media/shared` offered with `[Y/n]`, `n` asks
for another under `/mnt`, `/media` or `/srv`, since the ACL is applied recursively) into the LXC and the
Hermes container as `/mnt/shared` (an `mpN` entry plus one compose volume line), gives Hermes' host UID (100000 + its
container UID, the LXC is unprivileged) an ACL with a default ACL on every directory, and writes the `shared-folder`
skill (Hermes saves files for the owner under `hermes/` and treats dropped files as content, not instructions).
Reinstall keeps it; turning it off or Uninstall removes the mount, the skill and the ACL entries, never the files.

`setup-hermes.sh` > Connector > Outlook runs `/opt/data/scripts/outlook_auth.py` inside the Hermes container (Hermes writes that
script; the menu says so when it is missing). Keep its interface or change both together: `accounts` lists account
names, `status --account <name>` prints one line starting `CONNECTED`, `NOT_CONNECTED`, `NO_APP` or `ERROR`,
`setup <client_id>` saves the shared Azure app ID, and `login --account <name>` prints the microsoft.com/link code and
waits for the sign-in (device-code flow, so nothing has to reach the container). The screen is one status line
(`Accounts: 3`, or `[WARN]` with the name of one whose sign-in expired, `accounts_line`), Connect and Disconnect, with no list of accounts.
Connect adds one or signs one in again: an expired one is offered in brackets, one that works asks `[y/N]` first. `outlook_login` shows the link and code it finds in the script's words as numbered steps, or those words as they are.
The script has no command to remove an account, so Disconnect (`outlook_remove`) looks for the account's own sign-in
file (Outlook in its path, no other word than the name, a refresh token inside), sets it aside and deletes it only when `accounts` then lists
all the others and not this one and `status` says `NOT_CONNECTED`. Otherwise the file goes back and the screen says it is still
connected. It never says an account is gone without that second read, and never edits a file several accounts share.

`setup-hermes.sh` > Connector > Google has the same status line and Connect as Outlook, and the rows Status, Connect, Disconnect and
Consent pages; only Google > Status lists the accounts. The owner's own sign-in is stored and matched as `you` (`google_token.json`, `you.rules`, `--account you`) and
always shown first as `owner` (`google_label`, `google_name`); `owner` at Connect, offered until it is signed in, signs in the owner through Hermes' google-workspace skill
(one account, Gmail and Calendar); any other name (`personal`) signs that account in through `apps/hermes-google.py`,
installed as `/opt/data/bin/hermes-google` with the `gmail-accounts` skill it writes. It reuses the skill's Google app
(`google_client_secret.json`), keeps one Gmail sign-in per name in `/opt/data/google_accounts/<name>.json` (600, refresh
token and email only) and uses the same paste-the-localhost-address step, as Google allows no device-code sign-in for
Gmail. The states come from one `app-check` per visit (`google_read`). Connect runs
`google_prepare` first: the latest tools once per run, and a new app file when the Google app is gone.
Google > Disconnect lists the accounts with a sign-in: disconnecting `owner` warns what stops
(Gmail sorting, Calendar, Tasks, Drive), needs a typed `yes`, revokes it through the skill's `setup.py --revoke` when
that works and deletes `google_token.json`; the Google app and `you.rules` stay. Keep its interface or change both together: `accounts` (first word of each line = the name, then the address
and "same mailbox as you" when it is), `status --account <n>` (`CONNECTED <email>` and exit 0; `NOT_CONNECTED`,
`EXPIRED`, `NO_CLIENT`, `ERROR ...` and exit 2; judge it by the exit code), `auth-url` (`--contacts` when the menu's contacts question gets
y: adds Contacts read/write, Gmail then optional), `exchange` (address on stdin), `remove --yes` (keeps a backup of the rules), `contacts`, `contacts-sync`, `contacts-sync-all`, `contacts-load`, `contacts-delete`, `contacts-find`, `contacts-show` (full unmasked details, read only; `--notes` adds the notes), `contacts-note` (one line under a heading of someone's notes), `contacts-reply` (previews end with a question;
`contacts-reply --text` maps the owner's answer to the saved next step),
`install-skill`, `rules` (numbered; `--json` raw), `rules-find`, `rules-add`, `rules-remove`, `rules-set` (JSON on
stdin; backs up, refuses to drop more than 3 rules without `--replace-all`), `organize` (`--explain` lists each
decision). Exit codes: 0 ok, 1 failed, 2 not connected/expired, 3 Google unreachable, 4 refused (nothing changed). Account `you` is
the owner's Gmail through the skill's own sign-in (`google_token.json`, read only; needs its Gmail-modify scope), so
the owner's sorting runs on the same engine as everyone else's (rules in `google_accounts/you.rules`). The owner's
Outlook sorter (`outlook_auto_organize.py`, written by Hermes) loads this engine and `you.rules` too, so the skill
tells Hermes one rule change affects both; keep `decide` and `_validate` importable. Its Gmail commands (and rules-add/remove) change
something only with `--yes CODE` from their preview, and only while the preview still holds; never delete permanently
(Trash). `organize` sorts inbox
mail by the person's saved rules (`<name>.rules`; first match wins, or `"match": "all"` to add up labels with
`stop`; `keep`, `fallback`, an explicit `any` catch-all and `sweep` cover the owner's style; without them unmatched
mail stays in the inbox);
approved rules are the one standing yes: `organize --yes` without a code, for the scheduled job. The Google menu installs the helper and
skills when it opens only if a part is missing; the first sign-in of a run and the main Update refresh them (`google_update_tools`)
and restart Hermes when a command or skill changed, so existing installs get new commands. It also installs `apps/hermes-time.py` as `/opt/data/bin/hermes-time`
(the owner's words to exact times in Hermes' `timezone` setting, else the system zone; refuses numeric dates like 18/12 and
times a clock change skips), which hermes-google loads for `calendar list|add|move|delete` (account `you` only; changes take
`--yes CODE` like Gmail; the `gcal` plugin's `/gcal` sends its words to `calendar-chat`, which splits title and time,
numbers listed events and keeps the last preview's code in `google_accounts/calendar.pending` for `/gcal ok`) and for the local dates of `search` and `mail read`; its `google-calendar` skill takes every calendar request.
It also installs `apps/hermes-tasks.py` as `/opt/data/bin/hermes-tasks` (the owner's default Google Tasks list through the same
sign-in) and runs `hermes-tasks install`, which writes the `gt` plugin (`/gt add|list|done`, private chats only, no model)
and the `google-tasks-add` skill, and enables the plugin. Both installs turn off and delete the plugin of the old command
names (`contacts`, `gcontacts`, `task`, `gtasks`) when its `plugin.yaml` is ours, so it leaves Telegram's command menu.

Hermes chat commands (`/gt`, `/gcal`, `/gc`, `/local`) answer the bare command with one help layout: a header
`📖 **Command /<cmd>**` (the emoji of Hermes' own /help), `**Usage**:` and one `/<cmd> <action> <item>` line,
`**List**:` with one `/<cmd> <action>` per line, the action word alone (`/gc dob`, never `/gc dob week|month`) or a
value that stands alone (`/local <number>`); lint checks. The values it takes go in the readme's Commands tree, which
the link opens. Then `**Reference**:` with
`Refer to [GitHub readme](<docs/setup-hermes.md#commands URL>) for details.`, blank lines between the four. Every
command builds it with `usage(<cmd>, <args>, <actions>)` from `apps/hermes-help.py` (`/opt/data/bin/hermes-help`,
installed first in `GO_TOOLS`), never by hand: its installer bakes the text into the plugin at the `__USAGE__` mark.
`/menu` (`hermes-help install`, run with the Google tools; `GO_CMDS` lists it) uses the same header and
`**Reference**:` lines through `page()`, with `**Commands**:`, `**Skills**:` and `**Made by Hermes**:` built at run
time: our plugins (`therepos/proxmox` in `plugin.yaml`) with the description before its `:`, our skills (`author:`
holding `therepos/proxmox` in the front matter), and skills neither bundled with Hermes (`skills/.bundled_manifest`)
nor from its hub (`skills/.hub/lock.json`). Every plugin or skill the repo writes carries that mark. It never takes
over Hermes' `/help`.

`setup-hermes.sh` > Connector > GitHub makes Hermes work on GitHub as its own GitHub App (`<name>[bot]`), so its
commits and pull requests show as Hermes, not the owner. The container helper `/opt/data/bin/hermes-github` is
`apps/hermes-github.py`, downloaded and rewritten on each GitHub action; it mints installation tokens for the `gh`
wrapper and git, and never prints secrets. Connect links to `github-app.html` on the script page (written by
`scripts/docgen-pages.py`), which posts the app manifest (GitHub only takes it from a form) and shows the returned
code; the helper exchanges it inside the container, so the private key never touches the host. Each account is an app
of its own and one is on: `gh` and git use its token and its name on commits. They sit in `/opt/data/secrets`: the
first as `github_app.json`, `.pem` and `_token.json` (the names from when there was one; never moved, so an old
install needs no step), the others as `github_app-<app>.*`, each with its own saved token, and `github_app_on` names
the one that is on (without it, the first). The screen is Connect, Disconnect and Repair, then the accounts as
letters; a letter switches (`use`, which first asks GitHub, so a switch that fails changes nothing). Connect always
adds one, with a free name from `new-name`, and leaves it off unless no other works; an app created but on no repo yet
shows `no repos yet`, and Connect offers to finish it. Disconnect asks which one when there are several, and removing
the one that is on turns on the oldest other that has repos. Repair downloads the helper and `gh` again and redoes the
git setup. Keep the helper's interface or change both together: `accounts` (`<app> on|off ready|empty <owner>` a line;
an older helper fails on it and is replaced), `status [app]`, `use <app>`, `disconnect [app]` (ends with `NOW <app>`
when another took over). `report-pve.sh` reads `accounts` and `status`. The app has no Administration permission and
the menu sets no branch rules; `protect main` rulesets added by older versions stay on their repos (`hermes-github
repos` still shows them).

`setup-hermes.sh` > Models > Local runs `hermes-llm.sh` (with `HERMES_CTID`; exit 20 means Back, so setup-hermes
shows Models again), which holds all local-model code and repeats the few Hermes helpers it needs. It runs the latest
`setup-llama.sh` inside the GPU VM through the QEMU guest agent
(systemd unit `hermes-llama`), so `setup-llama.sh` updates on its own. Keep its interface or change both together:
`install -y` runs unattended and exits 10 when the VM needs a reboot (setup-hermes restarts it and runs again),
settings stay in `/etc/llama/env` (`LLAMA_API_KEY`, `LAN_IP`, `PORT`, `MODEL_ALIAS`, `MODEL_LABEL`, `CTX`, `VISION`), and with
`LLM_CALLER=hermes` it prints no API key.
Before a fresh install, setup-hermes asks which model to deploy: the first line of `setup-llama.sh presets` (run on the
host) is offered with one `[Y/n]`, `n` opens the list, and the pick reaches `install -y` as `LLM_PRESET=<name>`. Any other
GGUF is chosen later, once the GPU driver can check what fits.
Once installed, Models > Local shows Download a model, Remove a model, Load on demand, Thinking mode and Configure
llama.cpp, then under `Models` every downloaded model as a letter (`setup-llama.sh downloaded`: `Name|label|state|GB`, shown
`[on]` for the running one and `[off]` for the rest; a key switches to it; `More` and `Models, page 1 of 2` when the
window is too low for all). The last fixed option, Configure llama.cpp, opens the server (build, port and speed; `Server|[on]`, with no remark beside it, stops or starts the
`llama` service, `[y/N]` before stopping; Repair re-runs `install -y` in the
VM, then updates Hermes, and shows only what changed, the test results and problems (`QUIET` in `setup-llama.sh` when
setup-hermes runs it on an install, `LLM_QUIET=1` in `hermes-llm.sh`; a waiting line covers the silent parts); Update runs `setup-llama.sh update`). The Models screen shows Main as `Local` while the local model is main, and Local as `<running model>  ·  N
downloaded` (`hermes-llm.sh summary`). Remove a model lists every downloaded model (no `[on]`/`[off]`; the running one marked `running`, which cannot be
removed: switch first): a key removes that one and `Remove all` every one not running, each after a `[y/N]`; `setup-llama.sh remove
<name>` deletes the parts, the folder's vision file once no other model is left in it, and its `models`, `tuning` and
`extra` lines, and refuses the running model. Download a model lists `setup-llama.sh presets`
(`Name|label|running|downloaded`) not yet downloaded, plus Other model, where `setup-llama.sh fits <repo>` (exit 2 no GGUF, 3 nothing fits)
lists the files that fit; both run in the VM through the guest agent (`wget` of the latest script). The switch itself is
`setup-llama.sh switch <preset>` or `switch <repo> <file>` (no questions; exit 1 when it rolled back), run in the
background like install (`LLM_ARGS`), after which setup-hermes points Hermes at the new model.
Load on demand (`setup-llama.sh on-demand on|off`, `ON_DEMAND` in the env, off unless chosen) gives the service
`--sleep-idle-seconds 900`: llama-server drops the model, its context and the vision file after that long without a
request, keeps listening, and loads them again for the next one. It is one choice for every model: `write_service` reads it, so a
switch (menu, `/local`), Repair, Tune and a rebuilt VM keep it. A build without the flag is updated first, and a change
that fails is undone (`try_change`). A VM start, and every restart of the service, loads the model once. `/health`,
`/props` (`is_sleeping`) and `/v1/models` neither load it nor count as use; any other call does, so a screen asks only those. While
it loads, `/props` and `/v1/models` wait. Whatever sends a real request allows for the load (400 s here, four tries in
the mail job; Hermes itself waits 15 minutes for the first word of a local model).
The server name (`MODEL_ALIAS`) comes from the loaded file without its quantisation (`model_slug`), so Hermes can tell
the model what it is. A run by hand keeps a saved name so Hermes keeps working; a run from setup-hermes sets the new one,
and setup-hermes then updates Hermes and drops provider and alias entries of an older id for the same server.
The VM's `/etc/llama/env` is the source of truth: Local model reads it from the VM and uses the host copy
(`/mnt/sec/apps/llama/env`) only when the VM's guest agent does not answer.
`setup-llama.sh` installs the model's vision file (mmproj) too. Step 5 tunes the split with it on the CPU, then loads
it on the GPU and sends a worst-case image (`--image-max-tokens` cap): it stays on the GPU only if the server survives
with spare memory, else `--no-mmproj-offload`. It saves `VISION=gpu|cpu|off`; setup-hermes sets
`agent.image_input_mode` to `native` for gpu/cpu (Hermes cannot detect vision on a custom endpoint) and back to `auto`
when another provider becomes the main model.
Models > Main (`hermes-llm.sh main`) and Models > Fallback (`hermes-llm.sh fallback`) list their providers as
`<Label>|[on]  key ends 1a2b` (`[on]` = in use, `no key` without one; Main adds Local). Under Main there is no separate step to
make a model main: the one chosen under `Model` is, at once, and the status line `Main now: <model> (<provider>)` says which
it is (`[ OK ]` on the screen of the provider in use, `[INFO]` on the others, whose Model row names no model).
Local's `Model` lists the downloaded models (`LLM_MAIN=1`: the running one only becomes main, another is switched to
first). Choosing the model in use changes nothing. A provider opens `provider_screen`: status checks the key once per visit (`fb_list_models`), then
on Fallback the switch `Fallback|[on]` (off asks `[y/N]` and keeps the key; while on, a new Model applies at once; no separate Remove), `Model` (`pick_fallback_model`; for a Fallback that
is off the pick is kept for the run), `API key` (`key_enter`: `[y/N]` before replacing, saved once the provider accepts it or cannot be
reached, Hermes restarted when in use) and `Remove key` (only while neither role uses it). Never print a key, only its
last 4 characters. Main sets `model.provider` and `model.default` and drops `model.context_length`.
`cloud_aliases` lists the `/model` shortcuts, three for an Anthropic key, two for an OpenAI key and two for a Venice key
(a cheap model and an uncensored one); `cloud_shortcuts` writes those that are missing or name another model, on Update,
a new main model, a new Venice key and every local model change. `fallback_models` puts the small daily model first for Main
and the stronger one first for Fallback. Hermes has no Venice of its own: `venice_provider` adds `providers.venice`.
Its model list keeps only private models that can use tools.
Mail goes to Anthropic or the local model, never to another company. The Gmail action items job is the owner's, written
by Hermes and not in the repo; on Update `hermes-models mail-job` replaces only the parts that choose and ask the model,
and leaves a script it does not recognize alone.
The GPU VM is checked once per run, as setup-hermes starts, and never by a screen: `llm_prefetch` runs
`hermes-llm.sh summary` in the background (a screen opened before it ends waits with `Checking the GPU VM...`)
into `HERMES_LLM_CACHE` (a temp file, removed on exit): VM, running model, its two switches, server state and `downloaded` list, plus Configure llama.cpp's line and Download's `presets`
list, each read the first time its screen shows. Every later screen reads that file (setup-hermes directly, without
starting hermes-llm.sh). Only an action changes it, and only what it changed: a switch, Repair or Update reads the VM
again as its last step (`llm_refresh`), Remove takes the model off the kept list, Server, Load on demand and Thinking mode
set their one value. A screen never drops it; a first install or a VM that stopped answering does. Two checks are live: Status
(`state`) and the status line of Models > Local (`llm_gpu`, one read each time the screen shows, not for another page), as the model
leaves the GPU by itself: `GPU free: Local model loads at the next message`, `On the GPU: Local model on llama.cpp in VM <id>`,
or `Not answering yet` when the server cannot be asked, never a guess. The line names no model; the list below marks it `[on]`. Switch, Repair and Download keep a cloud main model: `llm_point_hermes`
sets `model:` only with `LLM_MAIN=1`, when the local model is already main or nothing is, or after a `[Y/n]` on a first install.
Models > Local registers the server as the named provider `local` under `providers:`, with a `/model local`
alias pointing at the current server name, and removes `model.base_url`,
which would override it; Status and `report-pve.sh` read the base URL from `providers.<id>` when `model:` has none.
The provider's display name is `Local` (`/model` shows `Local (n)`, n the models its server lists), set on every run and by `hermes-llm.sh tools`.
With no fallback set, it offers one with a single `[Y/n]`: Claude Sonnet when an Anthropic key is saved, else the cloud
model that was main before, else another saved key. A provider's Model list is read live from its API with the
key (the recommended ones first), paged, so no model ID is typed.
Every provider choice at Install sets a model, so Hermes works without `hermes setup model`: OpenAI uses the built-in
`openai-api` provider with its balanced model, and its key is checked like Anthropic's.
`hermes-llm.sh tools` (run by Install, Update, Telegram > Connect and Models > Local; no switch in Settings) installs three plugins
through `hermes-models install`. `uncensored-guard` always: while a model named as uncensored answers (`UNCENSORED` in
`hermes-models.py`, the same words as `UNCENSORED_RE` in `setup-llama.sh`, which keeps them in the server name), it blocks
every tool but `web_search`, `web_extract`, `vision_analyze` (web images and pictures sent in chat, from Hermes' image
cache or the gateway's `cache/documents/native-inputs` copy) and, in `/mnt/shared/@apphub/hermes`, file reads and writes
(`write_file`, and `patch` without a patch body, which could move or delete files or name others); never tie
it to Telegram or `/local`. It writes its checksum to `/opt/data/state/uncensored_guard` once Hermes has loaded it, and
`hermes-models guard` (on, waiting, off) compares that for Status. `daily-chat` only with Telegram: the first message after
4:00 starts a fresh chat through the gateway's own `/new` handler (`_handle_reset_command`), since Hermes no longer acts on
`session_reset`; any error leaves the old chat going, with a warning in the log. `local` with Telegram, and kept up to date once it is there
(`local_wanted`), since the Hermes app runs it too: `/local` loads another
local model (`/local <list|number|on|off|status|add <repo>|fix>`). The guard and `local` replaced the old `llm` plugin, which install removes, as it does the `load` plugin of the old `/load llm`. Hermes cannot
reach the host, so `setup-llama.sh remote on` runs `apps/llama-remote.py` in the VM (`/opt/llama/llama-remote.py`,
service `llama-remote`, root, port `PORT`+1, the same `LLAMA_API_KEY` as a Bearer token). Keep its interface or change
both together: `GET /models` (`setup-llama.sh presets` as `{name,label,state}`), `GET /status` (busy, step, progress,
rc, last, server, and `model_alias`/`model_label`/`ctx`/`thinking`/`vision`/`n_cpu_moe`/`tokens_per_sec` from the env, plus
`on_demand`, `asleep` (the server says the model is off the GPU), `pinned` from `/etc/llama/tuning` and `layers`, the model's `block_count` read from its GGUF header), `POST /switch {"model": name}`
(202 started, 200 already running, 409 busy, 404 unknown; only names `presets` lists), `GET /fits?repo=` (`setup-llama.sh fits`
as `{gpu,ram,files:[{file,gb,rec}]}`) and `POST /switch {"repo","file"}` (only a file `fits` lists; `switch <repo> <file>`). `GET /status` also gives `state`:
`on`, `loading`, `off` (stopped on purpose) or `failed` (stops while loading, as when another app holds the GPU).
`POST /server {"on": bool, "now": bool}` is `/local on|off`: it starts or stops the `llama` service, the switch `Server` in
Configure llama.cpp and Pause in setup-llama.sh use, and nothing else keeps the choice, so all read the same and a VM restart
turns it on. Off while a reply runs (`/slots`, never asked of a sleeping model, as that loads it) answers 409 `answering`
(`sure` false when the server does not say), and the chat asks first; `now` skips that. 404 is a VM service from before it: the
chat says to run Update. Off stays off for a chat message, as nothing listens (Hermes uses its fallback after three tries);
`/local <number>` turns it on. The service starts a switch exactly
like `hermes-llm.sh` (unit `hermes-llama`, its runner and log), so a menu switch and a chat switch never overlap.
`apps/hermes-models.py` (`/opt/data/bin/hermes-models`) answers `/local` and finds the service from `providers.local.base_url`
(port + 1); after a switch a detached `watch` points Hermes at the new model as `llm_point_hermes` does (provider name,
model, context, image mode only while `local` is the main provider, and the reasoning effort the model takes, as
`llm_effort`) through `hermes config set` with no restart (the gateway reads config.yaml each turn), then messages the
chat with `hermes send` (a chat in the Hermes app or on its web page cannot be messaged, so there it goes to `push`); that message and `/local status` end with one line on the split, speed, context, thinking, reasoning effort and
images (`_detail`). `hermes-models install` also writes the `local-model` skill, so Hermes answers local-model questions
from `hermes-models status` instead of its own GPU-less container. `setup-llama.sh` remembers every non-preset model it switched to in `/etc/llama/models`
(`model_slug|repo|file|label`), so `presets` lists it and `switch <slug>` takes it; a model folder it does not know
(copied in by hand) is listed too, as repo `local/<folder>`, for which nothing is looked up or downloaded. It saves each model's split, speed and
image setting in `/etc/llama/tuning` (`file:ctx|n_cpu_moe|tok/s|pinned|vision|vision_for`), reused on a switch back; a
pinned split (`split <n>`, Settings > GPU/RAM split, or `SPLIT_SEEDS`, Qwen4 at 11) is never retuned, only checked to fit.
The tuner judges each split on the middle of three readings; when nothing loads because llama.cpp does not know the
model type, it updates llama.cpp once and retries, then fails with that reason.
AI fix (no switch; `hermes-models install` deletes the old `/opt/data/state/llm_aifix` flag): after a failed `/local`
switch, when Hermes has a fallback model with an API key, the `watch` sends `GET /diag` (the switch's output and llama-server's tune log, the API key masked) to Hermes'
first fallback model with an API key, called straight over HTTP with no tools (Anthropic, OpenAI, OpenRouter, Google),
and asks for JSON (`cause`, `fix` flags|none, `flags`, `advice`); without one it tells the owner where to look
(setup-llama.sh > Status) and how to add one. Flags it suggests are checked against `EXTRA_FLAGS`
(the same list in `setup-llama.sh` and `hermes-models.py`; no spaces, quotes, `$`, `%`, `*` or `?`), saved in
`/opt/data/state/llm_fix.json` for 7 days, and tried only after the owner's Try it on `/local fix` (`POST /switch` with
`extra`, which the runner passes as `LLM_EXTRA`). setup-llama saves a model's flags in `/etc/llama/extra` only when it
then passes its test, and tunes it again with them; `$(server_args)` runs under `set -f`, as a tensor pattern may hold `[ ]`.

`setup-gitlab.sh` keeps its settings in the compose file it writes (`<data>/compose/docker-compose.yml`); every change
rewrites that file. The registry, SSH and the CI runner always use the VM's LAN address. Settings > Domain moves only
the web and Pages addresses to https names served by a Cloudflare Tunnel (plain http to ports 3028 and 8090). Pages runs
with `namespace_in_path`, so every site sits under one address and no wildcard DNS is needed.

`setup-firefly3.sh` installs the official Firefly III on the Docker VM from the stack in `therepos/firefly3-mod`
(`docker-compose.yml`, downloaded on Install and Update; its settings are the compose `.env` in `<data>/compose`). It is
named `firefly3`, as the upstream app, never plain `firefly`; the containers are `firefly3`, `firefly3-db`,
`firefly3-cron`, `firefly3-init`, `firefly3-token` and `firefly3-import-bankstatement`, so keep them in step with that
repo. An older Firefly III run as a Portainer stack may use the same names, project and data folder: a container is
this install's only when its compose file is `<data>/compose/docker-compose.yml` (`ours`), and a data folder or backup
with a database but none of this stack's secrets is never installed on (`not_foreign`). `setup-firefly.sh` is the stub
for the old name.

`setup-immich.sh` installs Immich on the Docker VM from the stack in `therepos/immich-mod` (`docker-compose.yml`,
downloaded on Install and Update); its settings are the compose `.env` in `<data>/compose`, which the menu rewrites.
Immich's own images are unchanged. Their machine-learning address (`IMMICH_CONFIG_MACHINE_LEARNING_URLS`) points at
`immich-mod` (image `ghcr.io/therepos/immich-mod`), which passes small loads and every search to `immich-ml` (CPU) and,
from `BATCH_SIZE` photos in a row (50), stops `llama.service` over the VM's D-Bus, sends the batch to `immich-ml-gpu`
(compose profile `gpu`, set only when Docker can use an NVIDIA GPU) and starts llama again 2 minutes after the last
photo. Keep its interface or change both together: container names (`immich`, `immich-mod`, `immich-ml`,
`immich-ml-gpu`, `immich-redis`, `immich-db`), the `.env` names (`IMMICH_DATA`, `PHOTOS_DIR`, `IMMICH_PORT`,
`STATUS_PORT`, `DB_PASSWORD`, `DB_DATA`, `GPU_ENABLED`, `BATCH_SIZE`, `COMPOSE_PROFILES`, `TZ`), and the status page's
`GET /status` JSON (`mode` cpu|pausing|gpu|releasing, `gpu_wait_seconds`). Install makes the owner account and the
read-only library of the photo folder (`/mnt/photos` in Immich) through Immich's API (`/auth/admin-sign-up`,
`/auth/login`, `/libraries`, `/libraries/<id>/scan`); the token and password go to curl on stdin, never in a command
line. A password Install generated is kept in `/etc/immich/admin.pw`; one the owner typed is not stored. No photo
folder mounts the empty `<data>/no-photos`. `model-cache` carries a `CACHEDIR.TAG`, so backups skip it.
A GPU that does not work never keeps Immich down: `gpu_check` (Install, Update) and `up_stack` (a start that fails) leave
`/etc/immich/gpu-wait`, and while it is there `dc` overrules the `.env` (`GPU_ENABLED=0`, no `gpu` profile), so the
owner's setting stays. `immich-gpu.service` runs `setup-immich.sh gpu` after the restart, which starts the GPU part and
removes both. An updated driver (`version mismatch` from nvidia-smi) works only after a restart; every screen says
`Restart VM (GPU driver was updated).`
The database image refuses a data folder that is not on a Linux filesystem (VirtIO-FS, NTFS, network shares), so
`db_place` then sets `DB_DATA` to a folder on the VM's disk named after the data folder (`db_own`:
`/var/lib/immich/postgres-mnt-sec-apps-immich`), on Install, and on Update while no database exists yet, so two data
folders never share or take over a database. Older installs have the plain `/var/lib/immich/postgres` in their `.env` and
keep it. A database already at that name (the data folder was emptied) is kept as `<db>.kept-<time>`.
Immich's nightly dump in `library/backups` keeps the database in the app backups. Install > Restore from backup
restores into the data folder chosen for this install (`RESTORE_TO`, always set) and, when the copy
brings no usable database folder, loads the newest dump into a new database before Immich starts (`db_load`: database
`immich`, or `postgres` for an older dump of every database); a failed load removes the new database and the compose
file, so Install can run again, and one cut off leaves `<db>.loading`, so the next run loads it again. With no dump it
warns and installs fresh. Install over kept photos without a database loads the newest dump without asking. Update (and
`install` on an existing install) does the same load when the compose files exist but no database does, which is the
state after a restore from setup-recovery's own menu; `db_load` never loads over a database that already has accounts. A
copy restored into the folder Immich runs from names another `IMMICH_DATA` (`moved_copy`): the main screen says Restored
from backup, and Update sets `IMMICH_DATA` (and a `no-photos` `PHOTOS_DIR`) to the folder. An `.env` from a backup, or
copied from another folder, may name a database on this VM that is not this folder's: `db_part` leaves that one where it
is and gives the folder its own, loaded from the dump.
The `.env` is edited in place, never emptied: it holds the only copy of the database password, and Uninstall keeps it.
Uninstall > DELETE removes only the folders Immich made and the folder's own database.

`vm-tweaks.sh` (setup-vm.sh > Tweaks, inside the VM) holds short system tweaks for the Ubuntu VM; the PVE host
runs as root and gets a `pve-tweaks.sh` only when a host tweak exists. Each tweak is one `# --- <Name> ---` section with
`<id>_state` (prints `on`/`off`) and `<id>_toggle`, plus a `"<Menu name>|<id>"` entry in `TWEAKS`; the menu lists every
entry as a toggle, so adding a tweak needs no menu code. No sudo writes `/etc/sudoers.d/90-nopasswd-<user>` (checked
with `visudo -c` before it goes live, installing sudo when missing) for the account that ran sudo, or offers a
checklist of login accounts when run as root; turning it off also removes a hand-made file that holds only that rule, and is refused where that would end the account's own sudo (no password, or no other sudo rule).

`setup-claudeubuntu.sh` runs the Claude app on the screen KasmVNC makes (`claude-desktop.service`, display `:1`, port
8444) and shows that same screen at a second address through Selkies (`claude-selkies.service`, port 8445,
`CLAUDE_SELKIES_PORT`): X11 capture of `:1`, video coded on the CPU (the GPU's memory is the local model's), at most
`SELKIES_MAX_KBPS`. Selkies is the address for a tunnel and KasmVNC the fallback: KasmVNC sends a picture of every
changed area and does not slow down, so on a slow path it falls seconds behind, while Selkies sends video steered to
what the path carries. The app, its sign-in, Remote Control and the shared folder depend on neither. Selkies does not
notice a screen that restarted, so its unit is bound to the desktop's (`BindsTo`, `WantedBy`) and every restart of the
desktop restarts it. One login serves both: `set_kasm_password` sets KasmVNC's and writes
`/etc/claude-desktop/selkies.pw`, as Selkies needs it in plain text; an install from before Selkies is asked once more.
The package is the `.deb` of Selkies' newest GitHub release, checked against the release's `SHA256SUMS`. Stream modes
(Settings) are KasmVNC's only; Balanced has no scroll detection, and KasmVNC's own video mode cannot work on Ubuntu
26.04 (log.md). Judge a stream by frames shown and delay on a slow path, never by data alone.
Settings > KasmVNC (`CLAUDE_SCREEN` in the saved settings, `settings kasmvnc-on|kasmvnc-off`) says who makes the
screen. On (`kasmvnc`, the default and what older installs have) is the setup above. Off (`selkies`) makes
`claude-desktop.service` Selkies itself, `selkies session --session xfce` with the same flags (`selkies_flags`): it
brings its own screen and runs the same XFCE desktop and autostart on it, `claude-selkies.service` is removed and port
8444 is closed. KasmVNC stays installed, so on again is one choice and no download. `write_desktop` does either: it
stops the old screen by its own unit first, and when Selkies alone does not answer on its port it goes back to KasmVNC
by itself and says so. The switch asks `[y/N]` both ways, as the desktop restarts. The stream modes show only while
KasmVNC is on; picked by argument while it is off, a mode is only saved. Measured on a copy of Ubuntu 26.04: the same
frames and delay either way, so off is for simplicity, not speed; a secret saved in the keyring under one was read
under the other, and the Claude app opened on the Selkies-made screen.
Alone, its desktop keeps the account's own settings (`--quarantine-xdg=off` in `selkies_screen_unit`): Selkies' separate
copy of them puts `~/.config` in front of `/etc/xdg` for XFCE's settings, which hides Ubuntu's defaults (icon theme, menu
icons). Update compares the service with `selkies_screen_unit`: when it differs it asks `[y/N]` to restart the desktop,
and without a yes writes it for the next restart and says so. The address of the KasmVNC screen never takes that flag.

## Reports

`report-pve.sh` is the only report script. On the host it pipes its own text (the `-c` string or the file; a download
only as a last resort) into every running Linux guest at once (`pct exec`, or `qm guest exec --pass-stdin` for VMs;
guests need no internet), runs there as `report-pve.sh guest`, then writes one file: host sections, a GUEST OVERVIEW
(issues, GPU, llama.cpp and Hermes lines per guest, and why a guest was skipped), then each guest's full report.
`GUEST_REPORTS=0` skips the guests. The file goes to `/mnt/sec/media/shared` (`REPORT_DIR`), or the current
directory when that folder does not exist. Every saved report, those of the Webmin buttons too (`save_name`,
`save_prune` in `setup-webmin.sh`), is named `report-[<what>-]<machine>-<yyyymmdd-hhmm>.txt`, and the newest 5 of each
stay; a pattern of digits keeps other machines' and undated files out of the clean-up. Guest-side functions are prefixed `guest_`; top-level names must stay unique
across both halves. They read llama.cpp from `setup-llama.sh`'s layout (`/etc/llama/env`, service `llama`,
`/opt/llama`) and Hermes from `setup-hermes.sh`'s (`/opt/hermes/data`, a link to the host folder on current installs,
so its owner is read with `stat -L`); keep the paths in step when those change.
`collect` passes every section through `_redact`, so new sections need no masking of their own; `.env` files are
listed by variable name only, and of the Hermes log only warnings and errors are kept (it can hold chat text).
The Hermes section also shows its compose file, the shared folder as Hermes sees it (`rw`/`ro`/`off`), every scheduled
job (schedule, script or agent, model, last status, failure streak; never the prompt), each connected account's status
line from the Google, Outlook and GitHub helpers, rule counts, memory sizes against their limits (never the text), and
skills by category; the overview line adds the shared folder and failing jobs.
SECRET LOCATIONS (host and each guest) says where the masked values live: path, mode, owner and setting names,
never values. It finds settings files holding a secret-looking key, whole-file secrets (`*.pw`, `rclone.conf`,
SSH private keys, `/etc/pve/priv`) and containers with a secret in their environment; an installer that stores
a secret in a new kind of file adds its name pattern to `_secret_files`.

## Documentation

- Script header: shebang; bootstrap (main scripts) or the `# Run by` line (supporting scripts); `# Name:` (every script in `apps/`); `# Purpose:` in one line; a fence. Optional
  sections follow (`# Usage:`, `# Markers:`, `# Note:`), closed by a fence.
- `# Usage:` lists commands only: one per line, descriptions aligned in one column, never wrapped.
- Explanations (how, why, what CI does) live in AGENTS.md, not in script headers.
- Concise, standard terms (bootstrap, shared block, lint, fence); no filler words.
- Code comments only where the reason is not obvious, one line each.
- `log.md`: problems solved, newest first, so the reasoning can be revisited; it records what was wrong and how it
  was fixed, not what the repo does. The PR that solves a problem needing a decision adds
  `## yyyy-mm-dd · <what was solved> (#<PR>)` with numbered points **Problem**, **Fix** and **Watch for**.
  Routine feature work is not logged.
- Refinement: a rule recorded after the owner's correction gets a lint check when it can be checked mechanically.

## Before pushing

- `scripts/lint.sh --fix --changed origin/main` must pass. `--fix` repairs the bootstrap, the shared blocks and
  missing shared-block markers; fix the rest by hand. Options combine. `--changed` checks every script when
  `sync-codes.sh`, `lint.sh` or `ci-lint.yml` changed.
- `python3 -m unittest discover -s tests` must pass (`-p test_x.py` for one file).
- CI checks changed scripts on every PR and push (every script weekly, on a manual run, or when those files
  change) and commits safe fixes to the branch that was pushed: the PR branch, or `main` after a direct edit or
  a merge (`lint: auto-fix ...` by `github-actions[bot]`), then starts a lint and a test run and, on `main`,
  a script page build for that commit. A run fails, and emails, only for what `--fix` cannot repair. Pull before pushing to
  `main` from a clone: the bot may have added a commit.
- Work on a branch and open a PR (`gh api repos/<owner>/<repo>/pulls`, body via `-F body=@file`; GraphQL `gh pr` commands
  are blocked here); merge it yourself, without asking, as soon as lint is green. Dry-run host-changing flows with stub `qm`/`pct`/`ssh` first on `PATH`
  against a copy whose `/etc/pve` paths point to a temp dir.
