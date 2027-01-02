## Usage

Sets up GitLab with a CI runner, a container registry and Pages on the Docker VM.

## Structure

```
GitLab
├── Install
├── Status
├── Guide
├── Upgrade
├── Admin account
│   ├── Change email
│   └── Reset password
├── Uninstall
└── Settings
    ├── Domain
    │   ├── Change domain
    │   ├── Remove domain
    │   └── Cloudflare settings
    └── Shortcut
```

- **Install** - one screen: change a setting on its row, then choose Install. Reserve the VM's address in your router first. Run it again to repair.
- **Guide** - addresses, the `root` login and its first password.
- **Upgrade** - moves to the next safe version, so the newest can take several upgrades a day apart. Offline about 10 minutes.
- **Admin account** - the admin is `root`. Changes its email or sets a new random password.
- **Uninstall** - removes the containers. Data stays unless you type `DELETE`.
- **Settings** - access from outside your home.
  - **Domain** - https names for the web and Pages through a Cloudflare Tunnel. SSH, registry and runner stay local.
    - **Cloudflare settings** - the two public hostnames to add to the tunnel.
  - **Shortcut** - adds the `setup-gitlab` command.
- **Commands** - skip the menu: `setup-gitlab.sh [install|status|upgrade]`

## App

```
VM
├── /mnt/sec/apps/gitlab
│   ├── compose
│   │   └── docker-compose.yml
│   ├── config
│   │   ├── gitlab.rb
│   │   ├── gitlab-secrets.json
│   │   └── initial_root_password
│   ├── data
│   ├── logs
│   ├── runner
│   │   └── config
│   │       └── config.toml
│   └── backups
├── /etc/docker/daemon.json
└── docker
    ├── gitlab
    └── gitlab-runner
```

- **/mnt/sec/apps/gitlab** - all of GitLab's data. `GITLAB_DATA_DIR` changes it, `GITLAB_HOST` the address.
  - **docker-compose.yml** - version, addresses and ports. Change it from the menu.
  - **config** - GitLab's own settings.
    - **gitlab-secrets.json** - the keys that protect the data. Keep them together.
    - **initial_root_password** - the first `root` password, valid for 24 hours.
  - **data** - repositories, users, registry images and Pages sites.
  - **config.toml** - the runner's registration.
  - **backups** - settings and secrets saved before each upgrade.
- **daemon.json** - lets Docker use the registry over plain http.
- **gitlab** - ports 3028 (web), 2224 (SSH), 5050 (registry) and 8090 (Pages).
- **gitlab-runner** - runs each pipeline job in its own container.
