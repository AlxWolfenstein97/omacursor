#!/usr/bin/env bash
#
# OmaCursor installer. Safe to re-run: theme-set hook + Appearance menu opt-in (marketplace consent)
# (quiet skips rewrite when // omacursor:start markers already exist).
#
# Flags:
#   --quiet      shell service: restore armed wiring; no package installs
#
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Update notice: asked in a terminal; --yes counts as yes; the quiet start-up
# only restores an earlier yes.
case " $* " in
  *" --quiet "*) "$here/bin/oma-update-notice" --restore io.github.alxwolfenstein97.omacursor >/dev/null 2>&1 || true ;;
  *" --yes "*|*" -y "*) "$here/bin/oma-update-notice" --arm io.github.alxwolfenstein97.omacursor || true ;;
  *) "$here/bin/oma-update-notice" --offer io.github.alxwolfenstein97.omacursor || true ;;
esac
quiet=0
no_pkgs=0
assume_yes=0
for arg in "$@"; do
  case $arg in
    --yes|-y) assume_yes=1 ;;
    --quiet) quiet=1; no_pkgs=1 ;;  # the shell service never installs packages
  esac
done

note() { (( quiet )) || printf 'omacursor: %s\n' "$1"; }
warn() { printf 'omacursor: %s\n' "$1" >&2; }

plugin_id="io.github.alxwolfenstein97.omacursor"
hooks="$HOME/.config/omarchy/hooks/theme-set.d"
state="$HOME/.local/state/omarchy/omacursor"
runtime_dir="${XDG_RUNTIME_DIR:-/tmp}/omarchy-omacursor"
pkgs_stamp="$runtime_dir/pkgs-prompted"

# Tombstone from uninstall. Disable-first in uninstall.sh means a later quiet
# Service run is a re-enable / re-add — clear tombstone + prompt stamps so the
# Appearance menu and package prompts can run again after wipe.
if [[ -f $state/uninstalled ]]; then
  # Per-plugin prompt stamps + shared Pillow claim. Claim survives an ignored
  # claim and would block pillow-only plugins (OmaBoot/OmaVT/OmaOBS) on
  # same-session reinstall — drop it with the tombstone. Shell restart does
  # *not* clear these (XDG_RUNTIME_DIR); only logout/reboot or reinstall.
  rm -f "$state/uninstalled" "$pkgs_stamp"     "$runtime_dir/drm-prompted"     "$state/udev-prompted" "$state/udev-skipped" 2>/dev/null || true
  style_rt="${XDG_RUNTIME_DIR:-/tmp}/omarchy-style-extenders"
  mkdir -p "$style_rt"
  (
    flock 8
    ledger="$style_rt/shared-pkgs-claimed"
    if [[ -f $ledger ]]; then
      grep -vxF python-pillow "$ledger" >"$ledger.tmp" 2>/dev/null || true
      if [[ -s $ledger.tmp ]]; then
        mv -f "$ledger.tmp" "$ledger"
      else
        rm -f "$ledger" "$ledger.tmp"
      fi
    fi
  ) 8>"$style_rt/pkgs.lock"
fi


mkdir -p "$hooks" "$state" "$HOME/.local/share/icons" "$HOME/.config/environment.d"

# --- marketplace consent: Appearance menu / theme-set hook are opt-in -----------
# Quiet Service must not write user config unless previously armed.
# Interactive asks; --yes arms both.
# Only a hook we own grandfathers into armed-*; a foreign file with our name is
# never treated as ours and is backed up before any replacement.

hook_is_ours() {
  local f="$1"
  [[ -f $f ]] || return 1
  grep -qF 'omacursor:managed-hook' "$f" 2>/dev/null && return 0
  # Hooks from releases before the marker.
  grep -qE 'OMACURSOR_PLUGIN_DIR|omacursor-sync' "$f" 2>/dev/null
}

