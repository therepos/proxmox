## Usage

Sets up Hermes, your own AI agent on Telegram or in the Hermes app, in a container on the Proxmox host.

## Structure

```
Hermes
├── Status
├── Logs
├── Update
├── Models
│   ├── Main
│   │   ├── Local
│   │   │   ├── Model
│   │   │   ├── Load on demand
│   │   │   └── Thinking mode
│   │   └── <each cloud provider>
│   │       ├── Model
│   │       ├── API key
│   │       └── Remove key
│   ├── Local
│   │   ├── Download a model
│   │   │   ├── Other model
│   │   │   └── <each built-in model>
│   │   ├── Remove a model
│   │   ├── Load on demand
│   │   ├── Thinking mode
│   │   ├── Configure llama.cpp
│   │   │   ├── Server
│   │   │   ├── Repair
│   │   │   └── Update
│   │   └── <each downloaded model>
│   └── Fallback
│       ├── <each cloud provider>
│       │   ├── Set as fallback
│       │   ├── Model
│       │   ├── API key
│       │   └── Remove key
│       └── Remove
├── Connector
│   ├── Telegram
│   │   ├── Connect
│   │   └── Disconnect
│   ├── Google
│   │   ├── Status
│   │   ├── Connect
│   │   ├── Disconnect
│   │   └── Consent pages
│   ├── Outlook
│   │   ├── Connect
│   │   └── Disconnect
│   └── GitHub
│       ├── Connect
│       ├── Disconnect
│       ├── Repair
│       └── <each account>
├── Browser
├── Settings
│   ├── Shared folder
│   ├── Webapp login
│   ├── Move to host
│   └── Delete old
├── Reinstall
└── Uninstall
```

- **Status** - checks what is set up, one line each, then what is wrong and how to fix it.
- **Update** - the newest Hermes, its tools and chat commands. Sign-ins, memories and skills stay. Repairs file permissions.
- **Models** - which AI answers.
  - **Main** - the AI model Hermes uses. Choosing another under Model switches to it at once.
  - **Local** - models on your own GPU VM. Choosing one switches to it.
    - **Download a model** - a built-in one, or any from Hugging Face that fits the GPU.
    - **Remove a model** - deletes one or all of them, except the running one.
    - **Load on demand** - on frees the GPU after 15 idle minutes; the next message loads the model again, so that reply is slow.
    - **Thinking mode** - local models think before they answer: smarter, slower. Cloud models are not affected.
    - **Configure llama.cpp** - build, port and speed, and stops or starts the server.
  - **Fallback** - the model that answers when the main one fails.
- **Connector** - the apps and accounts Hermes can use.
  - **Telegram** - connects the bot you chat with.
    - **Disconnect** - for the Hermes app instead: alerts move to your phone, then the bot's key is removed.
  - **Google** - Gmail, Calendar, Tasks and Contacts. Connect adds an account or signs one in again; yours is `owner`.
  - **Outlook** - Outlook mail, one or more accounts. Connect adds one or signs one in again.
  - **GitHub** - Hermes works under its own bot account, not yours. Choosing another account switches to it.
    - **Connect** - adds another account. It stays off until chosen.
    - **Disconnect** - removes one. If it was on, another takes over.
    - **Repair** - reinstalls the GitHub tools in Hermes.
    - **One at a time** - Hermes reaches only the repos of the account that is on, scheduled jobs too.
- **Browser** - a web browser in a separate VM, cut off from your home network.
- **Settings** - what can change after Install.
  - **Shared folder** - a host folder to pass files between you and Hermes.
  - **Webapp login** - changes the username and password of the Webapp.
  - **Move to host, Delete old** - only on older installs, while there is data to move or an old copy to delete.
- **Reinstall** - rebuilds the container. Keep data keeps everything, Start fresh moves the old data aside.
- **Uninstall** - removes the container. The data folder stays.

## Parts

- **Commands** - you type them in the chat, no AI, e.g. `/gcal`.
- **Skills** - notes that tell the AI how to do something.
- **Tools** - programs that do the work, run by the AI or a command.
- **Jobs** - run on a timer by themselves.
- **Webapp** - logs, skills, memory and settings in a browser, at `http://<hermes-ip>:9119`. Status shows the address.
  - **From outside** - https through a Cloudflare tunnel, locked with Cloudflare Access. Never forward the port.
  - **Phone and desktop apps** - with Cloudflare Access on, they need the home or Tailscale address.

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

- **/mnt/sec/apps/hermes** - all of Hermes' data on the host, seen as `/opt/data` in the container.
  - **config.yaml** - main settings. Restart Hermes after a change.
  - **SOUL.md** - personality and standing instructions.
  - **.env** - API keys and the Telegram bot token.
  - **memories** - what Hermes remembers about you.
  - **skills** - instructions for particular tasks.
  - **cron** - scheduled jobs.
  - **scripts** - small programs Hermes writes for itself.
  - **plugins** - the chat commands below.
  - **bin** - tools Hermes can run.
    - **hermes-google** - Gmail, Calendar and Contacts.
    - **hermes-time** - turns "Fri 3pm" into an exact time.
    - **hermes-tasks** - Google Tasks.
    - **hermes-help** - `/menu` and the help of each command.
    - **hermes-models** - switches the local model, limits uncensored ones and adds the daily fresh chat.
    - **hermes-github** - GitHub access for the bot accounts.
  - **google_accounts** - sign-ins and mail rules of extra accounts. Don't edit by hand.
  - **secrets** - sign-ins for Google, Outlook, GitHub and the AI provider. Don't edit by hand.
  - **state.db** - chat history.
  - **logs, cache** - safe to delete, not backed up.

## Commands

```
Hermes chat
├── /menu
├── /local
│   ├── list
│   ├── <number>
│   ├── on
│   ├── off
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
    ├── dob week
    ├── dob month
    ├── dob quarter
    ├── dob <month>
    ├── dob <year>
    ├── show <name>
    ├── notes <name>
    ├── notes <name> > <heading> > <item>
    ├── find <name>
    ├── sync <name>
    ├── sync all
    ├── load <name>
    ├── delete <name>
    ├── ok
    └── no
```

- **/menu** - lists the commands and skills added here. Hermes' own are in `/help`.
- **/local** - the local model on the GPU. `/local 2` loads number 2 of `/local list`, and turns it on if it was off.
  - **on, off** - off frees the GPU for another app. It stays off until `on`, or until the GPU VM restarts.
  - **/local add** - downloads and loads a Hugging Face model, e.g. `/local add unsloth/gpt-oss-20b-GGUF`.
  - **/local fix** - after a failed load, suggests a fix to try. Needs a fallback model.
- **/gt** - your Google Tasks, e.g. `/gt add milk`.
- **/gcal** - your Google Calendar, e.g. `/gcal add dentist fri 3pm for 90m`.
  - **move, delete** - name the event by its title or its number in the last list.
- **/gc** - your Google Contacts, e.g. `/gc phone ann tan`.
  - **notes** - shows a person's notes, or adds an item, e.g. `/gc notes ann tan > food > laksa`.
  - **dob** - who has a birthday in that time, and the age they turn.
  - **sync, load** - copies a person from the primary to the secondary account, and back.
- **ok, no** - answers a preview. Nothing changes until you say `ok`. After a `/gc` preview, tap or type just `ok` or `no`.
- **Fresh chat** - in Telegram, your first message after 4 am starts a new chat. Memories stay. `/new` does the same any time.
- **Uncensored models** - can only use the web, look at pictures, and read and write `@apphub/hermes` in the shared folder.
