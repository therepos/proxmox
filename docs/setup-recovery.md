## Usage

Backs up app data and media folders to a USB drive and OneDrive, and restores them.

## Structure

```
Recovery
├── Backup
│   ├── USB
│   │   ├── Browse
│   │   ├── Source
│   │   │   └── Add a folder
│   │   ├── Schedule
│   │   │   ├── Every day
│   │   │   ├── Every week
│   │   │   ├── When plugged in
│   │   │   └── Off
│   │   ├── Retention
│   │   ├── Backup
│   │   └── Remove destination
│   ├── OneDrive
│   │   ├── Browse
│   │   ├── Source
│   │   ├── Schedule
│   │   ├── Retention
│   │   ├── Backup
│   │   ├── Reconnect
│   │   └── Remove destination
│   └── All
├── Restore
│   ├── Restore latest
│   ├── Restore historical
│   └── Test this backup
├── History
├── Settings
│   ├── Backup password
│   ├── Alert email
│   ├── GitHub repositories
│   │   ├── Change token
│   │   └── Turn off
│   └── Shortcut
├── Guide
└── Uninstall
```

- **Backup** - each destination has its own source, schedule and copies to keep.
  - **USB** - keep it unplugged. Plugging it in starts a backup when one is due, then emails when it is safe to unplug.
    - **Browse** - looks inside the copies. Nothing is changed.
    - **Source** - what to back up. New app folders are added by themselves, new media folders are not.
    - **Schedule** - emails you when a backup fails, and once a week that all is well.
    - **Retention** - daily, weekly, monthly and yearly copies to keep (7, 4, 12 and 3).
    - **Remove destination** - stops backing up there. Copies and settings stay.
  - **OneDrive** - the same screens as USB, plus Reconnect to sign in again.
  - **All** - backs up to every destination now. Apps pause while they are copied.
- **Restore** - a key opens one item, Space marks several.
  - **Restore latest, Restore historical** - into the original folder (overwrites it) or another folder.
  - **Test this backup** - reads the copy in full. Nothing is changed.
- **History** - the last 20 results: `+` saved, `-` empty, `!` failed.
- **Settings** - password, emails and GitHub.
  - **Backup password** - without it the backups can't be read. Changing it covers old copies too.
  - **Alert email** - the mail account that sends the emails.
  - **GitHub repositories** - also backs up every repository you own.
  - **Shortcut** - adds the `setup-recovery` command.
- **Uninstall** - stops all backups. The copies stay.
- **Commands** - skip the menu: `setup-recovery.sh [run|run usb|run onedrive|restore <app>]`

## App

```
proxmox
├── /mnt/sec/apps
│   ├── proxmox
│   └── github
├── /mnt/sec/media
├── /mnt/sec/restored
├── /mnt/backup
│   └── proxmox
├── OneDrive
│   └── proxmox
├── /etc/setup-recovery
│   ├── backup.env
│   └── rclone.conf
├── /etc/homelab/mail.env
├── /var/lib/setup-recovery
│   ├── history.jsonl
│   └── state.json
├── /etc/systemd/system
│   ├── setup-recovery-usb-schedule.timer
│   ├── setup-recovery-onedrive-schedule.timer
│   └── setup-recovery-usb.service
└── /etc/udev/rules.d/99-setup-recovery.rules
```

- **/mnt/sec/apps** - app data, all backed up unless turned off in Source.
  - **proxmox (in /mnt/sec/apps)** - a copy of the host's settings, without keys or passwords.
  - **github** - copies of your repositories. Use one with `git clone /mnt/sec/apps/github/<owner>/<name>.git`.
- **/mnt/sec/media** - media folders, backed up only when turned on in Source.
- **/mnt/sec/restored** - restored copies. Safe to delete.
- **/mnt/backup** - the USB drive.
  - **proxmox (in /mnt/backup and OneDrive)** - the encrypted backup.
- **backup.env** - backup password, GitHub token and settings.
- **rclone.conf** - the OneDrive sign-in.
- **mail.env** - the alert email settings, shared with other apps.
- **history.jsonl** - the results History shows.
- **state.json** - the last backup times.
- **setup-recovery-usb-schedule.timer, setup-recovery-onedrive-schedule.timer** - the daily or weekly schedule.
- **setup-recovery-usb.service, 99-setup-recovery.rules** - start a backup when the USB drive is plugged in.
