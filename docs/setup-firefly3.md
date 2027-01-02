## Usage

Sets up the official [Firefly III](https://github.com/therepos/firefly3-mod) with automatic bank statement import on the Docker VM.

## Structure

```
Firefly III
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

- **Install** - one screen: change a setting on its row, then choose Install. The first account you register is the owner.
  - **Start fresh, Restore from backup** - asked only when there is no data yet.
- **Status** - checks Firefly, the database, the daily jobs and the import.
- **Import now** - reads the statements folder at once. It also runs every hour.
- **Update** - the newest Firefly III and import. Data stays.
- **Settings** - where statements are read from and messages about them. Changes apply at once.
  - **Statements folder** - where you drop bank statements. Change it on its row; a path under the shared folder is enough.
  - **Telegram** - a message after each import. Needs a bot token and chat ID.
  - **Shortcut** - adds the `setup-firefly3` command.
- **Uninstall** - removes the containers. Data stays unless you type `DELETE`.
- **Commands** - skip the menu: `setup-firefly3.sh [install|status|update|import]`

## App

```
VM
├── /mnt/sec/apps/firefly3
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
├── /mnt/sec/media/shared/@apphub/firefly3/statements
└── docker
    ├── firefly3
    ├── firefly3-db
    ├── firefly3-cron
    ├── firefly3-token
    └── firefly3-import-bankstatement
```

- **/mnt/sec/apps/firefly3** - all of Firefly's data. `FIREFLY_DATA_DIR` changes it for a new install.
  - **docker-compose.yml** - replaced on Update, so don't edit it.
  - **.env** - statements folder, port, time zone and Telegram. Change it from the menu.
  - **secrets** - keys that open the database. Keep them with the data.
  - **firefly-token** - the import's access to Firefly.
  - **state.json** - statements already imported, so none is added twice.
