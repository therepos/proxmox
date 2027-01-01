## Usage

Sets up Claude Desktop, opened in a browser, and Claude Code on a VM.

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
│   ├── KasmVNC
│   └── Fix VM IP
├── Connectors
│   ├── Connect GitHub
│   └── Disconnect GitHub
├── Logs
└── Uninstall
```

- **Install** - `Install, browser login` sets the password for the browser desktop.
- **Desktop** - one desktop at two addresses: port 8445 is Selkies, smooth over a tunnel, and port 8444 is KasmVNC, the fallback.
- **Remote Control** - turned on in the Claude app: Settings > Code > Remote Control, then Add folder. Works while the app is open.
- **Update** - updates Claude Code, Claude Desktop, Selkies and Brave, which opens the sign-in links of Claude Desktop.
- **Settings** - stream quality, who makes the screen and a fixed address: `settings [performance|balanced|quality|kasmvnc-on|kasmvnc-off|ip]`
  - **Improve stream performance** - for tunnels and slow links (default).
  - **Improve stream quality** - for the home network.
  - **Balance stream** - for work networks where performance looks blocky.
  - **KasmVNC** - off, Selkies runs the desktop alone on port 8445 and the three stream modes go; on brings both addresses back. It restarts the desktop.
  - **Fix VM IP** - gives the VM a fixed address. Run it from the Proxmox console, as it cuts off SSH.
- **Connectors** - lets Claude Code read and push your repos: `connectors [github|github-off]`
- **Logs** - the desktop and browser connections.
- **Uninstall** - asks part by part. Files in the working folder stay.

## App

```
Ubuntu VM
├── /etc/claude-rc.conf
├── /etc/claude-desktop
│   └── selkies.pw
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
│   ├── claude-desktop.service
│   └── claude-selkies.service
├── /etc/apt/sources.list.d
│   ├── claude-desktop.list
│   └── brave-browser-release.list
├── /etc/netplan/01-static.yaml
├── /etc/cloud/cloud.cfg.d/99-disable-network-config.cfg
├── /root/netplan-backup-<time>
└── /var/log/setup-claudeubuntu.log
```

- **claude-rc.conf** - the saved answers from Install.
- **selkies.pw** - the browser desktop password, as Selkies reads it.
- **/mnt/sec/media/shared** - the working folder.
- **.local/bin/claude** - Claude Code.
- **.claude** - Claude Code settings and its sign-in for the terminal, separate from the app's.
- **.kasmpasswd** - the browser desktop password.
- **kasmvnc.yaml** - address, screen size and stream mode. Change it from the menu.
- **xstartup** - starts the XFCE desktop.
- **connections.log** - when browsers connected and left.
- **claude-desktop.desktop** - starts Claude Desktop with the desktop.
- **no-blank.desktop** - keeps the desktop awake.
- **claude-desktop.service** - runs the browser desktop from boot.
- **claude-selkies.service** - shows that desktop through Selkies while KasmVNC is on; off, the desktop service is Selkies itself.
- **claude-desktop.list, brave-browser-release.list** - update sources for Claude Desktop and Brave.
- **01-static.yaml** - the fixed address from Fix VM IP.
- **99-disable-network-config.cfg** - keeps the fixed address after a reboot.
- **netplan backup** - `netplan-backup-<time>` holds the network settings from before Fix VM IP.
- **setup-claudeubuntu.log** - the log of the last install or update.
