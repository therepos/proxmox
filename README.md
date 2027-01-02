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
├── sites
├── scripts
│   ├── sync-codes.sh
│   ├── lint.sh
│   ├── lint-indent.py
│   ├── lint-readme.py
│   └── docgen-pages.py
└── tests
```

- **AGENTS.md** - the rules every script follows.
- **workflows** - on every change, GitHub checks the scripts, rebuilds the script page and deletes merged branches.
- **apps** - the scripts.
- **docs** - one readme per setup script, and one for the sites.
- **sites** - public pages Cloudflare publishes on every change, such as the Hermes privacy policy.
- **sync-codes.sh** - script with the block `# >>> name` and `# <<< name` gets the same code.
- **lint.sh** - checks every script against `AGENTS.md` and fixes what is safe to fix.
- **lint-indent.py** - checks that text beside messages lines up under them.
- **lint-readme.py** - checks that every readme follows the format of this one.
- **docgen-pages.py** - builds the script page from the top lines of each script.
- **tests** - run parts of the scripts against stand-in commands, on every change; nothing real is touched.

## Shared

```
sync-codes.sh
├── admonition
├── menu
├── question
├── shortcut
├── steps
├── autofix
└── root
```
- **admonition** - the `[ OK ]` `[WARN]` messages, screen titles and the wrong-machine check.
- **menu** - the one-key menu: `<` back. `>` more. `Esc` main menu. `0` exits.
- **question** - a typed answer, with `<` back and `Esc` main menu under it.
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
- [setup-firefly3](docs/setup-firefly3.md)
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
- [sites](docs/sites.md)
- [Proxmox community scripts](https://community-scripts.github.io/ProxmoxVE/)
- [Proxmox helper scripts](https://github.com/tteck/Proxmox)
