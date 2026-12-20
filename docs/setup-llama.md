## Usage

Run `setup-llama.sh` inside the GPU VM (Ubuntu or Debian with the NVIDIA GPU passed through), not on
the Proxmox host. Visit [therepos.github.io/proxmox](https://therepos.github.io/proxmox/) for the command.

1. **`install -y`:** installs or repairs everything with no questions. Exits 10 when the VM needs a reboot first.
2. **`presets`:** prints the list of tested models, recommended first, and which one is running or downloaded.
3. **`fits <repo>`:** lists the model files in a Hugging Face repository that fit this VM's GPU and memory.
4. **`switch <name>`:** switches to a tested model by name, or `switch <repo> <file>` to any model file, with
   no questions. If the switch fails, the previous model runs again. Any other model switched to before is
   remembered, so `presets` lists it and `switch` takes its name.
5. **`remote on|off`:** lets Hermes list the models and switch them from chat (`/llm`), through a small service
   on port 8081 that takes the same API key.
6. **Hermes:** the Hermes installer on the Proxmox host runs these commands for you.
7. **Other commands:** `status`, `test`, `update`, `thinking on|off`, `new-key`, `model`, `pause`, `resume` and
   `uninstall` do the same as the menu options. `retune` searches for the running model's GPU/RAM split
   again, and `split <n>` or `split auto` does what Settings > GPU/RAM split does. `extra <flags>` adds
   llama-server flags for the running model (only a fixed list of flags; `extra off` clears them, `extra` shows them).

## Setup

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
│   ├── Turn thinking on
│   ├── GPU/RAM split
│   ├── New API key
│   └── Webmin buttons
├── Update
├── Repair
└── Uninstall
```

1. **Install:** seven steps, each skipped once done: NVIDIA driver, model storage, llama.cpp, model download,
   GPU/RAM split, service and test. Takes 20-40 minutes and downloads about 22 GB. When the new driver needs a
   reboot, it offers to reboot; run it again afterwards and it carries on. When the host's drive is not shared
   into the VM, it asks before putting the model on the VM's own disk. Each downloaded file is checked against
   Hugging Face's size and checksum.
2. **GPU/RAM split:** the install tries settings until the model fits the GPU with the full context, steps
   back to the lowest setting that still fits, and keeps the fastest, each judged on the middle of three speed
   readings. Large lookup tables some models have (Qwen4's per-layer embeddings) stay in RAM. It also checks
   whether image reading fits on the GPU; if not, images are read on the CPU, a few seconds slower. The split
   and the image setting are saved for each model, so switching back to a model reuses them. Qwen4 starts
   pinned at 11. When llama.cpp does not know a new model's type, the install updates llama.cpp once and tries
   again, then stops and says so.
3. **Status:** also shows the address, model name and API key for other apps that use the model.
4. **Pause:** unloads the model to free the GPU for other apps. The option then reads Resume, which loads it
   again; a VM reboot also loads it. Hermes uses its fallback model meanwhile, if one is set.
5. **Test:** sends one tool request and, when the model reads images, one image, then measures the speed.
6. **Model:** lists the tested models. Choosing one downloads it, finds its GPU/RAM split and restarts the
   server; the address and API key stay the same. If anything fails, the previous model runs again. Downloaded
   models stay on disk, so switching back needs no new download.
7. **Custom GGUF:** asks for a Hugging Face repository and lists only the files that fit this VM, with one
   marked recommended. A model split into parts is listed once, by its first part; every part is downloaded.
8. **Delete a model:** deletes a downloaded model other than the running one.
9. **Turn thinking on:** the model thinks before it answers: smarter, but slower. Off is the default. When on,
   the option reads Turn thinking off. Repair and Switch model keep the setting.
10. **GPU/RAM split:** shows the running model's split. A number pins it (layers kept on the CPU: more use less
    GPU memory but run slower), so the tuner never changes it; `a` hands it back to the tuner. The server
    restarts and is tested.
11. **New API key:** replaces the key, and the old one stops working at once. It prints the commands that give
    Hermes the new key on the Proxmox host; Hermes is offline until you run them.
12. **Webmin buttons:** adds Local LLM Pause, Local LLM Resume, Local LLM Status and Local LLM Update under
    Tools > Custom Commands, when Webmin is in the VM. Install adds them too. Update does the same as Update here.
13. **Update:** installs the newest llama.cpp release, keeping the model and settings, then tests it.
14. **Repair:** runs Install again; finished steps are skipped.
15. **Uninstall:** removes the server, its settings and the API key. It asks separately whether to delete the
    settings copy on the host's drive and the model file. Keep both and a reinstall reconnects to Hermes with no
    changes and no new download.
16. **pve-gpu (supporting script in `apps/`):** installs the NVIDIA driver in step 1. setup-llama runs it for
    you.
17. **vm-share (supporting script in `apps/`):** mounts the host's drive at `/mnt/sec` in step 2. setup-llama
    runs it for you.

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
├── /etc/webmin/custom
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

1. **`/opt/llama`:** the llama.cpp program. Without the host's drive, the model goes in `/opt/llama/models`
   instead.
2. **`current`:** points to the llama.cpp version in use.
3. **`releases`:** the two newest prebuilt llama.cpp versions. Older ones are deleted on each update.
4. **`src`:** only when no prebuilt version suits the NVIDIA driver and llama.cpp was built from source.
5. **`llama-remote.py`:** only with `remote on`: lists the models and starts a switch when Hermes asks, after
   checking the API key. It switches only to a model `presets` lists. Install and Repair keep it up to date.
6. **`env`:** all settings: the API key, port, model, context size, GPU/RAM split, speed, thinking and image
   reading. Private file (mode 600).
7. **`models` (in `/etc/llama`):** the models other than the tested ones that this VM switched to, so they can
   be picked again by name.
8. **`tuning`:** each model's GPU/RAM split, speed and image setting, and whether the split is pinned.
9. **`extra`:** extra llama-server flags for a model, set by `extra` or by a fix tried from Hermes. A fix is
   saved only when the model then passes its test.
10. **`llama.service`:** the service `llama` that runs the model on port 8080. It starts with the VM and restarts
    when it fails. It runs as the user who ran sudo, else root.
11. **`llama-remote.service`:** only with `remote on`: runs `llama-remote.py` on port 8081 as root, so it can
    start a switch.
12. **`/etc/webmin/custom`:** the four Webmin buttons, `1790100001.cmd` to `1790100004.cmd`, only when Webmin is
    in the VM.
13. **`llama-setup-tune.log`:** what the GPU/RAM split search tried. Safe to delete.
14. **`setup-llama.log`:** the build log, only when llama.cpp was built from source. Safe to delete.
15. **`/mnt/sec`:** the host's big drive, shared into the VM, so the model and the settings copy survive a VM
    rebuild.
16. **`models`:** one folder per downloaded model, named after it (`qwen4-35b-a3b`), with all its parts and
    its own image-reading file when it has one. Large, and can
    be downloaded again; delete one with Model > Delete a model.
17. **`apps/llama`:** copies of `env`, `models`, `tuning` and `extra` from `/etc/llama`, updated on every change. A rebuilt VM
    gets the same API key, settings and remembered models back, so Hermes keeps working. Private file (mode 600), but anyone with access to the shared
    drive can read it.
