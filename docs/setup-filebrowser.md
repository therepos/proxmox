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
   `admin` with the random password shown once at the end of the install. It is also saved in
   `/etc/filebrowser/admin.pw`. An existing install keeps its password.
2. **What it shows:** every file on the machine, starting at `/`. FileBrowser runs as root, so it can open,
   change and delete any file there.
3. **Uninstall:** running the script again asks `[y/N]` whether to uninstall. Yes removes FileBrowser, its
   service and its settings and users. Your files are not touched.

## App

```
proxmox
├── /usr/local/bin/filebrowser
├── /etc/filebrowser
│   ├── fb.db
│   └── admin.pw
└── /etc/systemd/system/filebrowser.service
```

1. **`filebrowser`:** the FileBrowser program.
2. **`fb.db`:** FileBrowser's settings and user accounts. Deleting it removes every user and setting.
3. **`admin.pw`:** the admin password set at install, in a private file (mode 600). It is not updated when
   the password is changed in FileBrowser.
4. **`filebrowser.service`:** starts FileBrowser at every boot and again if it stops with an error.
