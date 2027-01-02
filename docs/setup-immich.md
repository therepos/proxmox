## Usage

Sets up [Immich](https://github.com/therepos/immich-mod) with photo analysis on a shared GPU, on the Docker VM.

## Structure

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

- **Install** - one screen: change a setting on its row, then choose Install. Makes the owner account and starts the first scan.
  - **Start fresh, Restore from backup** - asked only when there is no data yet.
- **Status** - checks Immich, the database, photo analysis, the GPU and the photo folder.
- **Update** - the newest Immich. Data stays. Run it after a restore too, as it loads the database.
- **Settings** - GPU use and which photos are shown.
  - **GPU batches** - large batches pause the local model and use the GPU. Off runs everything on the CPU.
  - **Batch size** - how many photos in a row move to the GPU (default 50).
  - **Photo folder** - an existing folder shown in Immich. Its files are never changed.
  - **Shortcut** - adds the `setup-immich` command.
- **Uninstall** - removes the containers. Data stays unless you type `DELETE`.
- **Commands** - skip the menu: `setup-immich.sh [install|status|update]`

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
│   └── postgres-<data-folder>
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

- **/mnt/sec/apps/immich** - all of Immich's data. `IMMICH_DATA_DIR` changes it for a new install.
  - **docker-compose.yml** - replaced on Update, so don't edit it.
  - **.env** - photo folder, ports and GPU settings. Change it from the menu.
  - **library** - uploads, thumbnails and a nightly copy of the database.
  - **postgres** - the database. In `/var/lib/immich`, one per data folder, when that is on a shared or Windows drive.
  - **model-cache** - the analysis models. Safe to delete, they download again.
  - **stopped.json** - services paused for a batch, to start again after a crash.
  - **history.json** - the last 20 GPU batches.
- **/mnt/sec/media/photos** - your existing photos.
- **admin.pw** - the owner's password, when Install made it.
- **immich-mod** - GPU sharing, status page at `http://<host-ip>:3403`.
- **immich-ml, immich-ml-gpu** - photo analysis on the CPU and the GPU. Without a working GPU, all of it runs on the CPU.
