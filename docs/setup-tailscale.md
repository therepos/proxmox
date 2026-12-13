## Usage

Run `setup-tailscale.sh` on the Proxmox host. Visit [therepos.github.io/proxmox](https://therepos.github.io/proxmox/) for the command.

## Setup

```
Tailscale
├── Install
├── Reinstall
├── Update
├── Status
└── Uninstall
```

1. **Menu:** the status line says whether Tailscale is installed and running, with the container ID. Not
   installed, the menu offers only Install; installed, it offers the rest. It loops until `0 Exit`.
2. **Install:** creates a small container, installs Tailscale and prints a sign-in link; open it in your browser
   to add the container to your tailnet. It offers your home network to the tailnet, so a device on Tailscale
   reaches any device at home at its normal address.
3. **Approve the route:** once, after Install: at `login.tailscale.com/admin/machines`, find `tailscale`, open
   Edit route settings, tick your home network and save. Status says whether this is done.
4. **Reinstall:** asks `[y/N]`, deletes the container and builds a new one, with a new sign-in.
5. **Update:** installs the newest Tailscale. Tailscale also updates itself.
6. **Status:** the container's address, Tailscale's status and version, and whether the home network route is
   approved, with the steps when it is not.
7. **Uninstall:** asks `[y/N]`, signs the container out of Tailscale and deletes it. Then remove the device on
   the Tailscale machines page too.

## App

```
proxmox
├── /root/.tailscale-lxc-<ctid>.pw
├── /etc/pve/lxc/<ctid>.conf
└── LXC
    └── tailscale
```

1. **`.tailscale-lxc-<ctid>.pw`:** the container's root password. Private file (mode 600), deleted on
   Uninstall.
2. **`<ctid>.conf`:** the container's settings. Install adds two lines that give the container the network
   device Tailscale needs.
3. **`LXC`:** a small Debian 12 container named `tailscale`, ID 100 or the next free one. It starts with the host
   and forwards traffic between the tailnet and your home network. It holds no data of yours, so Reinstall can
   rebuild it at any time.
4. **`tailscale`:** the Tailscale service, signed in to your tailnet.
