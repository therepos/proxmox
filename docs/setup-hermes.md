## Usage

Run `setup-hermes.sh` on the Proxmox host. Visit [therepos.github.io/proxmox](https://therepos.github.io/proxmox/) for the command.

## Setup

```
Hermes Agent
├── Status
├── Logs
├── Update
├── Models
│   ├── Main model
│   ├── Local model
│   └── Fallback model
├── Telegram
│   └── Connect bot
├── Google
│   ├── Connect account
│   ├── Remove account
│   └── Consent pages
├── Outlook
│   └── Connect account
├── GitHub
│   ├── Connect app
│   ├── Protect repos
│   └── Disconnect
├── Dashboard
├── Browser
├── Shared folder
├── Backups
│   ├── Save to file
│   ├── Nightly to GitHub
│   ├── Move data to host
│   ├── Fix permissions
│   └── Delete old copy
├── Reinstall
└── Uninstall
```

1. **Update:** pulls the latest Hermes image. Opening Google or GitHub reinstalls hermes-google or
   hermes-github (and their skills) from this repo. Sign-ins, memories and the owner's own skills stay as they are.
2. **Models:** the main model, a local llama.cpp model in the GPU VM, and a fallback used when the main one
   fails.
3. **Browser:** a sandbox VM where Hermes browses, cut off from the LAN.
4. **Shared folder:** a host folder Hermes and the owner both use to exchange files.
5. **Backups:** Save to file packs all of `/opt/data` except `logs` and `cache` into
   `/root/hermes-backup-<time>.tar.gz` on the host, `.env`, `secrets` and `state.db` included; Hermes stops while
   it runs. Nightly to GitHub copies only `config.yaml`, `SOUL.md`, `memories`, `skills`, `scripts` and the `cron`
   jobs at 03:30, never `.env`, `secrets`, `google_accounts`, `bin`, `plugins` or `state.db`, and pushes nothing
   if it finds a secret. setup-backup.sh also backs up the whole `/mnt/sec/apps/hermes` folder, caches left out.
   Items show only when they apply. Move data to host and Delete old copy are one-time steps for installs whose
   data is still on the container's disk.
6. **Install and Reinstall:** when Hermes data already exists on the host, choose Keep data or Start fresh
   (the old folder is set aside, never deleted).
7. **Supporting scripts in `apps/`:** hermes-data (backups, move, permissions), hermes-llm (local model),
   hermes-sandbox (browser VM), hermes-backup (nightly GitHub copy).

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
                │   └── hermes-github
                ├── google_accounts
                ├── secrets
                ├── state.db
                ├── logs
                └── cache
```

1. **`/mnt/sec/apps/hermes`:** all Hermes data on the host, mounted into the container as `/opt/data`, so
   the data survives a reinstall of the container.
2. **`config.yaml`:** how Hermes runs. Main and fallback model and provider, which tools it may use on each
   platform (Telegram, dashboard), Telegram settings, memory, skills and context options. A change applies
   after a restart. No keys here.
3. **`SOUL.md`:** Hermes's standing instructions and personality, read at the start of every chat.
4. **`.env`:** API keys and the Telegram bot token (mode 600).
5. **`memories`:** facts Hermes keeps across chats. **`skills`:** step-by-step know-how it loads when a task
   matches.
6. **`cron`:** scheduled jobs. **`scripts`:** the owner's own scripts those jobs run. **`plugins`:** add-ons.
7. **`bin`:** tools. hermes-google adds Gmail and Contacts for extra Google accounts, sorts mail by saved
   rules and installs the gmail-accounts and google-contacts skills. hermes-github lets Hermes work as a GitHub App,
   opening pull requests without holding the owner's token.
8. **`google_accounts`, `secrets` (with `google_*.json`, `auth.json`):** sign-ins for Google, Outlook, the GitHub
   App and the model provider. Never edit by hand.
9. **`state.db`:** chat history and runtime state, rebuilt empty if lost. **`logs`, `cache`:** disposable;
   caches are left out of backups.
