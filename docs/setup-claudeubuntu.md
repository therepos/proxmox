## Usage

Sets up (a) Claude Code with Remote Control and (b) Claude Desktop on a VM.

## Structure

```
Claude Ubuntu
├── Install
├── Status
├── Update
├── Settings
│   ├── Improve stream performance
│   ├── Improve stream quality
│   ├── Balance stream
│   └── Fix VM IP
├── Connectors
│   ├── Connect GitHub
│   └── Disconnect GitHub
├── Logs
└── Uninstall
```

- **Install** - `Install, sign-in` signs in with your Claude account, `Install, browser login` sets the password for the browser desktop, `Install, again` fixes Remote Control.
- **Desktop** - open `https://<host-ip>:8444` and accept the certificate warning.
- **Update** - updates Claude Code, Claude Desktop and Brave, which opens the sign-in links of Claude Desktop.
- **Settings** - stream quality and a fixed address: `settings [performance|balanced|quality|ip]`
  - **Improve stream performance** - for tunnels and slow links (default).
  - **Improve stream quality** - for the home network.
  - **Balance stream** - for work networks where performance looks blocky.
  - **Fix VM IP** - gives the VM a fixed address. Run it from the Proxmox console, as it cuts off SSH.
- **Connectors** - lets Claude Code read and push your repos: `connectors [github|github-off]`
- **Logs** - Remote Control, the desktop and browser connections.
- **Uninstall** - asks part by part. Files in the working folder stay.

## App

```
Ubuntu VM
├── /etc/claude-rc.conf
├── /mnt/sec/media/shared
├── /home/<user>
│   ├── .local/bin/claude
│   ├── .claude
│   ├── .kasmpasswd
│   ├── .vnc
│   │   ├── kasmvnc.yaml
│   │   ├── xstartup
│   │   └── connections.log
│   └── .config/autostart
│       ├── claude-desktop.desktop
│       └── no-blank.desktop
├── /etc/systemd/system
│   ├── claude-rc.service
│   └── claude-desktop.service
├── /etc/apt/sources.list.d
│   ├── claude-desktop.list
│   └── brave-browser-release.list
├── /etc/netplan/01-static.yaml
├── /etc/cloud/cloud.cfg.d/99-disable-network-config.cfg
├── /root/netplan-backup-<time>
└── /var/log/setup-claudeubuntu.log
```

- **claude-rc.conf** - the saved answers from Install.
- **/mnt/sec/media/shared** - the working folder.
- **.local/bin/claude** - Claude Code.
- **.claude** - Claude Code settings and sign-in.
- **.kasmpasswd** - the browser desktop password.
- **kasmvnc.yaml** - address, screen size and stream mode. Change it from the menu.
- **xstartup** - starts the XFCE desktop.
- **connections.log** - when browsers connected and left.
- **claude-desktop.desktop** - starts Claude Desktop with the desktop.
- **no-blank.desktop** - keeps the desktop awake.
- **claude-rc.service** - runs Remote Control from boot.
- **claude-desktop.service** - runs the browser desktop from boot.
- **claude-desktop.list, brave-browser-release.list** - update sources for Claude Desktop and Brave.
- **01-static.yaml** - the fixed address from Fix VM IP.
- **99-disable-network-config.cfg** - keeps the fixed address after a reboot.
- **netplan backup** - `netplan-backup-<time>` holds the network settings from before Fix VM IP.
- **setup-claudeubuntu.log** - the log of the last install or update.
