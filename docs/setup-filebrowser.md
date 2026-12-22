## Usage

Sets up FileBrowser, a web page to browse and change every file on the machine.

## Structure

```
File Browser
├── Install
└── Uninstall
```

- **Install** - opens at `http://<host-ip>:3105`. Log in as `admin` with the password shown at the end.
- **Uninstall** - run the script again. Your files stay.

## App

```
proxmox
├── /usr/local/bin/filebrowser
├── /etc/filebrowser
│   ├── fb.db
│   └── admin.pw
└── /etc/systemd/system/filebrowser.service
```

- **filebrowser** - the program. Runs as root, so it can change or delete any file.
- **fb.db** - settings and users.
- **admin.pw** - the admin password from the install. Not updated when you change it in FileBrowser.
- **filebrowser.service** - starts FileBrowser at every boot.
