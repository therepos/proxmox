## Usage

Sets up the Proxmox host: updates, power saving, sensors, drives, file sharing and GPU passthrough.

## Structure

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

- **PVE Nosub** - free update source, no subscription pop-up, a full upgrade, then a restart.
- **CPU power saving** - cooler and quieter at idle, full speed under load.
- **Temperature sensors** - installs lm-sensors. The CPU temperature is `Package id 0`.
- **Mount a drive** - mounts an unused drive as `/mnt/<name>` and offers to add it as Proxmox storage.
  - **Unmount a drive** - for drives added as Proxmox storage. Files stay.
- **File sharing** - shares `/mnt/sec` as `\\<host-ip>\sec` on Windows, `smb://<host-ip>/sec` on a Mac, login `toor`.
  - **Add a user** - a login for another person, with access to every share.
  - **Repair permissions** - makes everything in the share writable again, except app data.
  - **Auto-fix** - does the same for `/mnt/sec/media` every 5 minutes.
- **GPU passthrough** - gives an NVIDIA card to one VM.
  - **Enable** - prepares the host. Restart afterwards.
  - **Bind** - gives the card to a VM, or frees it.
  - **Snapshot** - saves a diagnostics file.
  - **Revert** - undoes what Enable changed. Restart afterwards.
- **Settings** - adds the `setup-pve` command.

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

- **sources.list.d** - the package sources PVE Nosub writes.
- **pve-remove-nag.sh** - removes the subscription pop-up.
- **no-nag-script** - runs it again after every update.
- **pve-postinstall-auto.log** - the last PVE Nosub run. Safe to delete.
- **cpupower-powersave.service** - turns on power saving at every start.
- **default-governor** - the CPU mode that Off brings back.
- **/etc/modules** - the sensor and passthrough drivers.
- **mnt** - `/mnt/<name>` is a drive from Mount a drive.
- **/etc/fstab** - mounts each drive at every start.
- **storage.cfg** - Proxmox storage.
- **smb.conf** - the shares. The old one is kept as `smb.conf.bak`.
- **smb-share-autofix** - the job behind Auto-fix.
- **media.group** - the folders Auto-fix keeps writable.
- **/etc/modprobe.d** - keeps the host off the graphics card.
- **state.env** - what Enable changed, for Revert.
- **root** - `gpu-preflight-<time>.txt` is from Snapshot. Safe to delete.
