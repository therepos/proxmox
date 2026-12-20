## Usage

Run `setup-recovery.sh` as root on the machine that holds the data: the Proxmox host, or a VM. Visit
[therepos.github.io/proxmox](https://therepos.github.io/proxmox/) for the command.

1. **`setup-recovery run`:** backs up to every destination now. `run usb` or `run onedrive` backs up to one.
   Schedules and plugging in the USB drive run this for you.
2. **`setup-recovery restore <app>`:** puts back one app's folder. It lists the USB drive and OneDrive with each
   one's newest copy; Enter takes the newest, and choosing one not connected yet connects it first.
3. **`setup-recovery`:** the command that Settings > Shortcut adds. Without it, use the command from the script
   page and add `run` or `restore <app>` at the end.

## Setup

```
Recovery
├── Backup
│   ├── Back up now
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
│   └── OneDrive
│       ├── Browse
│       ├── Source
│       ├── Schedule
│       ├── Retention
│       ├── Backup
│       ├── Reconnect
│       └── Remove destination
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
│   ├── USB drive for a VM
│   │   ├── Pass USB drive to VM
│   │   └── Remove USB drive from VM
│   └── Shortcut
├── Guide
└── Uninstall
```

1. **First run:** the menu offers Backup, Restore and Guide. Restore asks where your backups are,
   connects that drive or OneDrive with its password and goes straight to the list of what it holds.
   Backup > USB or OneDrive connects it and asks for the
   backup password, or for the existing one when that drive or OneDrive already holds backups. Nothing is
   backed up or scheduled until you choose its Source and Schedule.
2. **Back up now:** backs up to every destination. A USB drive that is not plugged in is skipped. Apps are
   paused while their folder is copied, or stopped when one of them runs a database, then started again.
   Every 30 days a small sample of the backup is read back to prove it works; you get an email if it fails.
3. **Restore:** asks which destination to restore from when both are connected (an unplugged USB drive is
   left out), then lists everything backed up there. A key opens one item; Space marks several and Enter
   goes on with the marked ones.
4. **Restore latest / Restore historical:** the newest copy, or one from a list of older copies (for several
   items, a list of days). Then choose where: Where it runs now (shown when the app now runs from another
   folder, and picked by Enter) restores into that folder. Original folder overwrites the live folder after `[y/N]`,
   stopping its apps meanwhile and starting them again. Another folder leaves the live folder alone and saves
   each item in a folder you choose (`/mnt/sec/restored` by default) as `<name>-<date>-<time>`.
5. **Test this backup:** reads the copy back in full to prove it can be restored. Nothing changes.
6. **USB / OneDrive:** each destination is its own backup job with its own Source, Schedule and Retention.
   OneDrive has the same screens as USB, without When plugged in, plus Reconnect. A destination set up
   again gets its old settings back; a second destination starts with the first one's Source and Retention,
   with its Schedule off.
7. **Browse:** looks inside the copies like a file manager: each item's newest copy, its folders and files,
   and Older copies. It only looks; nothing is taken out.
8. **Source:** what this destination backs up. App folders and media folders each open a page where a key or
   Space turns an item on or off, and All on or All off change the whole folder. Add a folder adds any other
   folder. New app folders are backed up by themselves; new media folders only once you turn them on. On
   OneDrive it warns when your choice may not fit in the free space.
9. **Schedule:** Every day or Every week (Sunday) at a time you give, When plugged in (USB only), or Off.
   The first schedule asks for the alert email. Scheduled backups email you when they fail, and once a week
   that all is well.
10. **USB drive:** meant to stay unplugged. Unless its Schedule is Off, plugging it in starts a backup when
    one is due, which also makes up for a missed scheduled run. It then emails that the drive is safe to
    unplug. After 30 days without a USB backup, an email reminds you to plug it in.
11. **Retention:** how many daily, weekly, monthly and yearly copies are kept (7, 4, 12 and 3 by default).
    When you lower a number, it says how many copies the next backup deletes for good and how far back the
    oldest copy then goes, and asks first.
12. **Reconnect:** signs in to OneDrive again. The sign-in is a line you paste into PowerShell on a Windows
    PC; you sign in in the browser it opens and paste back the line it shows.
13. **Remove destination:** stops backing up there and says what is no longer backed up. The copies stay,
    and its settings are kept, so setting it up again brings them back.
14. **History:** the last 20 results, newest last. Choose one to see its items: `+` saved, with its new size,
    `-` empty and skipped, `!` failed, with the reason.
15. **Backup password:** every backup is encrypted with it and can't be read without it. Changing it changes
    it on every destination, old copies included.
16. **Alert email:** the mail account used to send failure emails, the weekly OK email and the USB drive
    messages.
17. **GitHub repositories:** with a read-only GitHub token, each backup first copies every repository you
    own, so they are backed up like an app. Turn off stops the copying and keeps the copies.
18. **USB drive for a VM:** on the Proxmox host only. Hands the USB drive to a VM that runs the backups
    instead of the host. Then choose USB in this menu inside that VM.
19. **Shortcut:** adds a `setup-recovery` command that runs the newest version from GitHub.
20. **Uninstall:** stops all backups and removes their settings and history. The backups themselves and the
    alert email settings are kept.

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

1. **Where it runs:** run in a VM, the same paths are on the VM instead of the host, and the `proxmox`
   settings copy is left out.
2. **`/mnt/sec/apps`:** app data. Every app folder here is backed up unless you turn it off in Source.
   Folders starting with `.` are skipped, and so are re-downloadable files: `.cache` folders, folders
   marked as caches, and the comfyui and ollama models. On the host, apps inside its VMs and containers
   are paused while their folder is copied too.
3. **`proxmox`:** on the host, a copy of its settings (VM and container settings, storage, network,
   `fstab`, cron and the like), made before each backup and backed up like an app. It holds no keys or
   passwords. To reuse a file, copy it back to its original path.
4. **`github`:** copies of your GitHub repositories, while Settings > GitHub repositories is on. A
   repository deleted from GitHub moves to `deleted/` here. To use a copy:
   `git clone /mnt/sec/apps/github/<owner>/<name>.git`.
5. **`/mnt/sec/media`:** media folders. Only the ones you turn on in Source are backed up.
6. **`/mnt/sec/restored`:** where Restore > Another folder puts copies by default. Safe to delete once you
   have what you need.
7. **`/mnt/backup`:** where the USB drive appears. It mounts by itself when used, through a line in
   `/etc/fstab`. A drive with no filesystem is offered for formatting, which erases it.
8. **`proxmox` (in `/mnt/backup` and OneDrive):** the encrypted backup. Without the backup password it
   can't be read.
9. **`backup.env`:** the backup password, the GitHub token and each destination's settings. Private file
   (mode 600).
10. **`rclone.conf`:** the OneDrive sign-in. Private file (mode 600). Remove destination on OneDrive deletes
    it.
11. **`mail.env`:** the alert email settings, including the mail password. Private file (mode 600). Other
    installers use it too, so Uninstall keeps it.
12. **`history.jsonl`:** the last 200 results that History shows. `state.json` holds the last backup times.
    Uninstall deletes both.
13. **`setup-recovery-usb-schedule.timer` / `setup-recovery-onedrive-schedule.timer`:** the Every day and Every
    week schedules. Each run downloads the newest version of the script from GitHub.
14. **`setup-recovery-usb.service` / `99-setup-recovery.rules`:** start a backup when the USB drive is plugged
    in. They exist only while the USB Schedule is not Off.
