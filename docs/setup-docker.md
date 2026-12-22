## Usage

Sets up Docker with a restart watchdog on the Docker VM.

## Structure

```
Docker
├── install
├── watchdog
└── watchdog-off
```

- **install** - installs Docker and Docker Compose and turns on the watchdog. Runs when no action is given.
- **watchdog** - checks every container once and emails you when one restarts 10 or more times in an hour.
- **watchdog-off** - turns the watchdog off. Docker stays.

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

- **docker** - the Docker service, started at every boot.
- **docker.list, docker.gpg** - the Docker update source and its key.
- **setup-docker-watchdog.timer** - runs the watchdog every 10 minutes.
- **/var/lib/setup-docker** - the watchdog's restart counts. Safe to delete.
- **mail.env** - the alert email settings. Without them the watchdog only writes to its log.
- **log** - `dockerhost-install-<date>.log` is the install log. Safe to delete.
