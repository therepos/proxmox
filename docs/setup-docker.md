## Usage

Run `setup-docker.sh` as root on the Docker VM (Debian or Ubuntu). Visit
[therepos.github.io/proxmox](https://therepos.github.io/proxmox/) for the command.

## Setup

```
Docker
├── install
├── watchdog
└── watchdog-off
```

- **No menu** - the script does its work straight away. The lines above are the actions; add one at the end
  of the command. Without one, it runs `install`.
- **install** - installs Docker and Docker Compose from Docker's own package source, then turns on the
  restart watchdog. When Docker is already installed, only the watchdog is set up.
- **watchdog** - checks every container once. The watchdog timer runs this every 10 minutes for you.
- **Restart watchdog** - when a container restarts 10 or more times in an hour (for example a database that
  cannot start), it emails you with the container's last log lines, at most once a day per container.
  Without alert email settings on this machine, it only writes a warning to its log.
- **watchdog-off** - turns the restart watchdog off and deletes its saved counts. Docker stays installed.

## App

```
VM
├── docker
├── /etc/apt/sources.list.d/docker.list
├── /etc/apt/keyrings/docker.gpg
├── /etc/systemd/system
│   ├── setup-docker-watchdog.timer
│   └── setup-docker-watchdog.service
├── /var/lib/setup-docker
├── /etc/homelab/mail.env
└── /var/log/dockerhost-install-<date>.log
```

- **docker** - the Docker service, started now and at every boot.
- **docker.list / docker.gpg** - where the system gets Docker updates from, and the key that proves they
  come from Docker. Normal system updates keep Docker up to date.
- **setup-docker-watchdog.timer** - runs the restart check every 10 minutes. Each run downloads the newest
  version of the script from GitHub.
- **/var/lib/setup-docker** - the watchdog's restart counts and when it last emailed. Safe to delete.
- **mail.env** - the alert email settings the watchdog sends with. This script only reads it; it is
  written when you set up alert email in another installer.
- **`dockerhost-install-<date>.log`** - the log of an install run. Safe to delete.
