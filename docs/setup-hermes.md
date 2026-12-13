## Usage

Run `setup-hermes.sh` on the Proxmox host. Visit [therepos.github.io/proxmox](https://therepos.github.io/proxmox/) for the command.

## Menu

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

1. Models: the main model, a local llama.cpp model in the GPU VM, and a fallback used when the main one fails.
2. Browser: a sandbox VM where Hermes browses, cut off from the LAN.
3. Shared folder: a host folder Hermes and the owner both use to exchange files.
4. Backups: items show only when they apply. Move data to host and Delete old copy are one-time steps for
   installs whose data is still on the container's disk.
5. Install and Reinstall: when Hermes data already exists on the host, choose Keep data or Start fresh
   (the old folder is set aside, never deleted).

## Setup

```
Proxmox host
├── /mnt/sec/apps/hermes
└── LXC
    └── Docker
        └── hermes
            └── /opt/data
                ├── bin
                │   ├── hermes-google
                │   └── hermes-github
                ├── skills
                ├── cron
                ├── memories
                └── config.yaml
```

1. `/mnt/sec/apps/hermes` holds all Hermes data, mounted into the container as `/opt/data`, so setup-backup
   backs it up like any other app. A rule in the permission auto-fix keeps it owned by Hermes.
2. hermes-google: Gmail and Contacts for extra Google accounts; sorts mail by saved rules and installs the
   gmail-accounts and google-contacts skills.
3. hermes-github: Hermes works as a GitHub App, so it opens pull requests without holding the owner's token.
4. Supporting scripts in `apps/`: hermes-data (backups, move, permissions), hermes-llm (local model),
   hermes-sandbox (browser VM), hermes-backup (nightly GitHub copy).
5. Update pulls the latest Hermes image. Opening Google or GitHub reinstalls hermes-google or hermes-github
   (and their skills) from this repo. Sign-ins, memories and the owner's own skills stay as they are.
