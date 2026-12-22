## Usage

Sets up a Cloudflare Tunnel in its own container on the Proxmox host.

## Structure

```
Cloudflared
├── Install
├── Reinstall
├── Update
├── Status
└── Uninstall
```

- **Install** - asks for the tunnel token (starts with `eyJ`), from Cloudflare Zero Trust > Networks > Tunnels > Add a connector.
- **Reinstall** - builds a new container and asks for the token again.
- **Update** - installs the newest cloudflared.
- **Status** - container, service, version and last log lines.
- **Uninstall** - deletes the container. Delete the tunnel itself in the Cloudflare dashboard.

## App

```
proxmox
├── /root/.cloudflared-lxc-<ctid>.pw
└── LXC
    └── cloudflared
```

- **root** - `.cloudflared-lxc-<ctid>.pw` is the container's root password.
- **LXC** - a small Debian container named `cloudflared`. Holds no data, so it can be rebuilt any time.
  - **cloudflared** - the service that keeps the tunnel open.
