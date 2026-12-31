# OmaCursor

**Omarchy themes most of the desktop, but the mouse pointer stays plain black
and white Adwaita. OmaCursor paints the pointer in your theme's colors and
keeps it in step every time you switch themes, live, with no reboot.**

Catppuccin-inspired: the colors follow [Catppuccin's cursors](https://github.com/catppuccin/cursors), and it works with every Omarchy theme.

![OmaCursor on Hackerman: the recolored pointer on an empty workspace](preview.png)

## Install

Paste this into a terminal:

```bash
omarchy plugin add https://github.com/AlxWolfenstein97/omacursor.git --enable
~/.config/omarchy/plugins/io.github.alxwolfenstein97.omacursor/install.sh
```

The second line asks before it adds a Pointer entry to your Appearance menu
and keeps the pointer in step with theme switches. If Pillow
(`python-pillow`, which draws the picker's pictures) or NumPy
(`python-numpy`, which makes recoloring fast) isn't installed yet, it offers
to install them too. Then it paints the pointer for your current theme. Add
`--yes` to answer yes to everything.

## Use it

- **Switch themes as usual.** The pointer picks up the new colors on its own.
- **Pick a look by hand** in **Appearance > Extenders > Pointer**. It's the
  same image picker as Theme and Background, with one picture per installed
  theme showing every pointer shape in that theme's colors.
- **Mix themes.** Pick a different theme there than your desktop's, and the
  pointer keeps it when you change the desktop theme: one whose colors stand
  out more against your wallpapers, say. Pick your desktop's own
  theme again to follow it once more.
- **Go back to stock** with the **Default** picture at the start of the
  picker.

![The picker picture for Hackerman: every pointer shape, recolored](mockup.png)

The inside of the pointer takes the theme's accent color and the outline
takes its background, the way Catppuccin's own cursors are made. If a theme's
accent is too close to its background to see, the outline uses whichever of
the theme's colors stands out most instead.

## Turn it off or remove it

| You want to | Do this |
|-------------|---------|
| Put the stock pointer back | Pick **Default** in the picker, or run `omacursor revert`. It stays stock through theme switches; `omacursor follow` turns it on again |
| Remove OmaCursor completely | `~/.config/omarchy/plugins/io.github.alxwolfenstein97.omacursor/uninstall.sh --yes` |

Removing it puts the stock Adwaita pointer back first.

## Good to know

- **Updating:** `omarchy update` doesn't update plugins; `omarchy plugin
  update` does. So none slips by, the end of `omarchy update` tells you
  (in the terminal and as a notification) when OmaCursor or my other plugins
  have a newer version. It only looks, from a post-update hook at
  `~/.config/omarchy/hooks/post-update.d/io.github.alxwolfenstein97.omacursor-update-notice`.
  `install.sh` asks first (`--yes` counts as yes); the quiet start-up never
  turns it on by itself, and it leaves alone any hook of that name it didn't
  write.
  After updating there's nothing to run: the next theme switch uses the new
  version, and the menu entry and hook refresh at your next login.
Pointers are cached in a lot of places, so a few things lag behind a switch:

- **Some apps keep the old pointer until you leave their window.** Move the
  mouse out of the window and back in.
- **Steam keeps the pointer it started with.** Quit it fully from the tray
  and open it again.
- **Apps started with `sudo` or `pkexec`** keep the pointer from when they
  started.
- **The login screen and boot splash** keep Omarchy's own look. OmaCursor
  only themes your desktop session.
- **Stuck on one shape** (always the arrow, or the busy spinner when nothing
  is loading)? This can happen after a big update or a lot of shell restarts.
  Switch the cursor or desktop theme back and forth once or twice and it
  clears.

If you rarely switch themes, pick one you like and reboot once: then none of
the above comes up.

## Siblings

Same idea for other parts of the desktop, one plugin each:
[Chroma](https://github.com/AlxWolfenstein97/chroma) (GTK apps, matched to
Qt), [OmaBoot](https://github.com/AlxWolfenstein97/omaboot) (the Limine boot
menu), [OmaVT](https://github.com/AlxWolfenstein97/omavt) (the text console),
[OmaOBS](https://github.com/AlxWolfenstein97/omaobs) (OBS Studio),
[OmaOffice](https://github.com/AlxWolfenstein97/omaoffice) (LibreOffice),
[OmaHud](https://github.com/AlxWolfenstein97/omahud) (MangoHud),
[OmaWeb](https://github.com/AlxWolfenstein97/omaweb) (websites),
[OmaSteam](https://github.com/AlxWolfenstein97/omasteam) (Steam) and
[OmaChat](https://github.com/AlxWolfenstein97/omachat) (Discord).
[OmaMenu](https://github.com/AlxWolfenstein97/omamenu) makes long names in the
Omarchy menu scroll. None of them needs another. [Chroma's
README](https://github.com/AlxWolfenstein97/chroma#why-these-plugins-exist-no-reason-left-for-gray)
tells the longer story.

<details>
<summary><strong>How it works</strong> (for marketplace review and the curious)</summary>

### What it writes

- **A link to `omacursor`** in `~/.local/bin`, so the commands below work as
  written. Uninstall removes it.
- **The recolored pointer**, built from the stock Adwaita cursor files that
  Omarchy already has (`adwaita-cursors`; nothing extra is installed), into
  `~/.local/share/icons/Omarchy-a` or `Omarchy-b`. New colors go into the
  slot that isn't in use, because Hyprland caches pointers by theme name:
  reusing one name would keep the old pixels until a reboot. A theme switch
  that keeps the pointer's colors rebuilds and reloads nothing (if something
  else put a stock pointer back meanwhile, it re-points to the slot). A stable `Omarchy`
  symlink points at the active slot. If you already had a real
  `~/.local/share/icons/Omarchy` folder, it's moved to
  `Omarchy-omacursor-prebak` and moved back by `omacursor revert`.
- **Where the pointer theme is set:**
  - `hyprctl setcursor` to the new slot, so the change shows live;
  - `XCURSOR_THEME=Omarchy` (the stable link) in
    `~/.config/hypr/omacursor-envs.lua`, loaded from
    `~/.config/hypr/hyprland.lua` between `-- omacursor:start` markers, and
    in `~/.config/environment.d/99-omacursor.conf`. These are written once and
    left alone after that: Hyprland reloads its whole config when a file it
    reads changes, and a reload drops the screen zoom;
  - `XCURSOR_THEME` and `XCURSOR_SIZE` in the user systemd and D-Bus
    environment;
  - GNOME's `cursor-theme` and `cursor-size` settings, for GTK apps;
  - one line, `gtk-cursor-theme-name=Omarchy`, in `settings.ini` of
    `~/.config/gtk-3.0` and `~/.config/gtk-4.0`, for X11 programs such as
    Steam, which ask GTK first. Nothing else in those files is touched, and
    `omacursor revert` puts back what the line said before.
- **The Appearance menu entry**, between `// omacursor:start` markers. Install
  keeps the Extenders in one order (`Boot Menu`, `Console`, `OBS Studio`, `Office`, `Game Overlay`,
  `Pointer`; [Chroma's README](https://github.com/AlxWolfenstein97/chroma#the-extenders-menu) says why) under a shared lock, and removes leftover rows of siblings
  whose folder was deleted without their uninstaller.
- **A theme-set hook** at `~/.config/omarchy/hooks/theme-set.d/omacursor`,
  marked `# omacursor:managed-hook v1`. A same-named hook from someone else is
  backed up to `omacursor.pre-omacursor.<timestamp>` before it's replaced, and
  left alone on uninstall.
- **Picker pictures** in `~/.cache/omarchy/omacursor/previews/`.

Files are only removed when they carry OmaCursor's markers: generated icon
folders say "OmaCursor recolor" in their `index.theme`.

### Pictures

Each picture is drawn with Pillow: a window on the theme's first wallpaper,
framed by Hyprland's 2 px border in the theme's active-border color (as in
Omarchy 4.6.1's own theme previews), holding every distinct Adwaita shape
recolored with the same map the real pointer uses. They're illustrations,
not captures. Pictures render in parallel and skip themes whose `colors.toml`
and wallpaper haven't changed: reopening with nothing changed takes about
60 ms. Stock themes made for other hardware are left out, as in
`omarchy theme list`.

### Older installs

OmaCursor on Omarchy 4.5 could also theme the SDDM login screen. Omarchy 4.6
uses greetd, so that's gone. One script, `lib/cleanup-legacy-sddm.sh`, clears
away what an old OmaCursor left for SDDM: its sudo rule, root helper, log,
SDDM config and system cursor folders.

No OmaCursor file ever runs as root. The script runs as you; each step that
needs root is one system command (`test`, `grep`, `realpath`, `rm`, `mv`,
`tee`, `rmdir`) handed to `sudo`, on one of the old paths, and only from a
terminal, where sudo can ask for your password.

- **It removes only what is OmaCursor's**: paths that carry its name, and
  shared files and folders only while they carry its marker. What it once
  moved aside (`*.omacursor-prebak`, `*.omacursor-bak`) goes back when its
  place is free, and is never deleted.
- **It looks again after removing**, and reports success only when nothing is
  left.
- **It never touches a folder whose path has a link in it**, so nothing can
  point it somewhere else.
- **Every look proves it ran.** Each one names something that is always
  there (`/`, `/dev/null`) beside what it asks about; an answer without it
  means sudo refused or failed, and then the cleanup counts as still owed,
  never as "nothing left". The answer about the path must be explicit too:
  "not there" only from a plain "No such file or directory", "ours" only
  from a marker count above zero. Any other error means "don't know", and
  nothing is removed on a "don't know".
- **The greeter's folder is cleaned as the greeter.** The old helper handed
  `/var/lib/sddm/.icons` to the `sddm` account, which could swap a folder for
  a link between a look and a change. So every look and change there runs
  as the account that owns that home (`setpriv`, by number, so it works
  after the account is gone). If root owns that home, the folder is left
  alone. Any change that fails keeps the note.
- **Install from a terminal asks for your password** when a cleanup is owed.
  The shell's start-up run never asks sudo for anything: it looks as you and
  prints the command to finish.
- **The shell's start-up run tells you with a notification**, once per login,
  when a cleanup is still owed. Its **Remove it** button opens a terminal that
  finishes the cleanup and asks for your password there.
- **Uninstall may ask for your password.** If the cleanup can't finish,
  uninstall stops with an error and leaves the plugin's files in place, so
  running it again can finish.

A note at `~/.local/state/omarchy/omacursor/sddm-linked` says a cleanup is
still owed. It's deleted only after the root run found nothing left, because
some of those places can't be seen without root: the sudo rules (unless
`sudo -n -l` lists them without a password) and an SDDM home that's still
there count as owed until root has looked. Root's "nothing left" is kept in
`sddm-root-checked` beside the note, so that's asked once; on a box where
sudo wants a password, the interactive install asks for it then. Nothing
writes that wiring any more, so after that only wiring that can be seen
brings the cleanup back.

### Setup, consent and removal

`omarchy plugin add` only copies the code. The menu entry and the hook change
your Omarchy config, so `install.sh` asks first; `--yes` answers yes to both.
When the shell starts, OmaCursor's service only restores what you already
agreed to. Family shortcuts live in Chroma:
`chroma/tools/arm-all-family.sh` sets up every installed sibling, and
`chroma/tools/wipe-all-family.sh` runs each one's `uninstall.sh --yes`.

`uninstall.sh --yes` reverts to stock Adwaita, removes the menu entry, hook,
environment files, icon slots, cache and state, removes Pillow and NumPy only
if this install pulled them in and nothing else needs them, then removes the
plugin (unless a cleanup for an older install, above, couldn't finish).
Without `--yes` it asks about the packages in the terminal. It leaves
a small note at `~/.local/state/omarchy/omacursor/uninstalled` that the next
install reads and deletes; `wipe-all-family.sh --purge-tombstones` removes the
notes too.

`omarchy plugin disable` stops the shell service only: the theme-set hook
keeps syncing the pointer until you uninstall.

### Command line

```sh
omacursor list                 # themes with a colors.toml
omacursor set tokyo-night      # build and apply; pins unless it's the desktop's theme
omacursor follow               # stop pinning, follow the desktop
omacursor sync                 # apply the pin, or the desktop's theme
omacursor revert               # back to stock Adwaita, until follow or a pick
omacursor preview              # draw every picture
omacursor switcher             # open the picker, print the chosen theme
omacursor current              # the theme last applied
bash ~/.config/omarchy/plugins/io.github.alxwolfenstein97.omacursor/check.sh
```

`check.sh` also runs `tests/parity.py`, which checks the Catppuccin themes
against [catppuccin/cursors](https://github.com/catppuccin/cursors) (inside =
accent, outline = base), the outline contrast of every stock theme, and the
colors of a real recolored cursor. CI runs it on every push.

A weekly job also compares the Catppuccin files those checks use with Catppuccin's current cursors (`tests/upstream.txt`), so a change on their side shows up on its own.

### Credits

- GNOME's Adwaita cursors: the shapes.
- [Omarchy](https://omarchy.org/): the theme pipeline, image picker and
  `theme-set` hooks.

</details>

## License

MIT, see [LICENSE](LICENSE).
