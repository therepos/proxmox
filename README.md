## Usage

Visit [therepos.github.io/proxmox](https://therepos.github.io/proxmox/) for script commands.

## Structure

```
proxmox
├── AGENTS.md
├── CLAUDE.md
├── .github
│   └── workflows
├── apps
├── docs
└── scripts
    ├── sync-blocks.sh
    ├── lint.sh
    └── docgen-pages.py
```

1. **`AGENTS.md`:** the rules every script follows, for people and AI agents. `CLAUDE.md` only points to it.
2. **`workflows`:** on every change, GitHub checks the scripts, rebuilds the script page and deletes merged
   branches.
3. **`apps`:** the scripts. `setup-*` installs an app and `report-*` prints a report; you run these. The
   others (`pve-*`, `vm-*`, `hermes-*`, `llama-*`) are supporting scripts that a setup script runs for you.
4. **`docs`:** one readme per setup script.
5. **`sync-blocks.sh`:** keeps the code that several scripts share identical. See Shared blocks below.
6. **`lint.sh`:** checks every script against `AGENTS.md` and fixes what is safe to fix.
7. **`docgen-pages.py`:** builds the script page from the top lines of each script.

## Shared blocks

```
sync-blocks.sh
├── admonition
├── menu
├── shortcut
├── steps
├── autofix
└── root
```

1. **Why:** each script must run on its own straight from GitHub, so it can't load code from another
   file. Code that several scripts need is pasted into each one, between `# >>> name` and `# <<< name`.
2. **How:** the master copy of each block lives in `sync-blocks.sh`. Edit it there and run the script,
   and every script with that block gets the same code. `--check` only reports scripts that differ.
   `lint.sh --fix` runs it too.
3. **`admonition`:** the `[ OK ]` `[WARN]` messages, screen titles and the wrong-machine check. Every script has it.
4. **`menu`:** the one-key menu. The same keys work on every screen: `<` or Left arrow goes back,
   `>` or Right arrow shows more, Esc goes to the main menu and `0` exits.
5. **`shortcut`:** Settings > Shortcut, a command that runs the latest version from GitHub.
6. **`steps`:** long installs shown as named steps with one progress line.
7. **`autofix`:** one cron job that keeps folder permissions right. pve-smb and setup-hermes each add
   their own rule to it.
8. **`root`:** run by a user who is not root, the script asks for the sudo password and runs itself
   again as root.

## References

- [setup-recovery](docs/setup-recovery.md)
- [setup-claudeubuntu](docs/setup-claudeubuntu.md)
- [setup-cloudflared](docs/setup-cloudflared.md)
- [setup-docker](docs/setup-docker.md)
- [setup-filebrowser](docs/setup-filebrowser.md)
- [setup-firefly](docs/setup-firefly.md)
- [setup-gitlab](docs/setup-gitlab.md)
- [setup-hermes](docs/setup-hermes.md)
- [setup-immich](docs/setup-immich.md)
- [setup-kasm](docs/setup-kasm.md)
- [setup-llama](docs/setup-llama.md)
- [setup-portainer](docs/setup-portainer.md)
- [setup-pve](docs/setup-pve.md)
- [setup-tailscale](docs/setup-tailscale.md)
- [setup-vm](docs/setup-vm.md)
- [setup-webmin](docs/setup-webmin.md)

## Resources

- [Proxmox community scripts](https://community-scripts.github.io/ProxmoxVE/)
- [Proxmox helper scripts](https://github.com/tteck/Proxmox)
