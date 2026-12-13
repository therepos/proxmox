## Usage

Run `setup-filebrowser.sh` as root on the machine whose files you want to browse, usually the Proxmox host.
Visit [therepos.github.io/proxmox](https://therepos.github.io/proxmox/) for the command.

## Setup

```
File Browser
├── Install
└── Uninstall
```

1. **Install:** the first run installs FileBrowser and starts it at `http://<host-ip>:3001`. Log in as
   `admin` with the default password from the `# Usage:` lines at the top of the script, and change it
   after the first login.
2. **What it shows:** every file on the machine, starting at `/`. FileBrowser runs as root, so it can open,
   change and delete any file there.
3. **Uninstall:** running the script again asks `[y/N]` whether to uninstall. Yes removes FileBrowser, its
   service and its settings and users. Your files are not touched.

## App

```
proxmox
├── /usr/local/bin/filebrowser
├── /etc/filebrowser
│   └── fb.db
└── /etc/systemd/system/filebrowser.service
```

1. **`filebrowser`:** the FileBrowser program.
2. **`fb.db`:** FileBrowser's settings and user accounts. Deleting it removes every user and setting.
3. **`filebrowser.service`:** starts FileBrowser at every boot and again if it stops with an error.
