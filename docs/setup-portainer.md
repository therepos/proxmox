## Usage

Sets up Portainer on the Docker VM and deploys your apps from `therepos/docker`.

## Structure

```
Portainer
├── Install
│   ├── Restore from backup
│   ├── Start fresh
│   └── Finish in the browser
├── Update
├── Manage stacks
├── Settings
│   ├── Change GitHub PAT
│   ├── Reset Portainer admin password
│   ├── Delete old copy
│   └── Shortcut
└── Uninstall
```

- **Install** - opens at `https://<host-ip>:9443`. Uses the data in `/mnt/sec/apps/portainer` when there is any.
  - **Restore from backup** - brings back Portainer, its stacks and their app data.
  - **Start fresh** - makes the admin account, asks for the GitHub token and offers apps to deploy.
  - **Finish in the browser** - leaves the setup to Portainer's own page.
- **Update** - the newest Portainer. Settings and stacks stay.
- **Manage stacks** - on deploys an app, off removes its stack. App data stays.
- **Settings** - access to GitHub and Portainer.
  - **Change GitHub PAT** - needs Contents read on `therepos/docker`.
  - **Reset Portainer admin password** - shows a new password for the first admin account.
  - **Delete old copy** - the Docker volume of an older install, once its data has moved.
  - **Shortcut** - adds the `setup-portainer` command.
- **Uninstall** - removes Portainer. Stacks keep running and the data folder stays.
- **Commands** - skip the menu: `setup-portainer.sh [install|update|add <app>|uninstall]`

## App

```
Docker VM
├── docker
│   └── portainer
│       ├── /mnt/sec/apps/portainer
│       └── /mnt/sec/apps
└── /etc/portainer-setup
    ├── github.env
    └── portainer.env
GitHub
└── therepos/docker
    └── <app>-compose.yml
```

- **/mnt/sec/apps/portainer** - Portainer's settings, users and stacks.
- **/mnt/sec/apps** - the apps' data, same path inside Portainer.
- **github.env** - the GitHub token.
- **portainer.env** - the Portainer API token the menu uses.
- **therepos/docker** - `<app>-compose.yml` is one compose file per app. A `# hint:` comment shows when a value is asked.