arm_theme_hook=0
arm_style_menu=0
hook_is_ours "$hooks/omacursor" && arm_theme_hook=1
menu_file="${menu_file:-$HOME/.config/omarchy/extensions/omarchy-menu.jsonc}"
[[ -f $menu_file ]] && grep -qF '// omacursor:start' "$menu_file" && arm_style_menu=1
(( assume_yes )) && arm_theme_hook=1
(( assume_yes )) && arm_style_menu=1
[[ -f $state/armed-theme-hook ]] && arm_theme_hook=1
[[ -f $state/armed-style-menu ]] && arm_style_menu=1
if (( ! quiet && ! assume_yes )); then
  if (( ! arm_theme_hook )); then
    printf '%s' "omacursor: install theme-set auto-sync hook? [Y/n] "
    read -r _ans || _ans=
    case ${_ans:-Y} in [nN]|[nN][oO]) arm_theme_hook=0 ;; *) arm_theme_hook=1 ;; esac
  fi
  if (( ! arm_style_menu )); then
    printf '%s' "omacursor: install Appearance → Extenders → Pointer menu entry? [Y/n] "
    read -r _ans || _ans=
    case ${_ans:-Y} in [nN]|[nN][oO]) arm_style_menu=0 ;; *) arm_style_menu=1 ;; esac
  fi
fi
if (( arm_theme_hook )); then touch "$state/armed-theme-hook"; else rm -f "$state/armed-theme-hook"; fi
if (( arm_style_menu )); then touch "$state/armed-style-menu"; else rm -f "$state/armed-style-menu"; fi


