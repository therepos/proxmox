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
│   └── setup-<appname>
│       └── <appname>-<feature>
├── docs
└── scripts
    ├── sync-blocks.sh
    ├── lint.sh
    └── docgen-pages.py
```

- **AGENTS.md** - the rules every script follows.
- **workflows** - on every change, GitHub checks the scripts, rebuilds the script page and deletes merged
   branches.
- **apps** - the scripts.
- **docs** - one readme per setup script.
- **sync-blocks.sh** - keeps the code that several scripts share identical. See Shared blocks below.
- **lint.sh** - checks every script against `AGENTS.md` and fixes what is safe to fix.
- **docgen-pages.py** - builds the script page from the top lines of each script.

## Shared

```
sync-blocks.sh
├── admonition
├── menu
├── shortcut
├── steps
├── autofix
└── root
```

- **sync-blocks.sh** - script with the block `# >>> name` and `# <<< name` gets the same code.
- `--check` reports scripts that differ.
- `lint.sh --fix` runs it too.
- **admonition** - the `[ OK ]` `[WARN]` messages, screen titles and the wrong-machine check. Every script has it.
- **menu** - the one-key menu: `<` back. `>` more. `Esc` main menu. `0` exits.
- **shortcut** - runs the latest version from GitHub.
- **steps** - long installs shown as named steps with one progress line.
- **autofix** - one cron job that keeps folder permissions right.
- **root** - asks for the sudo password and runs on root.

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
- [Proxmox community scripts](https://community-scripts.github.io/ProxmoxVE/)
- [Proxmox helper scripts](https://github.com/tteck/Proxmox)
