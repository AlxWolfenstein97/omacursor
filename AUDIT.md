# OmaCursor audit

The "trust nothing" pass: each claim in the README was read against the code
and tried on a real Omarchy 4.6 box. Where they disagreed, the code or the
README was fixed. This file says what was checked, how, and how to check it
again. `./check.sh` covers everything marked *(check.sh)*.

Last pass: 2026-12-18, OmaCursor 1.1.42.

## What it touches

| Where | What |
|---|---|
| `~/.local/share/icons/Omarchy-a`, `Omarchy-b`, `Omarchy` (link) | the recolored pointer, two slots |
| `~/.config/hypr/omacursor-envs.lua` + a marked line in `hyprland.lua` | `XCURSOR_THEME=Omarchy`, written once |
| `~/.config/environment.d/99-omacursor.conf` | the same, for uwsm/systemd |
| user systemd + D-Bus environment, GNOME cursor settings | the live pointer for new apps and GTK |
| the Appearance menu entry, the theme-set hook | install |
| old SDDM wiring from Omarchy 4.5 (`/etc/sudoers.d`, `/usr/local/lib/omacursor`, `/var/lib/sddm/.icons`, …) | removed, never written |

## Checked

- **Two slots are needed.** Hyprland caches pointers by theme name, so each
  switch uses the other slot's name. The extra hop through Adwaita before
  each `setcursor` wasn't needed and is gone (1.1.38). Checked by capturing
  the pointer itself (`grim -c`) in Catppuccin and Latte.
- **No Hyprland reloads.** Hyprland reloads its whole config when a file it
  reads is written, and a reload drops the screen zoom. Before 1.1.38 every
  theme switch rewrote two such files. Now they're written only when their
  content changes *(check.sh)*. Checked live: the zoom stays at 1.5 through
  every plugin's hook.
- **`hyprland.lua` stays tidy.** Each old switch left one more blank line
  behind (399 on the test box). The block now goes in and out cleanly, and
  older files are repaired *(check.sh)*.
- **Root.** No OmaCursor file runs as root *(check.sh)*. The legacy cleanup
  runs as you and asks sudo only for single system commands (find, grep,
  realpath, rm, mv, tee, rmdir, setpriv), only from a terminal.
- **Every look proves it ran, and says something explicit.** "Not there" only
  from "No such file or directory", "ours" only from a marker count above
  zero. Anything else is "don't know", and nothing is removed on a "don't
  know" (`tests/legacy-sddm.sh`, with stand-ins for each kind of failure).
- **The greeter's folder is cleaned as the greeter**, through `setpriv`,
  because the old helper gave that tree to the `sddm` account. A failed
  change keeps the note. `tests/greeter-e2e.sh` runs it as real root in a
  throwaway container (CI); the 1.1.41 code fails it.
- **Menu names.** Every message names the row by its real label, "Pointer"
  *(check.sh)*.

Reviewed by the marketplace (HANCORE, omarchy-plugin-marketplace #14120);
each finding is fixed in its own release, with a test that fails on the code
before it.

## How to check again

1. `./check.sh` and `bash tests/legacy-sddm.sh "$PWD"`
2. `podman run --rm -v "$PWD":/src:ro,Z docker.io/library/archlinux:latest bash /src/tests/greeter-e2e.sh`
3. Zoom in (Super+Ctrl+Z), run every theme-set hook: the zoom stays.
4. Switch Catppuccin ↔ Latte: the pointer changes color without a restart.
