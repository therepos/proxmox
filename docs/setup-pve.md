## Usage

Run `setup-pve.sh` on the Proxmox host. Visit [therepos.github.io/proxmox](https://therepos.github.io/proxmox/) for the command.

## Setup

```
Proxmox Host
├── PVE Nosub
├── CPU power saving
│   ├── On
│   ├── Off
│   └── Status
├── Temperature sensors
│   ├── Install
│   └── Uninstall
├── Mount a drive
│   ├── Mount a drive
│   └── Unmount a drive
├── File sharing
│   ├── Status
│   ├── Change a password
│   ├── Add a user
│   ├── Reinstall
│   ├── Repair permissions
│   ├── Auto-fix
│   └── Uninstall
├── GPU passthrough
│   ├── Status
│   ├── Enable
│   ├── Bind
│   ├── Snapshot
│   └── Revert
└── Settings
    └── Shortcut
```

- **PVE Nosub** - sets up a single home server without a paid subscription: turns off the enterprise package
  sources, turns on the free no-subscription source, adds the test source switched off, and removes the
  "No valid subscription" pop-up from the web and mobile interface (again after every update). It also turns
  off the cluster and high-availability services, upgrades the whole system and restarts the host. Asks
  `[y/N]` first.
- **CPU power saving** - On makes the CPU cooler and quieter at idle while it still runs at full speed under
  load, and keeps it that way after a restart. Off brings back the mode the host had before.
- **Temperature sensors** - Install upgrades the whole system, installs lm-sensors, loads the CPU temperature
  driver at every start and lists the sensors. The CPU temperature is `Package id 0`. Restart the host when
  the upgrade brought a new kernel. Uninstall removes it; remove any Webmin monitor that uses it by hand.
- **Mount a drive** - lists the drives that are not in use (never the system disk), mounts the one you pick as
  `/mnt/<name>` and mounts it again at every start. It then offers to add it as Proxmox storage, for VM disks,
  ISO images and backups.
- **Unmount a drive** - lists only drives that were added as Proxmox storage. You type `yes`, then it removes
  the storage and unmounts the drive. The files stay on the drive.
- **File sharing** - shares `/mnt/sec` on the network as `sec`: `\\<host-ip>\sec` on Windows,
  `smb://<host-ip>/sec` on a Mac. With nothing shared yet it offers to set it up and asks for a password for
  the login `toor`. It needs a drive mounted as `/mnt/sec` (Mount a drive, name `sec`).
  Setting it up makes everything under `/mnt/sec`, except app data in `/mnt/sec/apps`, writable for the
  share's users and for VM users.
- **Add a user** - gives another person their own login, with access to every share.
- **Repair permissions** - makes files that other programs created in the share writable for everyone again.
- **Auto-fix** - checks `/mnt/sec/media` every 5 minutes and makes new folders writable for VM users again.
  Setting up file sharing turns it on.
- **Uninstall** - removes the shares you pick. With none left, it stops and removes Samba. Your files are not
  touched.
- **GPU passthrough** - gives an NVIDIA graphics card to one VM. Enable prepares the host so it stops using
  the card, then the host needs a restart; when IOMMU is off in the BIOS it says how to turn it on. Bind
  gives the card to a VM, or frees it with Free GPU, and stops and starts the VMs involved. Snapshot saves a
  diagnostics file. Revert undoes only what Enable added and can also take the card off every VM; restart
  afterwards.
- **Shortcut** - adds the command `setup-pve` to the root shell, which runs the latest version of this menu.
- **pve-nosub (supporting script in apps/)** - PVE Nosub. setup-pve runs it for you.
- **pve-cpupower (supporting script in apps/)** - CPU power saving. setup-pve runs it for you.
- **pve-sensors (supporting script in apps/)** - temperature sensors. setup-pve runs it for you.
- **pve-drivemount (supporting script in apps/)** - mounting drives. setup-pve runs it for you.
- **pve-smb (supporting script in apps/)** - file sharing. setup-pve runs it for you.
- **pve-gpu (supporting script in apps/)** - GPU passthrough. setup-pve runs it for you.

## App

```
proxmox
├── /etc/apt/sources.list.d
├── /usr/local/bin/pve-remove-nag.sh
├── /etc/apt/apt.conf.d/no-nag-script
├── /tmp/pve-postinstall-auto.log
├── /etc/systemd/system/cpupower-powersave.service
├── /etc/cpupower/default-governor
├── /etc/modules
├── /mnt/<name>
├── /etc/fstab
├── /etc/pve/storage.cfg
├── /etc/samba/smb.conf
├── /etc/samba/smb.conf.bak
├── /etc/cron.d/smb-share-autofix
├── /etc/smb-share-autofix.d
│   └── media.group
├── /etc/modprobe.d
│   ├── gpu-setup-vfio.conf
│   ├── gpu-setup-blacklist-nouveau.conf
│   └── gpu-setup-blacklist-nvidia.conf
├── /var/lib/gpu-setup/state.env
├── /root/gpu-preflight-<time>.txt
└── /root/.bashrc
```

- **/etc/apt/sources.list.d** - the package sources PVE Nosub writes: Debian, the Proxmox no-subscription
  source, and the test source switched off.
- **pve-remove-nag.sh** - removes the subscription pop-up.
- **no-nag-script** - runs `pve-remove-nag.sh` after every package update, so the pop-up stays gone.
- **pve-postinstall-auto.log** - the log of the last PVE Nosub run, safe to delete.
- **cpupower-powersave.service** - sets powersave mode at every start while CPU power saving is on.
- **default-governor** - the CPU mode from before power saving, which Off brings back. Off deletes it.
- **/etc/modules** - drivers loaded at every start: the CPU temperature driver, and the passthrough drivers
  that Enable adds.
- **`/mnt/<name>`** - where a drive from Mount a drive shows up.
- **/etc/fstab** - the line that mounts each drive at every start. A missing drive does not stop the host
  from starting.
- **storage.cfg** - Proxmox storage, including drives added by Mount a drive.
- **smb.conf** - the Samba settings and shares. Setting up file sharing rewrites it and keeps the old one as
  `smb.conf.bak`.
- **smb-share-autofix** - the job behind Auto-fix, every 5 minutes.
- **media.group** - the folders Auto-fix keeps writable (`/mnt/sec/media`). Other apps can add their own
  rules to this folder; the job runs while any rule exists.
- **/etc/modprobe.d** - the files that keep the host off the graphics card. Revert deletes them.
- **state.env** - what Enable changed, such as start-up settings that turn on IOMMU, so Revert undoes
  only that.
- **`gpu-preflight-<time>.txt`** - a diagnostics file from Snapshot, safe to delete.
- **.bashrc** - the Shortcut line, `setup-pve`.