chmod 755 "$here"/bin/* "$here/omarchy/theme-set-hook" "$here/check.sh" \
  "$here/install.sh" "$here/uninstall.sh" 2>/dev/null || true

export OMACURSOR_PLUGIN_DIR="$here"

# Packages need sudo. Shared python-pillow claimed under a flock so parallel
# install.sh runs do not each race a Pillow pull. Scan pacman -Q first.
pull_pkgs() {
  local -a missing=()
  local pkg
  local style_rt="${XDG_RUNTIME_DIR:-/tmp}/omarchy-style-extenders"
  local shared_ledger="$style_rt/shared-pkgs-claimed"
  local claim_tmp
  mkdir -p "$style_rt" "$runtime_dir" "$state"

  for pkg in "$@"; do
    pacman -Q "$pkg" &>/dev/null || missing+=("$pkg")
  done

  if ((${#missing[@]})); then
    claim_tmp=$(mktemp)
    (
      flock 8
      local claimed="" line
      [[ -f $shared_ledger ]] && claimed=$(cat "$shared_ledger" 2>/dev/null || true)
      local -a still=()
      for pkg in "${missing[@]}"; do
        if [[ $pkg == python-pillow ]] && grep -qxF python-pillow <<<"$claimed"; then
          continue
        fi
        still+=("$pkg")
        if [[ $pkg == python-pillow ]]; then
          printf '%s\n' python-pillow >>"$shared_ledger"
        fi
      done
      printf '%s\n' "${still[@]}" >"$claim_tmp"
    ) 8>"$style_rt/pkgs.lock"
    mapfile -t missing <"$claim_tmp"
    rm -f "$claim_tmp"
    # drop empty line from mapfile
    local -a cleaned=()
    for pkg in "${missing[@]}"; do
      [[ -n $pkg ]] && cleaned+=("$pkg")
    done
    missing=("${cleaned[@]}")
  fi

  if ((${#missing[@]} == 0)); then
    rm -f "$pkgs_stamp"
    return 0
  fi

  if ! command -v omarchy >/dev/null 2>&1; then
    warn "OmaCursor needs ${missing[*]} for: Appearance → Extenders → Pointer — Adwaita recolor mockups + apply — install manually: pacman -S ${missing[*]}"
    return 1
  fi

  note "OmaCursor needs ${missing[*]} — Appearance → Extenders → Pointer — Adwaita recolor mockups + apply"
  # Inline pkg add (interactive or --yes). Prompts stay in this TTY.
  printf '%s\n' "OmaCursor"
  printf '%s\n' "io.github.alxwolfenstein97.omacursor"
  printf '%s\n' "Appearance → Extenders → Pointer — Adwaita recolor mockups + apply"
  printf '%s\n' "────────────────────────────────"
  printf '%s\n' "Needs to install (sudo / pacman) — only packages missing on this system:"
  for pkg in "${missing[@]}"; do
    case $pkg in
      python-pillow) printf '  • %s — %s\n' "$pkg" 'draw Cursors carousel mockups' ;;
      python-numpy) printf '  • %s — %s\n' "$pkg" 'fast Adwaita fill→outline remaps' ;;
      *) printf '  • %s\n' "$pkg" ;;
    esac
  done
  printf '%s\n' "────────────────────────────────"
  printf '%s\n' ""
  if omarchy pkg add "${missing[@]}"; then
    mkdir -p "$state"
    local pkg
    for pkg in "${missing[@]}"; do
      grep -qxF "$pkg" "$state/pkgs-installed" 2>/dev/null \
        || printf '%s\n' "$pkg" >>"$state/pkgs-installed"
    done
    rm -f "$pkgs_stamp"
    return 0
  fi
  warn "OmaCursor could not install: ${missing[*]}"
  return 1
}




# Pillow draws Appearance carousel mockups; numpy vectorizes Adwaita fill→outline
# remaps (mockups + apply). Install both before warming / first sync.
# Adwaita cursors come with Omarchy already; we recolor those (no cursor pkg).
# Interactive / --yes: pkg add in this TTY. Quiet Service skips pkgs (no_pkgs).
if (( ! no_pkgs )); then
  pull_pkgs python-pillow python-numpy || true
fi
if [[ ! -d /usr/share/icons/Adwaita/cursors ]]; then
  warn "Adwaita cursors missing (Omarchy normally ships them) — OmaCursor cannot recolor until they are present"
fi

# ------------------------------------------------------------------- theme hook
if (( arm_theme_hook )); then
  if [[ -f $hooks/omacursor ]] && ! hook_is_ours "$hooks/omacursor"; then
    backup="$hooks/omacursor.pre-omacursor.$(date +%Y%m%d%H%M%S)"
    cp -p "$hooks/omacursor" "$backup"
    note "backed up foreign hook → $backup"
  fi
  install -m 755 "$here/omarchy/theme-set-hook" "$hooks/omacursor"
  note "hook: $hooks/omacursor"
else
  # Disarmed: drop our old hook, but never delete a file someone else wrote.
  if hook_is_ours "$hooks/omacursor"; then rm -f "$hooks/omacursor"; fi
  note "theme-set hook skipped — run install.sh again to add it"
fi

if (( arm_style_menu )); then
# ------------------------------------------------------------------------ menu
# Extenders share omarchy-menu.jsonc — flock so parallel Services don't
# clobber each other. Interactive: always install-menu. Quiet: only if our
# markers are absent (no rewrite/normalize every boot). Refresh only when written.
menu_lock="$HOME/.local/state/omarchy/style-extenders/menu.lock"
menu_sha="$HOME/.local/state/omarchy/style-extenders/menu.sha"
menu_file="$HOME/.config/omarchy/extensions/omarchy-menu.jsonc"
mkdir -p "$(dirname "$menu_lock")"
(
  flock 9
  # Scrub Extender rows for siblings removed via plugin remove (no uninstall.sh).
  scrubbed=0
  scrub_out=$(python3 - <<'ORPHANSCRUB' || true
from pathlib import Path
import re
menu = Path.home() / ".config/omarchy/extensions/omarchy-menu.jsonc"
if not menu.is_file():
    raise SystemExit(0)
plugins = Path.home() / ".config/omarchy/plugins"
pairs = [
    ("omacursor", "io.github.alxwolfenstein97.omacursor"),
    ("omaobs", "io.github.alxwolfenstein97.omaobs"),
    ("omaboot", "io.github.alxwolfenstein97.omaboot"),
    ("omavt", "io.github.alxwolfenstein97.omavt"),
    ("omahud", "io.github.alxwolfenstein97.omahud"),
    ("omaoffice", "io.github.alxwolfenstein97.omaoffice"),
    # Retired; an old row may outlive a deleted OmaTTY folder.
    ("omatty", "io.github.alxwolfenstein97.omatty"),
]
text = menu.read_text(encoding="utf-8")
orig = text
for marker, pid in pairs:
    if (plugins / pid).is_dir():
        continue
    start, end = f"// {marker}:start", f"// {marker}:end"
    if start not in text:
        continue
    text = re.sub(re.escape(start) + r".*?" + re.escape(end) + r"\n?", "", text, flags=re.S)
if not re.search(r'"appearance\.extenders\.[^"]+"', text):
    text = re.sub(r'^[ \t]*"appearance\.extenders"[ \t]*:[ \t]*\{[^\n]*\},[ \t]*\n?', '', text, flags=re.M)
if text != orig:
    menu.write_text(text, encoding="utf-8")
    print("scrubbed-orphan-style-menus")
ORPHANSCRUB
  )
  [[ $scrub_out == *scrubbed-orphan-style-menus* ]] && scrubbed=1
  write_menu=1
  # A pre-4.5 install still carries its old style.* row inside the marker
  # block, so marker presence alone is not enough: rewrite once after an
  # upgrade until the new Appearance → Extenders key is there.
  if (( quiet )) && [[ -f $menu_file ]] && grep -qF '// omacursor:start' "$menu_file" \
     && grep -qF '"appearance.extenders.cursor"' "$menu_file" \
     && grep -qF '"label": "Pointer"' "$menu_file"; then
    write_menu=0
  fi
  if (( write_menu )); then
    "$here/bin/omacursor" install-menu
    if [[ -f $menu_file ]]; then
      new_sha=$(sha256sum "$menu_file" 2>/dev/null | awk '{print $1}')
      old_sha=$(cat "$menu_sha" 2>/dev/null || true)
      if [[ -n $new_sha && $new_sha != "$old_sha" ]]; then
        printf '%s\n' "$new_sha" >"$menu_sha"
        if command -v omarchy-shell >/dev/null 2>&1; then
          stamp="$HOME/.local/state/omarchy/style-extenders/menu.refresh"
          do_refresh=1
          if (( quiet )) && [[ -f $stamp ]]; then
            now=$(date +%s)
            then=$(stat -c %Y "$stamp" 2>/dev/null || echo 0)
            if (( now - then < 3 )); then
              do_refresh=0
            fi
          fi
          if (( do_refresh )); then
            touch "$stamp"
            omarchy-shell -q omarchy.menu refresh >/dev/null 2>&1 || true
            # Quiet Service installs need rescan too — otherwise Extender rows
            # (esp. OBS) stay invisible until a manual shell restart.
            omarchy-shell -q shell rescanPlugins >/dev/null 2>&1 || true
          fi
        fi
      fi
    fi
  fi
  if (( scrubbed && ! write_menu )); then
    if [[ -f $menu_file ]]; then
      new_sha=$(sha256sum "$menu_file" 2>/dev/null | awk '{print $1}')
      old_sha=$(cat "$menu_sha" 2>/dev/null || true)
      if [[ -n $new_sha && $new_sha != "$old_sha" ]]; then
        printf '%s\n' "$new_sha" >"$menu_sha"
      fi
    fi
    if command -v omarchy-shell >/dev/null 2>&1; then
      stamp="$HOME/.local/state/omarchy/style-extenders/menu.refresh"
      touch "$stamp"
      omarchy-shell -q omarchy.menu refresh >/dev/null 2>&1 || true
      omarchy-shell -q shell rescanPlugins >/dev/null 2>&1 || true
    fi
  fi
) 9>"$menu_lock"
else
  note "Appearance menu skipped — run install.sh again to add it"
fi
if (( ! quiet )); then
  note "Appearance → Extenders → Pointer is live; if the row is missing, run: omarchy-shell shell rescanPlugins"
fi

# ----------------------------------------------------------- initial apply/sync
# Interactive always syncs. Quiet: one-shot if we have never synced on this
# machine (fresh plugin add), then the theme-set hook keeps cursors in step.
if command -v omarchy >/dev/null 2>&1; then
  if (( ! quiet )) || { [[ ! -f $state/synced ]] && (( arm_theme_hook )); }; then
    if "$here/bin/omacursor-sync" --quiet >/dev/null 2>&1; then
      touch "$state/synced"
      note "synced cursors to current Omarchy palette"
    else
      warn "initial sync skipped (no current theme yet?)"
    fi
  fi
else
  warn "omarchy not on PATH; run 'omacursor sync' after your next theme set"
fi

# ------------------------------------------------------------ old SDDM wiring
# OmaCursor for Omarchy 4.5 could theme the SDDM login screen through a root
# helper. lib/cleanup-legacy-sddm.sh retires what that left behind; it alone
# names those paths and decides when its note is deleted (only after root has
# confirmed that nothing is left). It runs as you and hands single system
# commands to sudo, only with --ask from a terminal; without that it only
# looks, and prints the command to finish.
legacy=("$here/lib/cleanup-legacy-sddm.sh" --retire "$state/sddm-linked")
if [[ -n ${OMACURSOR_LEGACY_ROOT:-} ]]; then legacy+=(--root "$OMACURSOR_LEGACY_ROOT"); fi

# The shell's start-up run has no terminal to print that command in, so it
# says it with a notification, once per login, the way Omarchy announces
# pending migrations: the card stays until it is clicked or closed, and a
# click opens a terminal that finishes the cleanup and asks for the password
# there.
legacy_remind() {
  local stamp="$runtime_dir/legacy-reminded" word
  local -a finish=()
  if [[ -e $stamp ]] || ! command -v omarchy-notification-send >/dev/null 2>&1; then
    return 0
  fi
  # Omarchy's terminal launcher joins its words into one shell line: quote each.
  for word in bash "${legacy[@]}" --ask; do
    finish+=("$(printf '%q' "$word")")
  done
  omarchy-notification-wait >/dev/null 2>&1 || true
  if omarchy-notification-send --app-name OmaCursor -u normal --sticky --transient -g "󰇀" \
    "OmaCursor has an old cleanup pending" \
    "Checking for Omarchy 4.5 login-screen leftovers needs your password." \
    --action "Remove it" omarchy-launch-floating-terminal-with-presentation \
    --with "${finish[@]}" >/dev/null 2>&1; then
    { mkdir -p "$runtime_dir" && : >"$stamp"; } 2>/dev/null || true
  fi
  return 0
}

if (( ! quiet )); then
  # In a terminal, ask: a box where sudo wants a password can only be checked
  # this way, and root's answer is kept, so this is asked once.
  bash "${legacy[@]}" --ask || true
elif bash "${legacy[@]}" >/dev/null; then
  :
elif (( $? == 1 )); then
  # Exit 1: a cleanup is still owed and root was not to be had without asking.
  legacy_remind
fi

# Warm mockups once on interactive install — not on every shell-start --quiet.
if (( ! quiet )); then
  (
    "$here/bin/omacursor" preview >/dev/null 2>&1 || true
  ) &
fi
if command -v omarchy >/dev/null 2>&1; then
  omarchy plugin enable "$plugin_id" >/dev/null 2>&1 || true
fi

# The command on your PATH, as the README uses it. A omacursor link that isn't
# ours is left alone.
mkdir -p "$HOME/.local/bin"
if [[ ! -e $HOME/.local/bin/omacursor || $(readlink "$HOME/.local/bin/omacursor") == "$here/bin/omacursor" ]]; then
  ln -sfn "$here/bin/omacursor" "$HOME/.local/bin/omacursor"
fi

note "done — Appearance > Extenders > Pointer, or 'omacursor switcher'"
exit 0
