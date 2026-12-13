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
│   ├── Move data to host
│   ├── Fix permissions
│   └── Delete old copy
├── Reinstall
└── Uninstall
```

1. **Update:** pulls the latest Hermes image. Opening Google or GitHub reinstalls hermes-google or
   hermes-github (and their skills) from this repo. Sign-ins, memories and the owner's own skills stay as they are.
   It also removes the old nightly GitHub backup of earlier installs.
2. **Models:** the main model, a local llama.cpp model in the GPU VM, and a fallback used when the main one
   fails.
3. **Browser:** a sandbox VM where Hermes browses, cut off from the LAN.
4. **Shared folder:** a host folder Hermes and the owner both use to exchange files.
5. **Backups:** setup-backup.sh on the host backs up the whole `/mnt/sec/apps/hermes` folder, which is all of
   `/opt/data` below, `.env`, `secrets` and `state.db` included, `logs` and `cache` left out.
   Items show only when they apply. Move data to host and Delete old copy are one-time steps for installs whose
   data is still on the container's disk.
6. **Install and Reinstall:** when Hermes data already exists on the host, choose Keep data or Start fresh
   (the old folder is set aside, never deleted).
7. **Supporting scripts in `apps/`:** hermes-data (host data folder, move, permissions), hermes-llm (local
   model), hermes-sandbox (browser VM).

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
5. **`memories`:** facts Hermes keeps across chats.
6. **`skills`:** step-by-step know-how it loads when a task matches.
7. **`cron`:** scheduled jobs.
8. **`scripts`:** the owner's own scripts those jobs run.
9. **`plugins`:** add-ons.
10. **`bin`:** tools Hermes runs.
11. **`hermes-google`:** adds Gmail and Contacts for extra Google accounts, sorts mail by saved rules and
    installs the gmail-accounts and google-contacts skills.
12. **`hermes-github`:** lets Hermes work as a GitHub App, opening pull requests without holding the owner's
    token.
13. **`google_accounts`:** a Gmail sign-in and the saved mail rules for each Google account hermes-google uses.
    Never edit by hand.
14. **`secrets` (with `google_*.json`, `auth.json`):** sign-ins for Google, Outlook, the GitHub App and the model
    provider. Never edit by hand.
15. **`state.db`:** chat history and runtime state, rebuilt empty if lost.
16. **`logs`, `cache`:** disposable; left out of backups.
