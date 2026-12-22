## Usage

Run `setup-immich.sh` as root on the Docker VM, not the Proxmox host. It offers to install Docker first when
it is missing. Visit [therepos.github.io/proxmox](https://therepos.github.io/proxmox/) for the command.

- **Commands** - `setup-immich.sh install`, `status` and `update` run that step without the menu.
- **Settings** - `IMMICH_DATA_DIR` sets the data folder for a new install (default: `/mnt/sec/apps/immich`).
  An existing install is found from its containers.

## Setup

```
Immich
├── Install
│   ├── Start fresh
│   └── Restore from backup
├── Status
├── Update
├── Settings
│   ├── GPU batches
│   ├── Batch size
│   ├── Photo folder
│   └── Shortcut
├── Guide
└── Uninstall
```

- **Main screen** - whether Immich runs, its address and version, and where photo analysis runs now.
- **Install** - sets up Immich with GPU sharing from [therepos/immich-mod](https://github.com/therepos/immich-mod).
  It shows the photo folder, data folder, port and GPU use with one `Use these? [Y/n]`; `n` lists them
  to change one at a time. With no data yet it
  asks Start fresh or Restore from backup, then for your email and a password (Enter makes one and saves
  it). It makes that account as the owner, adds the photo folder as a read-only library and starts the first
  scan, so nothing is left to register in the browser.
- **GPU sharing** - a day's new photos and every search are analysed on the CPU. From 50 photos in a row
  (a first scan, a phone's whole camera roll) the batch runs on the GPU: the local model is paused, and
  started again two minutes after the last photo. Without a local model the GPU is used directly; without
  a GPU everything runs on the CPU.
- **Status** - checks Docker, Immich's web page, the database, the job queue, photo analysis on the CPU and
  the GPU, GPU sharing, the local model, the owner account and the photo folder.
- **Update** - the newest Immich and GPU sharing. Data and settings are kept.
- **GPU batches** - shows `[on]` or `[off]`. Off asks `[y/N]` first and runs everything on the CPU. On needs
  an NVIDIA GPU that Docker can use, and says so when there is none.
- **Batch size** - how many photos in a row move a batch to the GPU.
- **Photo folder** - an existing folder shown in Immich. Immich never changes or deletes a file there.
  Changing it signs in as the owner (saved password, else it asks) and scans the new folder.
- **Shortcut** - adds a `setup-immich` command that runs the latest version of this script from GitHub.
- **Uninstall** - removes Immich's containers. The data is kept unless you type `DELETE`; Install with the
  same data folder brings Immich back. The photo folder is never deleted.

## App

```
VM
├── /mnt/sec/apps/immich
│   ├── compose
│   │   ├── docker-compose.yml
│   │   └── .env
│   ├── library
│   ├── postgres
│   ├── model-cache
│   └── mod
│       ├── stopped.json
│       └── history.json
├── /mnt/sec/media/photos
├── /var/lib/immich
│   └── postgres
├── /etc/immich
│   └── admin.pw
└── docker
    ├── immich
    ├── immich-mod
    ├── immich-ml
    ├── immich-ml-gpu
    ├── immich-redis
    └── immich-db
```

- **/mnt/sec/apps/immich** - all of Immich's data. Your app backups include it because it sits under
  `/mnt/sec/apps`.
- **docker-compose.yml** - downloaded from therepos/immich-mod on Install and Update; don't edit it by hand.
- **.env** - this install's settings: photo folder, ports, time zone, GPU batches, batch size and the
  database password. The menu changes it.
- **library** - uploads from the phone app and the web page, with their thumbnails.
- **postgres** - the database: accounts, albums, faces and search data. It sits in the data folder on a
  Linux disk, or in `/var/lib/immich` when the data folder is on a shared or Windows drive, which would
  corrupt it. Immich saves a copy of it in `library/backups` every night, so your app backups still hold it.
  Install > Restore from backup loads the newest copy by itself, also into another data folder. After a
  restore from the backup tool's own menu, also into the folder Immich runs from now, Update loads it.
- **model-cache** - the analysis models. They download again by themselves, so backups skip this folder.
- **stopped.json** - the services paused for a batch, so they are started again even after a crash.
- **history.json** - the last 20 GPU batches, shown on the status page.
- **/mnt/sec/media/photos** - your existing photos, read-only in Immich.
- **admin.pw** - the owner's password, only when Install made it for you.
- **immich-mod** - GPU sharing. Its status page is at `http://<host-ip>:3403`.
- **immich-ml / immich-ml-gpu** - photo analysis on the CPU and on the GPU. The GPU one exists only with
  GPU batches on.
- **Portainer** - lists the stack, like other apps installed by these scripts, but changes go through this menu.
