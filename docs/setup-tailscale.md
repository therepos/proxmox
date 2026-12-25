## Usage

Sets up Tailscale in its own container on the Proxmox host, to reach your home network from anywhere.

## Structure

```
Tailscale
├── Install
├── Reinstall
├── Update
├── Status
└── Uninstall
```

- **Install** - open the sign-in link it prints, then approve the route.
- **Approve the route** - once, at `login.tailscale.com/admin/machines` > `tailscale` > Edit route settings.
- **Reinstall** - builds a new container with a new sign-in. The old one is deleted once the new device's route is approved.
- **Update** - installs the newest Tailscale.
- **Status** - address, version and whether the route is approved.
- **Uninstall** - deletes the container. Remove the device on the Tailscale machines page too.

## App

```
proxmox
├── /root/.tailscale-lxc-<ctid>.pw
├── /etc/pve/lxc/<ctid>.conf
└── LXC
    └── tailscale
```

- **root** - `.tailscale-lxc-<ctid>.pw` is the container's root password.
- **lxc** - `<ctid>.conf` holds the container's settings.
- **LXC** - a small Debian container named `tailscale`. Holds no data, so it can be rebuilt any time.
  - **tailscale** - the Tailscale service.
