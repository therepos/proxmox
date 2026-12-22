## Usage

Creates an Ubuntu VM on the Proxmox host, then sets it up from inside the VM.

## Structure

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

- **VM Setup (first tree)** - the menu on the Proxmox host.
  - **Create VM** - upload an Ubuntu ISO to `local` first. Install Ubuntu from the console, then run this inside the VM.
  - **Change VM memory** - restarts the VM. Keeps at least 4 GB for the host.
  - **Expand VM disk** - adds the GB you choose, without a restart. A disk can only grow.
  - **Share a folder** - shares the host's `/mnt/sec` with the VM and restarts it.
  - **Remove VM** - deletes the VM and its disks for good.
- **VM Setup (second tree)** - the menu inside the VM.
  - **Full setup** - Webmin, disk space, Docker, NVIDIA driver and shared folder. Carries on by itself after a restart.
  - **Mount VirtIO-FS share** - mounts the shared folder at `/mnt/sec`. Share it on the host first.
  - **Disk space** - what takes up space. Expand claims space the disk has but does not use.
  - **NVIDIA driver** - also lets Docker containers use the card. Restart afterwards.
  - **No sudo** - sudo without typing a password.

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

- **qemu-server** - `<vmid>.conf` holds the VM's settings.
- **/mnt/sec** - the same files on the host and in the VM. Deleting one deletes it in both.
- **/etc/fstab** - mounts `/mnt/sec` at every start.
- **setup-vm.log** - what the VM menu showed. Safe to delete.
- **/var/lib/setup-vm, setup-vm-resume.service** - carry on Full setup after its restart.
- **nvidia-container-toolkit.list** - the update source of the NVIDIA part for Docker.
- **sudoers.d** - `90-nopasswd-<user>` is the No sudo rule.
