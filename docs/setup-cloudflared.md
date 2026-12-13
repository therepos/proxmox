## Usage

Run `setup-cloudflared.sh` on the Proxmox host. Visit [therepos.github.io/proxmox](https://therepos.github.io/proxmox/) for the command.

## Setup

```
Cloudflared
├── Install
├── Reinstall
├── Update
├── Status
└── Uninstall
```

1. **Menu:** the status line says whether the tunnel is installed and running, with the container ID. Not
   installed, the menu offers only Install; installed, it offers the rest. It loops until `0 Exit`.
2. **Install:** asks for the tunnel token: in Cloudflare Zero Trust, Networks > Tunnels > Add a connector, copy
   the string that starts with `eyJ`. A token in `CF_TOKEN` is used without asking. It creates a small container
   and connects it to the tunnel. Then add public hostnames in the Cloudflare dashboard to expose your services.
3. **Reinstall:** asks `[y/N]`, deletes the container and builds a new one, asking for the token again.
4. **Update:** installs the newest cloudflared and restarts it.
5. **Status:** the container's state, the service, its version and the last log lines.
6. **Uninstall:** asks `[y/N]`, unregisters the connector and deletes the container. The tunnel itself stays in
   Cloudflare; delete it in the dashboard if you no longer need it.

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
   host and holds no data of yours, so Reinstall can rebuild it at any time with the token.
3. **`cloudflared`:** the service that keeps the tunnel to Cloudflare open, installed from Cloudflare's own
   package source.
