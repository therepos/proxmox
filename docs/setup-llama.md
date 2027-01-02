## Usage

Sets up a local AI model (llama.cpp) on the GPU VM.

## Structure

```
Local LLM
├── Install
├── Status
├── Pause
├── Test
├── Model
│   ├── Custom GGUF
│   └── Delete a model
├── Settings
│   ├── Load on demand
│   ├── Thinking mode
│   ├── GPU/RAM split
│   └── New API key
├── Update
├── Repair
└── Uninstall
```

- **Install** - driver, model and tuning in 20-40 minutes, about 22 GB. Run it again after a reboot to carry on.
- **Status** - also shows the address, model name and API key for other apps.
- **Pause** - frees the GPU. Resume or a reboot loads the model again.
- **Test** - one tool request, one image, then the speed.
- **Model** - switches to a tested model. If it fails, the previous one runs again.
  - **Custom GGUF** - any Hugging Face model, listing only the files that fit.
  - **Delete a model** - any but the running one.
- **Settings** - how the model runs and the key other apps use.
  - **Load on demand** - on frees the GPU after 15 idle minutes and loads the model again when it is used. Off by default.
  - **Thinking mode** - on is smarter, slower. Off by default.
  - **GPU/RAM split** - a number pins the layers kept on the CPU (more is slower but uses less GPU memory), `a` is automatic.
  - **New API key** - the old one stops at once. Prints the commands that give Hermes the new one.
- **Update** - the newest llama.cpp. Model and settings stay.
- **Repair** - runs Install again and skips finished steps.
- **Uninstall** - asks separately about the settings copy and the models.
- **Commands** - skip the menu: `setup-llama.sh [install -y|status|test|update|pause|resume|uninstall]`
- **Model commands** - list, switch or remove models: `[presets|downloaded|model|new-key|retune]`, `fits <repo>`, `switch <name>`, `switch <repo> <file>`, `remove <name>`
- **Tuning commands** - change how the model runs: `thinking [on|off]`, `on-demand [on|off]`, `split [<n>|auto]`, `extra [<flags>|off]`, `remote [on|off]`

## App

```
VM
├── /opt/llama
│   ├── current
│   ├── releases
│   ├── src
│   └── llama-remote.py
├── /etc/llama
│   ├── env
│   ├── models
│   ├── tuning
│   └── extra
├── /etc/systemd/system
│   ├── llama.service
│   └── llama-remote.service
├── /var/log/llama-setup-tune.log
├── /var/log/setup-llama.log
└── /mnt/sec
    ├── models
    └── apps/llama
        ├── env
        ├── models
        ├── tuning
        └── extra
```

- **current** - the llama.cpp version in use.
- **releases** - the two newest versions.
- **src** - only when llama.cpp was built from source.
- **llama-remote.py** - lets Hermes switch models from chat, after `remote on`.
- **env** - all settings and the API key.
- **models (in /etc/llama)** - models you switched to that are not in the tested list.
- **tuning** - each model's split, speed and image setting.
- **extra** - extra llama-server flags per model.
- **llama.service** - runs the model on port 8080 from boot.
- **llama-remote.service** - runs `llama-remote.py` on port 8081.
- **llama-setup-tune.log, setup-llama.log** - tuning and build logs. Safe to delete.
- **models (in /mnt/sec)** - the downloaded models, one folder each.
- **apps/llama** - a copy of the settings on the host's drive, so a rebuilt VM gets them back.
