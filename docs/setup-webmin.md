## Usage

Run `setup-webmin.sh` as root on the Proxmox host or in a VM. Visit [therepos.github.io/proxmox](https://therepos.github.io/proxmox/) for the command.

## Setup

```
Webmin
├── Install
├── Status
├── Custom Commands
│   ├── Report System
│   ├── Report GPU
│   ├── Report Network
│   ├── Report Storage
│   ├── Disk Cleanup
│   ├── Update Portainer
│   ├── Update Hermes
│   ├── Update ClaudeUbuntu
│   ├── llama.cpp Pause
│   ├── llama.cpp Resume
│   ├── USB Attach
│   ├── USB Detach
│   ├── All on
│   └── All off
├── Guide
└── Settings
    └── Shortcut
```

1. **Install:** installs Webmin from Webmin's own package source, or repairs and starts an existing install.
   When `/tmp` is kept in memory (the default on Proxmox 9), it moves Webmin's temporary files to disk, so
   Webmin stops warning about it. Then open `https://<host-ip>:10000` and log in as root.
2. **Custom Commands:** one-click commands in Webmin > Tools > Custom Commands. None are added until you choose
   them here. Each one is on or off: choosing it adds it, or removes it after asking. If you already made a
   command with the same name by hand, it asks whether to replace yours. Install keeps the commands that are on
   up to date for this machine. Portainer, Hermes, Claude and llama.cpp commands are listed only where that app is
   installed, Hermes and USB commands only on the Proxmox host.
   The Report commands save their output in `/mnt/sec/media/shared`, or `/root` where that folder is missing.
3. **Report System:** runs the latest system report (`report-pve.sh`). On the host it covers the host and
   every guest; in a VM, only that VM. It saves `report-<machine name>.txt` in `/mnt/sec/media/shared`.
4. **Report GPU:** runs the latest GPU checks (`webmin-gpu.sh`): temperature, power, use over five seconds,
   memory and clock slowdown per card, the programs using it, then what to fix. On the host, when the card is
   passed through to a VM, it names that VM, whose own Webmin shows it. It saves `report-gpu-<machine name>.txt`.
5. **Report Network:** lists the devices on your home network and this machine's address. Adding it installs
   arp-scan, which it uses. It saves `report-network-<machine name>.txt`.
6. **Report Storage:** runs the latest disk checks (`webmin-disk.sh`): the largest folders on the system disk,
   the largest Docker images (in use or unused) and the size of each folder in `/mnt/sec/media`, then how full
   the disk is, what Disk Cleanup would free and what to fix. It saves `report-storage-<machine name>.txt`.
7. **Disk Cleanup:** frees space that is safe to free: Docker images no container uses, Docker build cache, system
   logs over 200 MB, crash dumps and the package cache, then says how much it freed. Docker volumes and the
   images of apps you have (running or stopped) are kept; to free more, remove an app you no longer use.
8. **Update Portainer:** pulls the latest Portainer image and recreates its container, keeping its data. Where
   Portainer has been removed since, it says so.
9. **Update Hermes:** runs the latest `setup-hermes.sh update`: pulls the latest Hermes image and refreshes its
   tools, keeping its data. Where Hermes has been removed since, it says so.
10. **Update ClaudeUbuntu:** runs the latest `setup-claudeubuntu.sh update`: updates Claude Code, Claude Desktop
    and Firefox, and restarts Remote Control. Where Claude has been removed since, it says so.
11. **llama.cpp Pause:** stops the local model server, which frees the GPU. Resume or a reboot loads it again.
12. **llama.cpp Resume:** starts the model server and waits until the model answers. Where the model server has
    been removed since, the llama.cpp commands say so.
13. **USB Attach:** pick a USB drive plugged into the server and a VM; the drive moves to that VM (from another
    VM too), so only that VM sees it. Unplugged and plugged in again, it goes back to the same VM, which mounts it
    as a new disk. Runs the latest `webmin-usb.sh`.
14. **USB Detach:** pick a drive; it goes back to the host.
15. **All on:** adds every command listed that is off.
16. **All off:** removes the commands added here, then asks separately about commands you made by hand in
    Webmin.
17. **Guide:** the address and login, the settings for using Webmin behind a domain or a proxy, and how to
    remove Webmin (`apt-get purge webmin`).
18. **Shortcut:** adds the command `setup-webmin` to the root shell, which runs the latest version of this
    menu.

## App

```
proxmox
├── /etc/webmin
│   ├── config
│   ├── miniserv.conf
│   └── custom
│       ├── 1790200001.cmd
│       ├── 1790200002.cmd
│       ├── 1790200003.cmd
│       ├── 1790200004.cmd
│       ├── 1790200007.cmd
│       ├── 1790300001.cmd
│       ├── 1790200008.cmd
│       ├── 1790200009.cmd
│       ├── 1790100001.cmd
│       ├── 1790100002.cmd
│       ├── 1790200005.cmd
│       └── 1790200006.cmd
├── /var/tmp/.webmin
└── /root/.bashrc
```

1. **`/etc/webmin`:** Webmin's settings. In a VM the paths are the same.
2. **`config`:** Webmin's main settings, including where it keeps temporary files.
3. **`miniserv.conf`:** Webmin's web server settings, including its port (10000 by default).
4. **`custom`:** the commands from Custom Commands, one private file (mode 600) each, holding the command and
   its title: `1790200003.cmd` Report System, `1790200001.cmd` Report GPU, `1790200002.cmd` Report Network,
   `1790200004.cmd` Report Storage, `1790200007.cmd` Disk Cleanup, `1790300001.cmd` Update Portainer,
   `1790200008.cmd` Update Hermes, `1790200009.cmd` Update ClaudeUbuntu, `1790100001.cmd` llama.cpp Pause and
   `1790100002.cmd` llama.cpp Resume,
   `1790200005.cmd` USB Attach and `1790200006.cmd` USB Detach (with their drive and VM lists). Install rewrites
   them, so changes made by hand do not last.
   Commands you make yourself in Webmin are kept here too.
5. **`/var/tmp/.webmin`:** Webmin's temporary files, used only when `/tmp` is kept in memory.
6. **`.bashrc`:** the Shortcut line, `setup-webmin`.
