## Usage

Run `setup-webmin.sh` as root on the Proxmox host or in a VM. Visit [therepos.github.io/proxmox](https://therepos.github.io/proxmox/) for the command.

## Setup

```
Webmin
├── Install
├── Status
├── Custom Commands
│   ├── GPU Status
│   ├── IP Status
│   ├── PVE Report
│   ├── Storage Status
│   ├── Portainer Update
│   ├── Local LLM Pause
│   ├── Local LLM Resume
│   ├── Local LLM Status
│   ├── Local LLM Update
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
   up to date for this machine. Portainer and Local LLM commands are listed only where that app is installed.
3. **GPU Status:** runs the latest GPU checks (`webmin-gpu.sh`): temperature, power, use over five seconds,
   memory and clock slowdown per card, the programs using it, then what to fix. On the host, when the card is
   passed through to a VM, it names that VM, whose own Webmin shows it.
4. **IP Status:** lists the devices on your home network and this machine's address. Adding it installs
   arp-scan, which it uses.
5. **PVE Report:** runs the latest system report (`report-pve.sh`). On the host it covers the host and
   every guest; in a VM, only that VM. It saves `report-<machine name>.txt` in `/mnt/sec/media/shared`.
6. **Storage Status:** the size of each folder in `/mnt/sec/media`.
7. **Portainer Update:** pulls the latest Portainer image and recreates its container, keeping its data. Where
   Portainer has been removed since, it says so.
8. **Local LLM Pause:** stops the local model server, which frees the GPU. Resume or a reboot loads it again.
9. **Local LLM Resume:** starts the model server and waits until the model answers.
10. **Local LLM Status:** whether the model server runs, and what uses the GPU.
11. **Local LLM Update:** installs the newest llama.cpp, keeping the model and settings, then tests it. Where the
    model server has been removed since, the Local LLM commands say so.
12. **All on:** adds every command listed that is off.
13. **All off:** removes the commands added here, then asks separately about commands you made by hand in
    Webmin.
14. **Guide:** the address and login, the settings for using Webmin behind a domain or a proxy, and how to
    remove Webmin (`apt-get purge webmin`).
15. **Shortcut:** adds the command `setup-webmin` to the root shell, which runs the latest version of this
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
│       ├── 1790300001.cmd
│       └── 1790100001.cmd ... 1790100004.cmd
├── /var/tmp/.webmin
└── /root/.bashrc
```

1. **`/etc/webmin`:** Webmin's settings. In a VM the paths are the same.
2. **`config`:** Webmin's main settings, including where it keeps temporary files.
3. **`miniserv.conf`:** Webmin's web server settings, including its port (10000 by default).
4. **`custom`:** the commands from Custom Commands, one private file (mode 600) each, holding the command and
   its title: `1790200001.cmd` GPU Status, `1790200002.cmd` IP Status, `1790200003.cmd` PVE Report,
   `1790200004.cmd` Storage Status, `1790300001.cmd` Portainer Update and `1790100001.cmd` to `1790100004.cmd`
   Local LLM Pause, Resume, Status and Update. Install rewrites them, so changes made by hand do not last.
   Commands you make yourself in Webmin are kept here too.
5. **`/var/tmp/.webmin`:** Webmin's temporary files, used only when `/tmp` is kept in memory.
6. **`.bashrc`:** the Shortcut line, `setup-webmin`.
