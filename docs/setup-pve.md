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

1. **PVE Nosub:** sets up a single home server without a paid subscription: turns off the enterprise package
   sources, turns on the free no-subscription source, adds the test source switched off, and removes the
   "No valid subscription" pop-up from the web and mobile interface (again after every update). It also turns
   off the cluster and high-availability services, upgrades the whole system and restarts the host. Asks
   `[y/N]` first.
2. **CPU power saving:** On makes the CPU cooler and quieter at idle while it still runs at full speed under
   load, and keeps it that way after a restart. Off brings back the mode the host had before.
3. **Temperature sensors:** Install upgrades the whole system, installs lm-sensors, loads the CPU temperature
   driver at every start and lists the sensors. The CPU temperature is `Package id 0`. Restart the host when
   the upgrade brought a new kernel. Uninstall removes it; remove any Webmin monitor that uses it by hand.
4. **Mount a drive:** lists the drives that are not in use (never the system disk), mounts the one you pick as
   `/mnt/<name>` and mounts it again at every start. It then offers to add it as Proxmox storage, for VM disks,
   ISO images and backups.
5. **Unmount a drive:** lists only drives that were added as Proxmox storage. You type `yes`, then it removes
   the storage and unmounts the drive. The files stay on the drive.
6. **File sharing:** shares `/mnt/sec` on the network as `sec`: `\\<host-ip>\sec` on Windows,
   `smb://<host-ip>/sec` on a Mac. With nothing shared yet it offers to set it up and asks for a password for
   the login `toor`. It needs a drive mounted as `/mnt/sec` (Mount a drive, name `sec`).
   Setting it up makes everything under `/mnt/sec`, except app data in `/mnt/sec/apps`, writable for the
   share's users and for VM users.
7. **Add a user:** gives another person their own login, with access to every share.
8. **Repair permissions:** makes files that other programs created in the share writable for everyone again.
9. **Auto-fix:** checks `/mnt/sec/media` every 5 minutes and makes new folders writable for VM users again.
   Setting up file sharing turns it on.
10. **Uninstall:** removes the shares you pick. With none left, it stops and removes Samba. Your files are not
    touched.
11. **GPU passthrough:** gives an NVIDIA graphics card to one VM. Enable prepares the host so it stops using
    the card, then the host needs a restart; when IOMMU is off in the BIOS it says how to turn it on. Bind
    gives the card to a VM, or frees it with Free GPU, and stops and starts the VMs involved. Snapshot saves a
    diagnostics file. Revert undoes only what Enable added and can also take the card off every VM; restart
    afterwards.
12. **Shortcut:** adds the command `setup-pve` to the root shell, which runs the latest version of this menu.
13. **pve-nosub (supporting script in `apps/`):** PVE Nosub. setup-pve runs it for you.
14. **pve-cpupower (supporting script in `apps/`):** CPU power saving. setup-pve runs it for you.
15. **pve-sensors (supporting script in `apps/`):** temperature sensors. setup-pve runs it for you.
16. **pve-drivemount (supporting script in `apps/`):** mounting drives. setup-pve runs it for you.
17. **pve-smb (supporting script in `apps/`):** file sharing. setup-pve runs it for you.
18. **pve-gpu (supporting script in `apps/`):** GPU passthrough. setup-pve runs it for you.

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

1. **`/etc/apt/sources.list.d`:** the package sources PVE Nosub writes: Debian, the Proxmox no-subscription
   source, and the test source switched off.
2. **`pve-remove-nag.sh`:** removes the subscription pop-up.
3. **`no-nag-script`:** runs `pve-remove-nag.sh` after every package update, so the pop-up stays gone.
4. **`pve-postinstall-auto.log`:** the log of the last PVE Nosub run, safe to delete.
5. **`cpupower-powersave.service`:** sets powersave mode at every start while CPU power saving is on.
6. **`default-governor`:** the CPU mode from before power saving, which Off brings back. Off deletes it.
7. **`/etc/modules`:** drivers loaded at every start: the CPU temperature driver, and the passthrough drivers
   that Enable adds.
8. **`/mnt/<name>`:** where a drive from Mount a drive shows up.
9. **`/etc/fstab`:** the line that mounts each drive at every start. A missing drive does not stop the host
   from starting.
10. **`storage.cfg`:** Proxmox storage, including drives added by Mount a drive.
11. **`smb.conf`:** the Samba settings and shares. Setting up file sharing rewrites it and keeps the old one as
    `smb.conf.bak`.
12. **`smb-share-autofix`:** the job behind Auto-fix, every 5 minutes.
13. **`media.group`:** the folders Auto-fix keeps writable (`/mnt/sec/media`). Other apps can add their own
    rules to this folder; the job runs while any rule exists.
14. **`/etc/modprobe.d`:** the files that keep the host off the graphics card. Revert deletes them.
15. **`state.env`:** what Enable changed, such as start-up settings that turn on IOMMU, so Revert undoes
    only that.
16. **`gpu-preflight-<time>.txt`:** a diagnostics file from Snapshot, safe to delete.
17. **`.bashrc`:** the Shortcut line, `setup-pve`.
