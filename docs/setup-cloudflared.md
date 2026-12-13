## Usage

Run `setup-cloudflared.sh` on the Proxmox host. Visit [therepos.github.io/proxmox](https://therepos.github.io/proxmox/) for the command.

## Setup

```
Cloudflared LXC Manager
├── Install
├── Update
├── Status
└── Uninstall
```

1. **Install:** asks for the tunnel token: in Cloudflare Zero Trust, Networks > Tunnels > Add a connector, copy
   the string that starts with `eyJ`. It creates a small container and connects it to the tunnel. Then add
   public hostnames in the Cloudflare dashboard to expose your services.
2. **Reinstall:** Install on an existing container removes that container first, after you confirm.
3. **Update:** installs the newest cloudflared and restarts it.
4. **Uninstall:** asks you to type `yes`, unregisters the connector and deletes the container. The tunnel itself
   stays in Cloudflare; delete it in the dashboard if you no longer need it.
5. **Menu:** runs one choice, then exits. Run it again for another choice.

## App

```
proxmox
├── /root/.cloudflared-lxc-<ctid>.pw
└── LXC
    └── cloudflared
```

1. **`.cloudflared-lxc-<ctid>.pw`:** the container's root password. Private file (mode 600), deleted on
   Uninstall.
2. **`LXC`:** a small Debian 12 container named `cloudflared`, ID 110 or the next free one. It starts with the
   host and holds no data of yours, so Install can rebuild it at any time with the token.
3. **`cloudflared`:** the service that keeps the tunnel to Cloudflare open, installed from Cloudflare's own
   package source.
