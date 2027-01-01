# Log

Problems solved, newest first, so the reasoning can be revisited.

1. **Entry:** `## yyyy-mm-dd · <what was solved> (#<PR>)`, then numbered points for Problem, Fix and Watch for.
2. **Scope:** a problem that took a decision to solve. Routine feature work stays in the PR history.
3. **When:** added in the same PR as the fix.

## 2027-01-01 · Mail could reach any company set as Hermes' fallback (#345)

1. **Problem:** the owner's Gmail action items job asks the local model and, when that fails, whatever fallback Hermes has. That was a model on OpenRouter, so mail could go to a company nobody had picked for it. The job is a script Hermes wrote on the server, not in this repo.
2. **Fix:** Update runs `hermes-models mail-job`, which replaces only the parts that choose and ask the model: Anthropic first, the local model as backup, nobody else. The old script stays beside it as `.bak`. Cheap and uncensored models come from Venice and are only a `/model` choice; neither steps in by itself.
3. **Watch for:** a script that looks different is left alone and Update says so. Mail read in a chat goes to the model that chat uses. Venice's privacy and tool support are read from its own model list, not tested.

## 2027-01-01 · Hermes took minutes to answer (#344)

1. **Problem:** one reply took 14.5 minutes. The chat had run since 22 December, so the local model read 48,000 tokens for each question, and a summary of the old part, made with thinking on, took 12 minutes on a server that answers one request at a time. Hermes' own daily reset (`session_reset`) no longer does anything in current versions.
2. **Fix:** a cloud model as main, chosen under Models > Main. Summaries run without thinking, replies show while they are written, and our own plugin `daily-chat` starts a fresh chat with the first message after 4:00. Hermes' plugin list has one for the last, but it is a stranger's code with access to every message, so a few lines of our own do it.
3. **Watch for:** `daily-chat` calls a function inside Hermes (`_handle_reset_command`), checked with version 1.1.2. If an update renames it, the chat simply goes on and the log says so. That the summary held up the reply is read from the log's times, not measured.

## 2027-01-01 · Menus had no icons with KasmVNC off (#343)

1. **Problem:** with Selkies making the screen alone, the XFCE menus showed no icons and the plain theme. Selkies keeps its own copy of the desktop's settings by default and, for that, puts the account's `~/.config` in front of `/etc/xdg`. XFCE then reads the account's saved file, which holds only empty entries, as the system defaults, so Ubuntu's real defaults (icon theme, pictures in menus) never arrive. The test before the switch checked speed, the keyring and the app, not the look.
2. **Fix:** the desktop service of Selkies alone runs with `--quarantine-xdg=off`, so its desktop reads the same settings as under KasmVNC. Update brings an older service up to date: it asks before restarting the desktop, and otherwise the new service runs from the next restart.
3. **Watch for:** checked on a copy of Ubuntu 26.04 by the settings XFCE hands out (icon theme, theme, menu pictures), not by eye: that copy has no icon theme installed. Settings changed in the desktop are now shared by both ways of running it.

## 2027-01-01 · Switches still opened a screen of their own in the deeper menus (#337)

1. **Problem:** the rule that a switch flips in place was applied to the top menus, and lint only saw on/off rows written straight into a menu call. Deeper down, GitHub repositories (Recovery), Token watchdog (Kasm), Thinking (llama.cpp) and CPU power saving still opened a Turn on / Turn off screen, submenus closed after one action, and an empty answer could end the whole script.
2. **Fix:** every menu of every script was followed to its end: switches are one on/off row, submenus stay open until Back, and a cancelled question shows its own menu again. therepos/windows got the same rule (`Read-Footer -Stay`).
3. **Watch for:** lint now refuses a switch that opens a menu, rows named Turn on or Turn off, and on/off rows built in a list that stop. An action that picks from a list and then prints a result still needs `menu_pause`, which lint cannot see.

## 2027-01-01 · The Claude desktop lagged over the tunnel (#338)

