## Usage

Run `setup-firefly.sh` as root on the Docker VM, not the Proxmox host. It offers to install Docker first when
it is missing. Visit [therepos.github.io/proxmox](https://therepos.github.io/proxmox/) for the command.

1. **Commands:** `setup-firefly.sh install`, `status`, `update` and `import` run that step without the menu.
2. **Settings:** `FIREFLY_DATA_DIR` sets the data folder for a new install (default: `/mnt/sec/apps/firefly`).
   An existing install is found from its containers.

## Setup

```
Firefly
├── Install
│   ├── Start fresh
│   └── Restore from backup
├── Status
├── Import now
├── Update
├── Settings
│   ├── Statements folder
│   ├── Telegram
│   └── Shortcut
├── Guide
└── Uninstall
```

1. **Main screen:** whether Firefly runs and its address, the versions of Firefly III and the import, and the
   last statement imported.
2. **Install:** sets up Firefly III with its bank statement import from
   [therepos/firefly](https://github.com/therepos/firefly). It shows the statements folder, data folder and port
   with one `Use these? [Y/n]` (`n` lists them to change one at a time), then asks whether to send a Telegram
   message after each import (bot token and
   chat ID, checked with a test message). With no data yet it asks Start fresh or Restore from backup. Then it
   starts Firefly and waits while you register in the browser: the first account is the owner, and the import
   connects to it by itself within a minute. Enter skips the wait. With data already in the data folder, it
   uses that data and asks nothing about a backup.
3. **Status:** checks Docker, Firefly's web page, the database, the daily jobs, the import, its connection to
   Firefly and the statements folder.
4. **Import now:** reads the statements folder at once and shows what was added. The import also runs every
   hour by itself.
5. **Update:** the newest Firefly III and import. Data and settings are kept.
6. **Statements folder:** where you drop bank statements. A new folder is made if it does not exist.
7. **Telegram:** shows `[on]` or `[off]`. On asks for the bot token and chat ID; off asks `[y/N]` first.
8. **Shortcut:** adds a `setup-firefly` command that runs the latest version of this script from GitHub.
9. **Uninstall:** removes Firefly's containers. The data is kept unless you type `DELETE`; Install with the same
   data folder brings Firefly back.

## App

```
VM
├── /mnt/sec/apps/firefly
│   ├── compose
│   │   ├── docker-compose.yml
│   │   └── .env
│   ├── secrets
│   │   ├── app_key
│   │   ├── db_password
│   │   └── cron_token
│   ├── db
│   ├── upload
│   └── import-bankstatement
│       ├── firefly-token
│       └── state.json
├── /mnt/sec/media/shared/@apphub/firefly/statements
└── docker
    ├── firefly
    ├── firefly-db
    ├── firefly-cron
    ├── firefly-token
    └── firefly-import-bankstatement
```

1. **`/mnt/sec/apps/firefly`:** all of Firefly's data. Your app backups include it because it sits under
   `/mnt/sec/apps`.
2. **`docker-compose.yml`:** downloaded from therepos/firefly on Install and Update; don't edit it by hand.
3. **`.env`:** this install's settings: statements folder, port, time zone and Telegram. The menu changes it.
4. **`secrets`:** made on the first start. They open the database, so keep them with the rest of the data.
5. **`firefly-token`:** the import's access to Firefly, made after you register and renewed by itself.
6. **`state.json`:** which statements the import has done, so none is added twice.
7. **`statements`:** where you drop bank statements, read-only to the import.
8. **Portainer:** lists the stack, like other apps installed by these scripts, but changes go through this menu.
