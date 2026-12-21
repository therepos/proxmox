## Usage

Run `setup-hermes.sh` on the Proxmox host. Visit [therepos.github.io/proxmox](https://therepos.github.io/proxmox/) for the command. `setup-hermes.sh update` updates Hermes without the menu.

## Setup

```
Hermes Agent
├── Status
├── Logs
├── Update
├── Models
│   ├── Main
│   │   ├── Local
│   │   └── <each cloud provider>
│   │       ├── Set as main
│   │       ├── Model
│   │       ├── API key
│   │       └── Remove key
│   ├── Local
│   │   ├── <each downloaded model>
│   │   ├── Download a model
│   │   │   ├── <each built-in model>
│   │   │   └── Other model
│   │   ├── Remove model
│   │   └── Server llama.cpp
│   │       ├── Repair
│   │       └── Update
│   └── Fallback
│       ├── <each cloud provider>
│       │   ├── Set as fallback
│       │   ├── Model
│       │   ├── API key
│       │   └── Remove key
│       └── Remove
├── Telegram
│   └── Connect
├── Google
│   ├── Status
│   ├── Connect
│   ├── Remove account
│   ├── Consent pages
│   └── Update tools
├── Outlook
│   └── Connect
├── GitHub
│   ├── Connect
│   └── Disconnect
├── Browser
├── Backups
│   ├── Move to host
│   ├── Permissions
│   └── Delete old
├── Settings
│   ├── Thinking
│   ├── Shared folder
│   ├── Dashboard
│   └── Dashboard login
├── Reinstall
└── Uninstall
```

1. **Update:** gets the newest version of Hermes. Your sign-ins, memories and skills are kept. It also refreshes
   the rules for uncensored models and `/local`, and updates
   the Google tools, the `/gc`, `/gcal`, `/gt` and `/menu` commands and the Google skills, and restarts Hermes when they
   changed; Google > Update tools does the same on its own. Opening GitHub in the menu refreshes the
   hermes-github tool. Update also removes the old nightly GitHub backup that earlier versions set up.
   Google > Remove account also lists your own sign-in, last; removing it asks you to type yes.
   Opening Google installs the Google tools only when they are missing. Its Status lists the commands, skills
   and each Google account.
2. **Models:** chooses the AI model Hermes uses: a main model, a local model that runs on your own GPU VM,
   and a fallback model Hermes switches to when the main one fails.
   - Main lists Local (when installed) and Anthropic, OpenAI, Google and OpenRouter, with `[on]` beside the one
     in use and the end of each saved key. Choosing Local makes it the main model. Switching or repairing the
     local model leaves a cloud main model as it is; a first local install asks.
   - A provider opens its own screen: Set as main uses the model shown, Model picks one from the provider's
     own list, API key replaces the key after the provider accepts it, and Remove key shows only while
     neither main nor fallback uses it.
   - Fallback lists the same providers and opens the same screen, with Set as fallback.
   - The GPU VM is checked once per run; switching, downloading or removing a model checks it again.
   - The Models screen shows Main as Local while the local model is the main one, and Local as the running
     model and how many are downloaded.
   - Local lists every downloaded model with its size: choosing one switches to it. Remove model deletes the
     one chosen, or all of them, with its vision file and saved settings; the running model cannot be removed.
     Server llama.cpp shows the build, port and speed: Running stops or starts the server, Repair runs the
     server's installer again in the GPU VM, Update installs the newest llama.cpp release.
   - Repair and switching keep the local model's Thinking setting. When the local model refuses Hermes's
     reasoning effort (Qwen4 takes low and high, not medium), Local sets one it takes for that model only.
3. **Settings:** every on/off switch in one list, each showing whether it is on; choosing one turns it on or
   off, and turning one off asks first. Thinking shows only when a GPU VM runs a local model, and makes it
   think before it answers (smarter, slower replies). Shared folder is a host folder that you and Hermes both use to pass files. Dashboard is a web page
   on your home network, `http://<host-ip>:9119`, with logs, skills, memory and settings, behind the login
   you choose (Dashboard login changes it); Update moves older installs to the Hermes Webapp, same address
   and login.
4. **Status:** one line per check, then a count and `To fix:` steps for real problems. Each switch that is on
   gets a check that it works (Hermes can write the shared folder, the dashboard answers), and so do the
   uncensored rules and `/local`. A switch left off is an `[INFO]` line under `Notes:`, not a warning. Thinking, the dashboard
   when off, and the browser sandbox share one `[INFO]` line.
5. **Browser:** gives Hermes its own web browser in a separate VM, which cannot reach the rest of your home
   network.
6. **Backups:** Hermes keeps all its data in `/mnt/sec/apps/hermes` on the host, so a backup of the host's
   app folders covers it. That is everything under `/opt/data` below, including keys, sign-ins and chat
   history. Only `logs` and `cache` are skipped.
   This menu shows only the options that apply to your install. Move to host and Delete old are
   one-time steps for older installs that still keep their data inside the container.
7. **Install:** when Hermes data is already on the host, you choose Keep data or Start fresh. Start fresh
   moves the old data aside and never deletes it.
8. **Reinstall:** rebuilds the container and asks the same Keep data or Start fresh question as Install.
9. **hermes-data (supporting script in `apps/`):** where the data is kept, moving it and permissions.
   setup-hermes runs it for you.
10. **hermes-llm (supporting script in `apps/`):** the local model. setup-hermes runs it for you.
11. **hermes-sandbox (supporting script in `apps/`):** the browser VM. setup-hermes runs it for you.
12. **hermes-accounts (supporting script in `apps/`):** the Google, Outlook and GitHub screens. setup-hermes runs
    it for you.

## App

```
proxmox
├── /mnt/sec/apps/hermes
└── LXC
    └── docker
        └── hermes
            └── /opt/data
                ├── config.yaml
                ├── SOUL.md
                ├── .env
                ├── memories
                ├── skills
                ├── cron
                ├── scripts
                ├── plugins
                ├── bin
                │   ├── hermes-google
                │   ├── hermes-time
                │   ├── hermes-tasks
                │   ├── hermes-help
                │   ├── hermes-models
                │   └── hermes-github
                ├── google_accounts
                ├── secrets
                ├── state.db
                ├── logs
                └── cache
```

1. **`/mnt/sec/apps/hermes`:** the folder on the host that holds all of Hermes' data. Inside the container
   it shows up as `/opt/data`, so the data stays when the container is rebuilt.
2. **`config.yaml`:** Hermes' main settings: which models it uses, which tools it may use in Telegram and the
   dashboard, and its Telegram, memory and skill settings. Restart Hermes after you change it. No keys are kept
   here.
3. **`SOUL.md`:** Hermes' personality and standing instructions, which it reads at the start of every chat.
4. **`.env`:** your API keys and the Telegram bot token, in a private file (mode 600).
5. **`memories`:** what Hermes remembers about you from one chat to the next.
6. **`skills`:** written instructions for particular tasks, which Hermes reads when a task needs one.
7. **`cron`:** the jobs Hermes runs on a schedule, and when each one runs.
8. **`scripts`:** small programs Hermes writes for itself, such as the Outlook sign-in. Scheduled jobs and the
   menu run them.
9. **`plugins`:** extra features added to Hermes, such as the `/gt`, `/gcal`, `/gc` and `/menu` commands.
10. **`bin`:** command-line tools Hermes can run, including the six below.
11. **`hermes-google`:** reads and sorts Gmail by rules you approved, manages your Google Calendar with a
    preview before every change, connects Gmail and Contacts for extra accounts such as a family member's,
    answers `/gc` and `/gcal`, and adds the skills that tell Hermes how to use it.
12. **`hermes-time`:** turns plain words such as "Fri 3pm for 90 minutes" into exact times in your time zone
    (Hermes' `timezone` setting, else the server's), so calendar entries land on the right day and hour.
13. **`hermes-tasks`:** your Google Tasks, through `/gt` (see Commands below); a pasted shopping list gets
    a preview first.
14. **`hermes-help`:** builds the help that `/gt`, `/gcal` and `/gc` show when sent on their own, so every
    command lists its actions in the same layout, and adds `/menu`.
15. **`hermes-models`:** answers `/local`: lists the downloaded local models, asks the GPU VM to load or add
    one, and once that ends points Hermes at the new model, with a reasoning effort it takes. Its `local-model`
    skill has Hermes answer questions about the local model from there, not from its own container, which has no
    GPU. It also adds the uncensored rules (see Commands below).
16. **`hermes-github`:** lets Hermes work on GitHub under its own bot account, so it can open pull requests
    without your personal token.
17. **`google_accounts`:** the saved sign-in and mail-sorting rules for each extra Google account. Don't edit
    these files by hand.
18. **`secrets`:** saved sign-ins for Google, Outlook, the GitHub bot and the AI model provider, such as
    `google_*.json` and `auth.json`. Don't edit these files by hand.
19. **`state.db`:** chat history and Hermes' current state. If it is lost, Hermes starts a new, empty one.
20. **`logs`:** Hermes' log files, safe to delete. They are not backed up.
21. **`cache`:** temporary files, safe to delete. They are not backed up.

## Commands

```
Telegram
├── /menu
├── /local
│   ├── <number>
│   ├── status
│   ├── add <repo>
│   └── fix
├── /gt
│   ├── add <item>
│   ├── list
│   └── done <item>
├── /gcal
│   ├── list <day>
│   ├── list week
│   ├── list month
│   ├── add <title> <when>
│   ├── move <event> <when>
│   ├── delete <event>
│   ├── ok
│   └── no
└── /gc
    ├── address <name>
    ├── phone <name>
    ├── email <name>
    ├── birthday week
    ├── birthday month
    ├── birthday quarter
    ├── birthday <month>
    ├── birthday <year>
    ├── show <name>
    ├── notes <name>
    ├── find <name>
    ├── sync <name>
    ├── sync all
    ├── load <name>
    ├── delete <name>
    └── ok
```

1. **Commands:** typed in a private chat with Hermes, e.g. `/gt add milk`, `/gcal list fri` or
   `/gc address ann tan`. They run the tool directly with no AI model in between, so the answer is always the
   tool's own. Send the command on its own (`/gt`, `/gcal`, `/gc`) to see how to use it.
2. **`/menu`:** lists the commands and skills this setup adds, then the skills Hermes made for itself. Hermes'
   own commands and skills are in `/help`.
3. **`/local`:** changes the model loaded on your own GPU, which holds one at a time. Connecting Telegram adds
   it and Update refreshes it. It shows the loaded model and buttons with the others already downloaded, also
   ones you copied into the models folder yourself; `/local 2` picks by number. Your fallback model answers
   while it loads. Hermes messages you when it is ready, with its GPU/RAM split (`11 of 40 MoE layers on the CPU, 29 on the GPU`), speed, context and reasoning effort; `status` shows
   the same, or how far a load has got.
4. **`/local add`:** takes a Hugging Face name (`/local add unsloth/gpt-oss-20b-GGUF`), shows the files
   that fit as buttons, then downloads, tunes and loads, with a message at each slow step.
5. **`/local fix`:** when a load fails, your previous model runs again. With a fallback model that has an API
   key, Hermes reads the VM's logs and says why, and when extra llama-server flags may help, `fix` shows them
   with Try it and Not now buttons. Nothing changes until you tap Try it. Each diagnosis is one call to the
   fallback model, so it uses API credit. Without one, Hermes says where to look (setup-llama.sh > Status in the
   GPU VM).
6. **Uncensored models:** research only, however you picked the model (`/local`, `/model` or the Models menu) and
   in every chat. Install adds this rule and Update checks it. Such a model can search and read the web, and read
   files you put in `@apphub/hermes` in the shared folder. Mail, calendar, other files, the terminal, browser,
   memory, past chats and every change are blocked while it answers, because such models follow instructions
   hidden in pages and files far more often, and with the web open whatever it reads could leak. The rule knows
   the model by its name (uncensored, abliterated, heretic and similar), so one with a plain name is not caught.
7. **`/gt`:** your default Google Tasks list. A pasted shopping list goes as a normal message instead.
8. **`/gcal`:** your own Google Calendar. `list` takes a day in plain words (`today`, `tomorrow`, `fri`, `18 dec`),
   or `week` / `month` for the next 7 or 30 days, and numbers the events.
9. **`add`:** the title, then the time at the end (`/gcal add dentist fri 3pm`); add `for 90m`, `until 5pm` or
   `all day`. A day with no time is an all-day event. Events last an hour unless you say otherwise.
10. **`move`, `delete`:** name the event by words from its title (`/gcal move dentist fri 4pm`) or by its number
   from the last list (`/gcal delete 2`). When several events match, you get a numbered list to pick from. A move
   keeps the event's length.
11. **`/gcal ok`:** add, move and delete show a preview with the exact day and time first and change nothing until
   you answer `/gcal ok` (or `/gcal no`).
12. **`address`, `phone`, `email`:** only that detail. `show` is everything saved about the person (birthday
   included), `notes` their notes, `find` everyone matching in short.
13. **`birthday`:** everyone in secondary with a birthday in the next 7 (`week`), 30 (`month`) or 90 (`quarter`)
   days, with the age they turn when the year is saved. Plain `birthday` is the week. A month (`jan`, `march`)
   lists that whole month: this year's, or next year's once it has passed. A year (`2027`) lists all of it by
   month, with the age each person turns that year.
14. **Accounts:** `/gc` looks in both Google accounts connected for contacts, `primary` (the short list on
   your phone) and `secondary` (everyone, with notes). Add `in primary` or `in secondary` to look in one only.
15. **`sync`:** copies a person from primary to secondary. `load` copies them back. `delete` takes
   `from primary` or `from secondary`.
16. **`ok`:** sync, load and delete show a preview first and change nothing until you answer. Answer with
   `/gc ok`, `/gc no`, or the number of the person you mean (`/gc 2`).
