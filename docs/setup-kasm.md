## Usage

Run `setup-kasm.sh` as root on the Ubuntu VM that will run Kasm. Visit [therepos.github.io/proxmox](https://therepos.github.io/proxmox/) for the command.

1. **Commands:** `setup-kasm.sh install`, `upgrade`, `uninstall` and `guide` run that step without the menu;
   `watchdog` runs one token check. `install` and `upgrade` both update Kasm when it is already installed.
   With no terminal, it installs or updates without asking.
2. **Settings:** `KASM_VERSION` pins a version (default: the newest stable one), `KASM_PORT` sets the web port
   (default: 443), `KASM_SWAP_GB` the swap size (default: 4) and `KASM_REGISTRATION_TOKEN` turns the token
   watchdog on during the install.
3. **Uninstall settings:** `REMOVE_DATA=true` and `REMOVE_SWAP=true` also delete the user data and the swap
   file; `FORCE=true` skips the questions.

## Setup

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

1. **Install:** updates the system packages, adds the QEMU guest agent and a 4 GB swap file, then installs the
   newest stable Kasm with its web page on port 443. The admin (`admin@kasm.local`) and the user
   (`user@kasm.local`) each get a random password, saved in `/etc/setup-kasm/logins` and shown once at the
   end. When the output goes to a log instead of a screen, the passwords are left out of it.
   The account that ran `sudo` can use Docker without `sudo` after its next login.
2. **Update:** backs up Kasm's database, then updates to the newest stable version. Your logins and passwords
   stay the same.
   Nothing happens when Kasm is already on the newest version.
3. **Token watchdog:** Kasm's RDP gateways renew their own login token; when that fails, RDP stops working.
   Every 10 minutes the watchdog checks the gateways and gives an expired one your saved Component
   Registration Token (Kasm Admin > Settings > Global, under Authentication), so it signs in again. It emails
   you only when it cannot fix it, at most once a day per gateway.
   Turn on asks for the token and offers to set up the alert email. Use Change token after you make a new
   token in Kasm. Turn off stops the checks and keeps the token.
4. **Guide:** the web address, the logins with the passwords set at install (or that a password was changed
   in Kasm since), and how to keep users' files between sessions (persistent profiles and a shared folder),
   set per workspace in Admin > Workspaces. An older install still on the password `password` is flagged.
5. **Uninstall:** asks first, then removes every Kasm container, image, network and volume, `/opt/kasm` and the
   token watchdog and the saved passwords. It asks separately before it deletes the user data in `/data` and the swap file. Docker and
   the alert email settings stay.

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

1. **`docker`:** Kasm runs as a set of `kasm_*` containers. `kasm_proxy` serves the web page; the two RDP
   gateways are the ones the token watchdog looks after.
2. **`/opt/kasm`:** Kasm's programs and settings. Uninstall deletes it.
3. **`current`:** the installed version of Kasm.
4. **`backups`:** the database backup made before each update, `kasm_db_backup_pre_<version>.tar`.
5. **`kasm-profiles`:** users' files kept between sessions, once a workspace's Persistent Profile Path points
   here (see Guide). Kasm makes a folder per workspace and user.
6. **`kasm-shared`:** a folder every workspace can share, shown inside them as `/home/kasm-user/shared` once you
   add it to a workspace (see Guide).
7. **`/mnt/4GiB.swap`:** the swap file made at install, switched on at every boot. Its name follows the swap
   size.
8. **`logins`:** the admin and user passwords set at install, in a private file (mode 600). Changing a
   password in Kasm does not change this file. Uninstall deletes it.
9. **`watchdog.env`:** the Component Registration Token, in a private file (mode 600). Uninstall deletes it.
10. **`mail.env`:** the alert email settings, including the mail password, in a private file (mode 600). Other
    tools on this machine can use the same file for their alerts. Uninstall keeps it.
11. **`/var/lib/setup-kasm`:** the watchdog's notes on when it last gave a gateway the token or sent an email.
12. **`setup-kasm-watchdog.timer`:** runs the watchdog every 10 minutes, and 5 minutes after boot. Each run
    downloads the latest version of this script from GitHub. Its log: `journalctl -u setup-kasm-watchdog`.
