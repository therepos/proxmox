## Usage

Run `setup-portainer.sh` as root on the Docker VM, not the Proxmox host. It offers to install Docker first when
it is missing. Visit [therepos.github.io/proxmox](https://therepos.github.io/proxmox/) for the command.

1. **Actions:** add `-- <action>` to the end of the command to skip the menu: `install`, `update`, `backup`,
   `add [app ...]` or `uninstall`. Without a terminal, `uninstall` needs `CONFIRM=yes`.

## Setup

```
Portainer
├── Install
│   ├── Restore from backup
│   │   ├── Settings only
│   │   └── Settings and app data
│   ├── Start fresh
│   └── Finish in the browser
├── Update
├── Backup
│   ├── Back up now
│   ├── Nightly backup
│   └── View log
├── Restore
│   ├── Settings only
│   └── Settings and app data
├── Add stack(s)
├── Settings
│   ├── Change GitHub PAT
│   ├── Change backup password
│   ├── Change backup time
│   ├── Reset Portainer admin password
│   ├── Change alert email
│   └── Shortcut
└── Uninstall
```

1. **Install:** starts Portainer at `https://<host-ip>:9443`, then asks how to set it up. Start fresh creates
   the admin account (password at least 12 characters), asks for the GitHub token, offers apps to deploy and
   offers the nightly backup. Finish in the browser leaves the setup to Portainer's own page.
2. **GitHub token:** a GitHub personal access token with Contents read and write on `therepos/docker` (the
   apps) and `therepos/backups` (the backups). Asked once, and again only when it stops working.
3. **Update:** pulls the newest Portainer image and recreates the container. Settings and stacks are kept.
4. **Backup:** Back up now saves Portainer's settings, users and stacks to GitHub, encrypted with your backup
   password. App data is not in this backup.
5. **Nightly backup:** shows `[on]` or `[off]`; choosing it flips it, and turning it off asks `[y/N]` first.
   Turning it on asks for what is still missing (backup password, alert email) and runs a test backup first.
   It runs at 02:15 by default, skips a night when nothing changed, emails when it fails and once a week when
   it works. View log shows the last 20 nightly results.
6. **Restore:** replaces Portainer's settings and stacks with the latest backup, after a `[y/N]`. With the
   nightly backup on, it saves the current state first. It asks for the backup password, redeploys every stack
   and offers the nightly backup. Then log in with the Portainer account from the backup.
7. **Settings only:** stacks redeploy and apps start with empty data.
8. **Settings and app data:** also restores each app's data from its separate app data backup, where one
   exists. Apps without one start fresh.
9. **Add stack(s):** lists the apps in `therepos/docker` that are not deployed yet. Pick by number, a range
   (`2-4`) or `all`. It asks each app's settings, Enter keeps the default. Values marked random get a
   generated password, shown once at the end and kept in Portainer under the stack's Environment variables.
10. **Change GitHub PAT:** also updates the copy Portainer uses to pull the stacks. Delete the old token on
    GitHub afterwards.
11. **Change backup password:** makes a new backup at once. Older backups still need the old password.
12. **Change backup time:** a 24-hour time in the VM's time zone.
13. **Reset Portainer admin password:** stops Portainer briefly and shows a new password for the original admin
    account. Log in with it, then change it in Portainer (My account).
14. **Change alert email:** the email account that sends backup alerts, and where they go. Sends a test email.
15. **Shortcut:** shows `[on]` or `[off]`. On adds the command `setup-portainer` to root's `.bashrc`, which runs
    the latest version from GitHub in a new shell; actions work there too (`setup-portainer update`).
16. **Uninstall:** removes Portainer, its settings volume, image, nightly backup and saved secrets, after a
    `[y/N]`. Stacks keep running. Backups on GitHub and the alert email settings are kept.

## App

```
Docker VM
├── docker
│   └── portainer
│       ├── portainer_data
│       └── /mnt/sec/apps
├── /etc/portainer-setup
│   ├── github.env
│   ├── portainer.env
│   └── backup.env
├── /etc/homelab/mail.env
├── /var/lib/portainer-setup
└── /etc/systemd/system
    ├── portainer-backup.service
    └── portainer-backup.timer
GitHub
├── therepos/docker
│   └── <app>-compose.yml
└── therepos/backups
    └── portainer
        ├── portainer-backup.tar.gz
        └── portainer-backup.json
```

1. **`portainer`:** the Portainer container, at `https://<host-ip>:9443`. It restarts on its own after a reboot.
2. **`portainer_data`:** the Docker volume that holds Portainer's settings, users and stacks. Restore and
   Uninstall delete it.
3. **`/mnt/sec/apps`:** the apps' data folder on the VM, also visible inside Portainer at the same path.
4. **`github.env`:** the GitHub token and the two repository names, in a private file (mode 600).
5. **`portainer.env`:** the Portainer API token the menu and the nightly backup use, in a private file
   (mode 600).
6. **`backup.env`:** the backup password and the nightly backup time, in a private file (mode 600).
7. **`mail.env`:** the alert email settings, including the email password, in a private file (mode 600).
   Uninstall keeps it.
8. **`/var/lib/portainer-setup`:** when the last backup ran and how it went. Safe to delete.
9. **`portainer-backup.timer`:** starts `portainer-backup.service` each night at the backup time, which
   downloads the latest version of this script from GitHub and runs the backup. A failed download fails that
   night's run. Turning the nightly backup off removes both.
10. **Older installs:** kept a local copy of the script in `/usr/local/sbin/portainer-setup` for the nightly
    backup. The next run removes it and points the service at GitHub.
11. **`<app>-compose.yml`:** one compose file per app, which Add stack(s) deploys. Variables with a `# hint:`
    comment show that hint when asked.
12. **`portainer-backup.tar.gz`:** the latest backup, encrypted with your backup password. Each backup
    replaces it, and git keeps the older ones. A backup over 20 MB is stored as `.part01`, `.part02` and so on;
    one over 25 MB is not uploaded.
13. **`portainer-backup.json`:** when the backup was made, the Portainer version and a checksum. No secrets.
