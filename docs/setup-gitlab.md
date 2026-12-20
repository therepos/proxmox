## Usage

Run `setup-gitlab.sh` as root on the Docker VM, not the Proxmox host. Visit [therepos.github.io/proxmox](https://therepos.github.io/proxmox/) for the command.

1. **Commands:** `setup-gitlab.sh install`, `status` and `upgrade` run that step without the menu.
2. **Settings:** `GITLAB_HOST` sets the address (default: this VM's home-network address) and `GITLAB_DATA_DIR`
   the data folder (default: `/mnt/sec/apps/gitlab`).

## Setup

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
    │   ├── Set domain
    │   ├── Change domain
    │   ├── Remove domain
    │   └── Cloudflare settings
    └── Shortcut
```

1. **Install:** sets up GitLab with a ready CI runner, a Container Registry and Pages. It offers to install
   Docker first when it is missing, warns when the VM has less than 4 GB of memory or `/mnt/sec` is not
   mounted, and stops when another app uses one of its ports. It shows the address, data folder and version
   with one `Use these? [Y/n]` (`n` lists them to change one at a time). The address is built into GitLab's
   links, so reserve it for this VM in your
   router.
   Docker restarts once during the install, and other apps on this VM restart with it. The download is about
   1.5 GB and the first start takes 5 to 10 minutes.
   On an existing install, Install repairs it: starts GitLab and registers the CI runner if it is missing.
2. **Guide:** the address, the `root` login and its first password (valid for 24 hours), the Git (SSH) address,
   the registry login and the Pages address.
3. **Upgrade:** moves to the next safe version. GitLab must pass through certain releases on the way up, so
   reaching the newest one can take several upgrades, a day apart. It waits when GitLab is still finishing the
   last upgrade, saves the settings and secrets first, and keeps the old version when the download fails.
   GitLab is offline for about 10 minutes.
4. **Admin account:** the admin user is `root`. Reset password sets a new random password and shows it once.
5. **Uninstall:** removes GitLab's containers. The data is kept unless you type `DELETE`; Install with the same
   data folder brings GitLab back.
6. **Domain:** for a domain managed by Cloudflare, with a Cloudflare Tunnel. Set domain moves the web and Pages
   addresses to https names (`gitlab.<domain>` and `pages.<domain>`, which you can change) and restarts
   GitLab. Git (SSH), the registry and the CI runner stay on the home-network address.
   Cloudflare settings shows the two Public hostnames to add to your tunnel. Remove domain puts GitLab back
   on your home network only.
7. **Shortcut:** adds a `setup-gitlab` command that runs the latest version of this script from GitHub.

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

1. **`/mnt/sec/apps/gitlab`:** the folder that holds all of GitLab's data. Your app backups include it because
   it sits under `/mnt/sec/apps`.
2. **`docker-compose.yml`:** all of this install's settings: the GitLab version, its addresses and ports. Every
   change in the menu rewrites it, so don't edit it by hand. Uninstall deletes it.
3. **`config`:** GitLab's own settings folder (`/etc/gitlab` inside the container).
4. **`gitlab-secrets.json`:** the keys GitLab uses to protect what it stores. Keep it with the data.
5. **`initial_root_password`:** the first password for `root`, written by GitLab. It stops working after 24
   hours.
6. **`data`:** repositories, users, registry images, Pages sites and everything else GitLab stores.
7. **`logs`:** GitLab's log files.
8. **`config.toml`:** the CI runner's registration with GitLab.
9. **`backups`:** a `pre-upgrade-<time>` folder for each upgrade, with copies of the settings and secrets.
   Root only (mode 700).
10. **`/etc/docker/daemon.json`:** tells Docker on this VM to trust GitLab's registry (`<host-ip>:5050`), which
    uses plain http on your home network.
11. **`gitlab`:** GitLab itself, on ports 3028 (web), 2224 (Git over SSH), 5050 (registry) and 8090 (Pages).
    Pages puts every site under one address, `<pages address>/<user>/<project>`, so no wildcard DNS is needed.
12. **`gitlab-runner`:** runs pipelines, each job in its own container on this VM. Jobs can build Docker images.
