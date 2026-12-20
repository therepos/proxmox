## Usage

Run `setup-webmin.sh` as root on the Proxmox host or in a VM. Visit [therepos.github.io/proxmox](https://therepos.github.io/proxmox/) for the command.

## Setup

```
Webmin
├── Install
├── Status
├── Buttons
│   ├── GPU Status
│   ├── IP Status
│   ├── Sysinfo
│   ├── Storage Status
│   ├── Portainer Update
│   ├── All on
│   └── All off
├── Guide
└── Settings
    └── Shortcut
```

1. **Install:** installs Webmin from Webmin's own package source, or repairs and starts an existing install.
   When `/tmp` is kept in memory (the default on Proxmox 9), it moves Webmin's temporary files to disk, so
   Webmin stops warning about it. Then open `https://<host-ip>:10000` and log in as root.
2. **Buttons:** one-click commands in Webmin > Tools > Custom Commands. None are added until you choose them
   here. Each one is on or off: choosing it adds it, or removes it after asking. If you already made a button
   with the same name by hand, it asks whether to replace yours. Install keeps the buttons that are on up to
   date for this machine.
3. **GPU Status:** five seconds of NVIDIA card use. On the host, when the card is passed through to a VM, it
   names that VM, whose own Webmin shows it.
4. **IP Status:** lists the devices on your home network and this machine's address. Adding it installs
   arp-scan, which it uses.
5. **Sysinfo:** runs the latest system report (`report-pve.sh`). On the host it covers the host and
   every guest; in a VM, only that VM.
6. **Storage Status:** the size of each folder in `/mnt/sec/media`.
7. **Portainer Update:** pulls the latest Portainer image and recreates its container, keeping its data. Where
   Portainer is not installed, it says so.
8. **All on:** adds every button that is off.
9. **All off:** removes the buttons added here, then asks separately about buttons you made by hand in
   Webmin.
10. **Guide:** the address and login, the settings for using Webmin behind a domain or a proxy, and how to
    remove Webmin (`apt-get purge webmin`).
11. **Shortcut:** adds the command `setup-webmin` to the root shell, which runs the latest version of this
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
│       └── 1790300001.cmd
├── /var/tmp/.webmin
└── /root/.bashrc
```

1. **`/etc/webmin`:** Webmin's settings. In a VM the paths are the same.
2. **`config`:** Webmin's main settings, including where it keeps temporary files.
3. **`miniserv.conf`:** Webmin's web server settings, including its port (10000 by default).
4. **`custom`:** the buttons from Buttons, one private file (mode 600) each, holding the command and its
   title: `1790200001.cmd` GPU Status, `1790200002.cmd` IP Status, `1790200003.cmd` Sysinfo,
   `1790200004.cmd` Storage Status and `1790300001.cmd` Portainer Update. Install rewrites them, so changes made by hand do not last. Buttons you
   make yourself in Webmin are kept here too.
5. **`/var/tmp/.webmin`:** Webmin's temporary files, used only when `/tmp` is kept in memory.
6. **`.bashrc`:** the Shortcut line, `setup-webmin`.
