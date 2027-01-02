## Usage

Sets up Webmin, a web page to manage the machine, on the Proxmox host or in a VM.

## Structure

```
Webmin
├── Install
├── Status
├── Custom Commands
│   ├── All
│   ├── None
│   ├── Report System
│   ├── Report GPU
│   ├── Report Network
│   ├── Report Storage
│   ├── Disk Cleanup
│   ├── Update Commands
│   ├── Update Portainer
│   ├── Update Hermes
│   ├── Update ClaudeUbuntu
│   ├── llama.cpp Pause
│   ├── llama.cpp Resume
│   ├── USB Attach
│   └── USB Detach
├── Guide
└── Shortcut
```

- **Install** - opens at `https://<host-ip>:10000`, log in as root. Run it again to repair.
- **Custom Commands** - one-click buttons in Webmin > Tools. Off until you choose them, listed only where they apply.
  - **Report System** - the full report, on the host with every guest. Reports are saved in `/mnt/sec/media/shared`, the newest 5 of each.
  - **Report GPU** - temperature, power, use and what to fix.
  - **Report Network** - the devices on your home network.
  - **Report Storage** - the largest folders and Docker images, and what to fix.
  - **Disk Cleanup** - removes unused Docker images, old logs and caches. Your apps and their data stay.
  - **Update Commands** - the newest version of the buttons that are on. New buttons are turned on here.
  - **Update Portainer, Update Hermes, Update ClaudeUbuntu** - the newest version. Data stays.
  - **llama.cpp Pause** - frees the GPU. Resume or a reboot loads the model again.
  - **USB Attach** - gives a USB drive to a VM, also after it is plugged in again.
  - **USB Detach** - gives it back to the host.
- **Guide** - address, login, use behind a domain and how to remove Webmin.
- **Shortcut** - adds the `setup-webmin` command.

## App

```
proxmox
├── /etc/webmin
│   ├── config
│   ├── miniserv.conf
│   └── custom
│       ├── <id>.cmd
│       └── live.pl
├── /var/tmp/.webmin
└── /root/.bashrc
```

- **config** - main settings.
- **miniserv.conf** - web server settings, including the port.
- **custom** - one file per command. Install rewrites the ones added here and keeps your own.
- **/var/tmp/.webmin** - temporary files, when `/tmp` is kept in memory.
