## Usage

Run `setup-portainer.sh` as root on the Docker VM, not the Proxmox host. It offers to install Docker first when
it is missing. Visit [therepos.github.io/proxmox](https://therepos.github.io/proxmox/) for the command.

1. **Actions:** add `-- <action>` to the end of the command to skip the menu: `install`, `update`,
   `add [app ...]` or `uninstall`. Without a terminal, `uninstall` needs `CONFIRM=yes`.

## Setup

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
│   ├── Webmin buttons
│   │   └── Portainer Update
│   └── Shortcut
└── Uninstall
```

1. **Install:** starts Portainer at `https://<host-ip>:9443`, then asks how to set it up. Start fresh creates
   the admin account (password at least 12 characters), asks for the GitHub token and offers apps to deploy.
   Finish in the browser leaves the setup to Portainer's own page. With data already in
   `/mnt/sec/apps/portainer`, it uses that data and asks nothing.
2. **Restore from backup:** brings `/mnt/sec/apps/portainer` back from the app data backup, starts Portainer,
   asks you to log in with the account from the backup, offers to restore each stack's app data where a
   backup exists, and redeploys every stack. With no backup it says so and shows the choices again.
3. **GitHub token:** a GitHub personal access token with Contents read on `therepos/docker` (the apps).
   Asked once, and again only when it stops working.
4. **Update:** pulls the newest Portainer image and recreates the container. Settings and stacks are kept. On
   an older install whose data is still in the Docker volume `portainer_data`, it moves the data first.
5. **Move:** stops Portainer, copies the volume into `/mnt/sec/apps/portainer`, compares item count and bytes,
   then starts Portainer on the folder. If the copy does not match or Portainer does not start, Portainer goes
   back to the volume and the folder is kept as `/mnt/sec/apps/.portainer-failed-<time>`. The volume is
   always kept.
6. **Manage stacks:** lists every app in `therepos/docker`, `[on]` when it has a stack in Portainer. A key or
   Space turns an app on or off, All and None change every app, and Enter or Done applies the changes; Back
   leaves without changing anything. Apps turned on are deployed: it asks each app's settings, Enter keeps the
   default. Values marked random get a generated password, shown once at the end and kept in Portainer under
   the stack's Environment variables. Apps turned off have their stack removed after a `[y/N]`; their data in
   `/mnt/sec/apps` stays.
7. **Change GitHub PAT:** also updates the copy Portainer uses to pull the stacks. Delete the old token on
   GitHub afterwards.
8. **Reset Portainer admin password:** stops Portainer briefly and shows a new password for the original admin
   account. Log in with it, then change it in Portainer (My account).
9. **Delete old copy:** shown once the data runs from the folder and the old volume still exists. Deletes the
   volume after a `[y/N]`.
10. **Webmin buttons:** lists the buttons for Webmin > Tools > Custom Commands, each with `[on]` or `[off]`, when
    Webmin runs on this VM. Choosing one adds it, or removes it after a `[y/N]`. Portainer Update does the same as
    Update. Update keeps the buttons current; Uninstall removes them.
11. **Shortcut:** shows `[on]` or `[off]`. On adds the command `setup-portainer` to root's `.bashrc`, which runs
    the latest version from GitHub in a new shell; actions work there too (`setup-portainer update`).
12. **Uninstall:** removes Portainer, its image, the old volume and saved secrets, after a `[y/N]`. Stacks keep
    running. The data folder is kept; delete it by hand to start fresh.

## App

```
Docker VM
├── docker
│   └── portainer
│       ├── /mnt/sec/apps/portainer
│       └── /mnt/sec/apps
├── /etc/portainer-setup
│   ├── github.env
│   └── portainer.env
└── /etc/webmin/custom
    └── 1790300001.cmd
GitHub
└── therepos/docker
    └── <app>-compose.yml
```

1. **`portainer`:** the Portainer container, at `https://<host-ip>:9443`. It restarts on its own after a reboot.
2. **`/mnt/sec/apps/portainer`:** Portainer's settings, users and stacks (its `/data`), private to root
   (mode 700). It sits with the other apps' data, so a backup of the app folders covers it.
3. **`/mnt/sec/apps`:** the apps' data folder on the VM, also visible inside Portainer at the same path.
4. **`github.env`:** the GitHub token and the repository name, in a private file (mode 600).
5. **`portainer.env`:** the Portainer API token the menu uses, in a private file (mode 600).
6. **`/etc/webmin/custom`:** the Webmin buttons, each with a fixed number so a re-run updates the same button.
7. **Older installs:** kept the data in the Docker volume `portainer_data` and backed it up to GitHub each night.
   The next run removes the nightly backup (`portainer-backup.timer` and its service, `backup.env`,
   `/var/lib/portainer-setup`, a local copy in `/usr/local/sbin/portainer-setup`); Update moves the data.
   Earlier backups stay in the backups repository.
8. **`<app>-compose.yml`:** one compose file per app, which Manage stacks deploys. Variables with a `# hint:`
   comment show that hint when asked.
