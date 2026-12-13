## Usage

Run `setup-vm.sh` as root on the Proxmox host to create the VM, then again inside the Ubuntu VM.
Visit [therepos.github.io/proxmox](https://therepos.github.io/proxmox/) for the command.

## Setup

```
VM Setup
├── Create VM
├── VM status
├── Change VM memory
├── Expand VM disk
│   ├── Status
│   └── Expand
├── Share a folder
│   ├── Share
│   ├── Status
│   └── Stop sharing
└── Remove VM

VM Setup
├── Full setup
├── Mount VirtIO-FS share
├── Disk space
│   ├── Status
│   └── Expand
├── NVIDIA driver
│   ├── Install
│   ├── Update
│   └── Uninstall
├── Tweaks
│   └── No sudo
└── Status
```

1. **VM Setup (first tree):** the menu on the Proxmox host. Every option except Create VM first lists the
   VMs and asks which one.
2. **VM Setup (second tree):** the menu inside the VM. Both menus come back after each option until 0 Exit.
3. **Create VM:** asks for the VM ID (200 by default), name, CPU cores, memory, disk size and network, then the
   graphics card to pass through (or none) and an ISO from the `local` storage, so upload an Ubuntu ISO
   first. With a card it checks that the host is ready for passthrough (IOMMU on, host graphics drivers
   blocked, card alone in its IOMMU group) and stops if not. After a review it creates the VM, set to start
   with the host, and starts it. Install Ubuntu from the Proxmox console, then run this again inside the VM.
4. **Change VM memory:** sets the memory in GB and keeps at least 4 GB for the host. A running VM is shut
   down (asks `[y/N]`) and started again. A VM with a graphics card is never forced off: if it has not shut
   down after 3 minutes, shut it down from inside the VM. On such a VM it also turns off ballooning.
5. **Expand VM disk:** Status shows the disk size and the free space inside the VM. Expand adds the GB you
   choose and grows the VM's filesystem too, without a restart. The VM's guest agent must be running. A disk
   can only grow.
6. **Share a folder:** shares the host folder `/mnt/sec` with the VM. A running VM is shut down to attach it
   and started again. It then offers to make user 1000 the owner of every file under `/mnt/sec`, except app
   data in `/mnt/sec/apps` (`[y/N]`, cannot be undone). Stop sharing takes the share off the VM; the files
   are not touched.
7. **Remove VM:** stops the VM and deletes it with its disks, for good. You type the VM ID to confirm.
8. **Full setup:** installs Webmin, claims free disk space, installs Docker, installs the NVIDIA driver and
   mounts the shared folder, in that order. Steps that are already done are skipped, and the NVIDIA driver is
   skipped when the VM has no NVIDIA card. A new driver restarts the VM once; setup then carries on by
   itself. The account that ran sudo can use Docker without sudo. Without a restart, the menu comes back
   when setup ends.
9. **Mount VirtIO-FS share:** mounts the folder the host shares at `/mnt/sec`, now and at every start. Share
   a folder on the host comes first.
10. **Disk space:** Status shows what takes up space (folders, Docker images and containers) and whether the
    VM's disk has space it does not use yet. Expand claims that space. To make the disk itself larger, use
    Expand VM disk on the host.
11. **NVIDIA driver:** Install picks the desktop or the headless driver by itself and, when Docker is
    installed, lets containers use the card. Update moves to the newest driver that works; Uninstall removes
    the driver and the Docker part. A new driver asks to restart the VM.
12. **No sudo:** lets an account use sudo without typing its password. Run with sudo, it is your account; run
    as root, it shows a checklist of the login accounts.
13. **vm-create (supporting script in `apps/`):** creating, checking and removing the VM. setup-vm runs it
    for you.
14. **vm-disk (supporting script in `apps/`):** disk size and disk space, on the host and in the VM. setup-vm
    runs it for you.
15. **vm-share (supporting script in `apps/`):** the shared folder, on the host and in the VM. setup-vm runs
    it for you.
16. **pve-gpu (supporting script in `apps/`):** the NVIDIA driver. setup-vm runs it for you.
17. **vm-tweaks (supporting script in `apps/`):** Tweaks. setup-vm runs it for you.

## App

```
proxmox
├── /etc/pve/qemu-server/<vmid>.conf
├── /mnt/sec
└── VM
    ├── /mnt/sec
    ├── /etc/fstab
    ├── /var/log/setup-vm.log
    ├── /var/lib/setup-vm
    ├── /etc/systemd/system/setup-vm-resume.service
    ├── /etc/apt/sources.list.d/nvidia-container-toolkit.list
    └── /etc/sudoers.d/90-nopasswd-<user>
```

1. **`<vmid>.conf`:** the VM's settings: cores, memory, disk, graphics card and shared folder.
2. **`/mnt/sec` on the host:** the folder shared with the VM, under the name `sec`. It must exist before Share
   a folder.
3. **`/mnt/sec` in the VM:** the same files as the host folder. Deleting a file here deletes it on the host.
4. **`/etc/fstab`:** the line that mounts `/mnt/sec` at every start. The VM still starts when the share is
   missing.
5. **`setup-vm.log`:** everything the VM menu showed, kept after setup. Safe to delete.
6. **`/var/lib/setup-vm`:** the progress of Full setup, so it can carry on after the restart. Deleted when
   setup ends or fails.
7. **`setup-vm-resume.service`:** runs Full setup again after its restart. It exists only during that
   restart.
8. **`nvidia-container-toolkit.list`:** the package source of the NVIDIA part for Docker, added when Docker
   is installed.
9. **`90-nopasswd-<user>`:** the No sudo rule, one file per account. Turning No sudo off deletes it.
