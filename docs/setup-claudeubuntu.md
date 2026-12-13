## Usage

Run `setup-claudeubuntu.sh` as root (`sudo -i` first) inside the Ubuntu VM, not the Proxmox host, from the Proxmox
console or SSH. Visit [therepos.github.io/proxmox](https://therepos.github.io/proxmox/) for the command.

1. **Actions:** add an action to the end of the command to skip the menu: `install`, `status`, `update`,
   `settings [performance|balanced|quality|ip]`, `connectors [github|github-off]`, `logs` or `uninstall`
   (for example `... date +%s))" install`). `-- install` works too.

## Setup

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

1. **Install:** sets up Claude Code with Remote Control, so the Claude app can use this VM under Code >
   Devices, and Claude Desktop on a small desktop that any browser can open. It asks for the user Claude runs
   as (not root), the working folder (`/mnt/sec/media/shared`, which must already exist) and the name shown in
   the Claude app.
2. **Install, sign-in:** open the link it shows on your phone or laptop, sign in with your Claude account and
   paste the code back. Then Remote Control starts once in the window: answer `y` to trust the folder and to
   enable Remote Control, and press Ctrl+C when it shows Connected.
3. **Install, browser login:** sets the password for the browser desktop (at least 6 characters). The user
   name is the Linux user.
4. **Install, again:** keeps the existing sign-in unless you choose to set it up again. That is also the usual
   fix when Remote Control stops connecting.
5. **Desktop:** open `https://<host-ip>:8444` with the VM's address and accept the certificate warning. If the
   desktop asks for a new keyring password, leave it blank. In the app, add the working folder to a project.
   For access from outside, point a Cloudflare tunnel at the same address with No TLS Verify, behind
   Cloudflare Access.
6. **Update:** updates Claude Code, Claude Desktop and Firefox, and restarts Remote Control. Restart the app
   to use the new Claude Desktop.
7. **Stream modes:** Improve stream performance (the default) suits tunnels, office proxies and slow links:
   30 frames a second, and the browser's settings panel is ignored. Improve stream quality suits the home
   network or a fast link: KasmVNC's own settings, and the panel works. Balance stream suits work networks
   where Performance looks blocky: sharper picture and scrolling. Reload the desktop page after a change.
8. **Fix VM IP:** gives the VM a fixed address, so tunnel routes keep working after a reboot. Run it from the
   Proxmox console, as the change cuts off SSH. Pick a high address (`.200` to `.250`). Ping it from another
   device and press Enter to keep it; without Enter it goes back to the old settings after 120 seconds.
9. **Connect GitHub:** signs the Claude user in to GitHub with a link and a one-time code, so Claude Code here
   can read and push your repos. Disconnect GitHub signs it out and leaves the GitHub tool installed.
10. **Logs:** the latest lines of Remote Control and the desktop, and when browsers connected and left.
11. **Uninstall:** asks step by step: Claude Desktop, then KasmVNC and the desktop, then the Remote Control
    service, then Claude Code and its sign-in. Files in the working folder are never deleted.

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
│   └── mozilla.list
├── /etc/netplan/01-static.yaml
├── /etc/cloud/cloud.cfg.d/99-disable-network-config.cfg
├── /root/netplan-backup-<time>
└── /var/log/setup-claudeubuntu.log
```

1. **`/etc/claude-rc.conf`:** the saved answers: user, working folder, name in the Claude app and stream mode.
   Status, Update and Settings read it.
2. **`/mnt/sec/media/shared`:** the working folder. Claude Code works only inside it, and the Claude app can
   add it to a project.
3. **`.local/bin/claude`:** Claude Code, installed for the Claude user.
4. **`.claude`:** Claude Code's settings and your Claude sign-in. Uninstall removes it only when you choose to
   remove Claude Code.
5. **`.kasmpasswd`:** the browser desktop password, in a private file (mode 600).
6. **`kasmvnc.yaml`:** the desktop's address, screen size and stream mode. Install and Settings rewrite it, so
   change it from the menu.
7. **`xstartup`:** starts the XFCE desktop.
8. **`connections.log`:** when browsers connected to the desktop and left, kept across restarts (last 500
   lines). Safe to delete.
9. **`claude-desktop.desktop`:** starts Claude Desktop when the desktop starts.
10. **`no-blank.desktop`:** turns off screen blanking, so the desktop stays awake. Install also turns off sleep
    and suspend for the VM.
11. **`claude-rc.service`:** runs Remote Control in the background from boot and restarts it when it quits. To
    watch it live, run `sudo -u <user> tmux attach -t claude`; leave with Ctrl+B then D, never Ctrl+C.
12. **`claude-desktop.service`:** runs the browser desktop (KasmVNC) on port 8444 from boot.
13. **`claude-desktop.list`:** the source for Claude Desktop updates.
14. **`mozilla.list`:** the source for Firefox, which opens the links in the app. It replaces Ubuntu's snap
    Firefox, which cannot start in this desktop.
15. **`01-static.yaml`:** the fixed address from Fix VM IP.
16. **`99-disable-network-config.cfg`:** stops cloud-init from replacing the fixed address at boot.
17. **`netplan-backup-<time>`:** the network settings from before Fix VM IP. Safe to delete once the new address
    works.
18. **`setup-claudeubuntu.log`:** the output of the slow install steps. Safe to delete.