1. **Problem:** KasmVNC sends a picture of every changed area and does not slow down when the path cannot carry it. On a 6 Mbit/s path it showed 2 to 11 frames a second and fell 2 to 12 seconds behind; its settings only trade one fault for another (#335, #336).
2. **Fix:** Selkies shows the same screen at a second address, port 8445: video, steered to what the path carries. Same pages and path: 38 to 53 frames a second, about 0.1 s behind. KasmVNC stays as the fallback, and the Claude app is untouched.
3. **Watch for:** measured with a browser as the app on a copy of Ubuntu 26.04, not with the Claude app through the real tunnel. Two viewers open at once resize the shared screen to the last one's window. Update does not add Selkies to an older install, as it needs the password: Install does.

## 2027-01-01 · Scroll detection made the Claude desktop choppy (#336)

1. **Problem:** #335 turned scroll detection on in Balanced after measuring data only. It showed about 4 times fewer frames of a scroll, and under a page that moves by itself (Telegram's falling snow) the stream fell to 3 frames a second with stale picture and missing typed letters.
2. **Fix:** Balanced is back without scroll detection, as before #335. Choose the mode again under Settings to apply it.
3. **Watch for:** measure frames and picture faults, not only data, and test with a page that moves. Without scroll detection the same pages take 15 to 22 Mbit/s at 2560x1300, so the lag over a tunnel is still open.

## 2026-12-31 · The Claude desktop lagged in Balanced stream mode (#335)

1. **Problem:** Balanced had scroll detection off, so every scroll resent the whole chat as pictures: 14.4 Mbit/s on a page laid out like the Claude app at 2560x1300, too much for a tunnel.
2. **Fix:** scroll detection is on in every mode. The same scroll takes 0.6 Mbit/s and a streaming reply 1.0 instead of 2.8, with the picture quality unchanged. Choose the mode again under Settings to apply it. Undone by #336.
3. **Watch for:** KasmVNC's H.264 video is no way out: 1.5.2 cannot open its encoder with Ubuntu 26.04's FFmpeg 8, ignores the mode a browser asks for while the panel is ignored, and sent more data than pictures on 24.04. A pointer moved by anything but the viewer's own mouse can leave copies in a scrolled area.

## 2026-12-31 · An updated GPU driver kept Immich down (#332)

1. **Problem:** the NVIDIA driver was updated on disk while the kernel still held the old one, so nvidia-persistenced could not start. Docker then refused the GPU container, and compose left the rest of Immich down.
2. **Fix:** Install and Update check the GPU first and start Immich on the CPU when it does not work; a service brings the GPU part back after the restart. Status and Report GPU name the cause.
3. **Watch for:** the driver is meant to be held back from automatic updates (`hold_driver_auto_updates`); what updated it here is not known.

## 2026-12-30 · A stopped script could keep its caller waiting (#327)

1. **Problem:** the turning line runs beside the script and checked with `kill -0` that the script was alive. That also answers yes for an ended script whose caller still reads its output, so a Webmin button could wait for ever. A script that ignores TERM while it cleans up never got rid of its line either.
2. **Fix:** the line looks at `/proc/<pid>/exe`, which is gone as soon as the script ends, and is stopped with KILL.
3. **Watch for:** nothing may rely on the line's own clean-up; `busy_done` clears it.

## 2026-12-30 · Waits without a live line in a dozen scripts (#325)

1. **Problem:** `info "Restarting X..."` prints once and then nothing moves, so a slow wait looks stuck. Turning such lines live in place would have drawn over questions and command output that follow them.
2. **Fix:** `working "X..."` draws the live line until the next message, installs run as counted steps, and commands under a wait are silent. Lint refuses an `info` that ends in dots.
3. **Watch for:** `set -e` is off inside a function run as `step ... || fail`, so its commands need `|| return 1`. Kasm's installer prints its passwords; they are hidden before the step log.

## 2026-12-30 · Update Hermes still had no live count in Webmin (#324)

1. **Problem:** the live line is drawn only on the button's own pipe. Four scripts send their output through a `tee` of their own for the log, so theirs is another pipe. The test called the update function alone and missed it.
2. **Fix:** the shared `log_to` replaces every hand-made `tee` and moves the live line to the new pipe; lint rejects a `tee` of a script's own. The test now runs the whole script through a button.
3. **Watch for:** a script that logs ends before its last lines are out, so a button's exit code can come before them; `live.pl` allows for that.

## 2026-12-30 · No live count in Webmin buttons (#323)

1. **Problem:** a Webmin page can only grow, so a line redrawn with `\r` came out as a new line each time. Buttons therefore had no turning `/`, only `still working  0:15` every 15 s, and each script and repo drew progress its own way.
2. **Fix:** a button's output goes through `live.pl`, which prints each redraw as HTML and lets CSS show the last one only. The live line is now the same in a terminal, in Webmin and in therepos/windows.
3. **Watch for:** existing buttons change after one click on Update Commands on each machine. The page needs a browser from 2024 or later (CSS `:has`).

## 2026-12-30 · Remote Control failed on Claude Ubuntu updates (#322)

1. **Problem:** the `claude-rc` service ran Remote Control on Claude Code's terminal sign-in, which had ended. The Claude app on the same VM has a sign-in of its own and serves Remote Control itself.
2. **Fix:** the service is gone; the app does it alone. Update removes the service where the app is installed and points Webmin's Update ClaudeUbuntu button at the desktop service, which it now looks for.
3. **Watch for:** remote access stops while the app is closed. It opens again with the desktop, on every boot.

## 2026-12-25 · Scheduled backups ran nothing and reported success (#292)

1. **Problem:** since the rename to `setup-recovery.sh` (#236) the timer and plug-in units held `printf %s`. In a unit `%s` is systemd's name for the user's shell, so the unit ran an empty shell and ended well: no backup, no email, nothing in History.
2. **Fix:** the units say `printf %%s`, and every start of the script rewrites units that differ from today's text. A test expands the written units as systemd does.
3. **Watch for:** a broken unit cannot fetch its own fix, so open Recovery once on each machine. Any `%` in a unit file is written `%%`.

## 2026-12-21 · Lint failed on main after every web edit (#275)

1. **Problem:** a script edited on `main` in the browser kept its old `SCRIPT_VERSION`, so lint failed and emailed each time. Lint only fixed PR branches. A PR merged with an out-of-date version failed the same way.
2. **Fix:** lint now commits the safe fixes (`SCRIPT_VERSION`, bootstrap line, shared blocks) to `main` as `github-actions[bot]`, then starts a lint run and a script page build for that commit. An email now means a problem `--fix` cannot repair.
3. **Watch for:** pull before pushing to `main` from a clone, as the bot may have added a commit.
