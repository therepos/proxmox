## Usage

Sets up Kasm Workspaces, desktops and apps in the browser, on an Ubuntu VM.

## Structure

```
Kasm Workspaces
├── Install
├── Update
├── Token watchdog
│   ├── Turn on
│   ├── Check now
│   ├── Change token
│   ├── Change alert email
│   ├── Test email
│   └── Turn off
├── Guide
└── Uninstall
```

- **Install** - opens on port 443. Shows the `admin@kasm.local` and `user@kasm.local` passwords at the end.
- **Update** - backs up the database, then installs the newest stable Kasm. Logins stay.
- **Token watchdog** - checks the RDP gateways every 10 minutes, renews an expired login and emails you when it can't.
  - **Turn on** - needs the Component Registration Token from Kasm Admin > Settings > Global.
  - **Change token** - after you make a new token in Kasm.
- **Guide** - address, logins and how to keep users' files between sessions.
- **Uninstall** - asks separately about user data and the swap file. Docker stays.
- **Commands** - skip the menu: `setup-kasm.sh [install|upgrade|uninstall|guide|watchdog]`
- **Options** - `KASM_VERSION`, `KASM_PORT` and `KASM_SWAP_GB`, set before the command.

## App

```
VM
├── docker
│   ├── kasm_proxy
│   ├── kasm_rdp_gateway
│   └── kasm_rdp_https_gateway
├── /opt/kasm
│   ├── current
│   └── backups
├── /data
│   ├── kasm-profiles
│   └── kasm-shared
├── /mnt/4GiB.swap
├── /etc/setup-kasm
│   ├── logins
│   └── watchdog.env
├── /etc/homelab
│   └── mail.env
├── /var/lib/setup-kasm
└── /etc/systemd/system
    ├── setup-kasm-watchdog.service
    └── setup-kasm-watchdog.timer
```

- **kasm_proxy** - the web page.
- **kasm_rdp_gateway, kasm_rdp_https_gateway** - the gateways the watchdog looks after.
- **/opt/kasm** - Kasm's programs and settings.
  - **backups** - the database, saved before each update.
- **kasm-profiles** - users' files kept between sessions. Turn it on per workspace, see Guide.
- **kasm-shared** - a folder every workspace can share, see Guide.
- **4GiB.swap** - the swap file.
- **logins** - the passwords from the install. Not updated when you change them in Kasm.
- **watchdog.env** - the Component Registration Token.
- **mail.env** - the alert email settings.
- **/var/lib/setup-kasm** - when the watchdog last acted.
- **setup-kasm-watchdog.timer** - runs the watchdog every 10 minutes.
