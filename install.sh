#!/usr/bin/env bash
#
# OmaCursor installer. Safe to re-run: theme-set hook + Appearance menu opt-in (marketplace consent)
# (quiet skips rewrite when // omacursor:start markers already exist).
#
# Flags:
#   --quiet      shell service: restore armed wiring; no package installs
#                (sudo on a TTY — arm-all / interactive; pkexec otherwise)
#
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
quiet=0
no_pkgs=0
with_style_menu=0
with_theme_hook=0
arm_all=0
assume_yes=0
for arg in "$@"; do
  case $arg in
    --with-style-menu) with_style_menu=1 ;;
    --with-theme-hook) with_theme_hook=1 ;;
    --arm-all) arm_all=1 ;;
    --yes|-y) assume_yes=1; arm_all=1 ;;
    --quiet) quiet=1; no_pkgs=1 ;;  # Service: no package installs; arm-all / interactive own deps
    --no-pkgs) no_pkgs=1 ;;
  esac
done

note() { (( quiet )) || printf 'omacursor: %s\n' "$1"; }
warn() { printf 'omacursor: %s\n' "$1" >&2; }

# Prefer sudo on a real TTY (arm-all / interactive) so the password lands in
# the same terminal. pkexec needs a working polkit agent — brittle in VMs / SSH.
elevate() {
  if { [[ -t 0 ]] || [[ -t 1 ]]; } && command -v sudo >/dev/null 2>&1; then
    sudo "$@"
  elif command -v pkexec >/dev/null 2>&1; then
    pkexec "$@"
  elif command -v sudo >/dev/null 2>&1; then
    sudo "$@"
  else
    return 127
  fi
}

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
# Interactive asks; --with-style-menu / --with-theme-hook / --arm-all force.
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
(( with_theme_hook || arm_all )) && arm_theme_hook=1
(( with_style_menu || arm_all )) && arm_style_menu=1
[[ -f $state/armed-theme-hook ]] && arm_theme_hook=1
[[ -f $state/armed-style-menu ]] && arm_style_menu=1
if (( ! quiet && ! assume_yes )); then
  if (( ! arm_theme_hook )); then
    printf '%s' "omacursor: install theme-set auto-sync hook? [Y/n] "
    read -r _ans || _ans=
    case ${_ans:-Y} in [nN]|[nN][oO]) arm_theme_hook=0 ;; *) arm_theme_hook=1 ;; esac
  fi
  if (( ! arm_style_menu )); then
    printf '%s' "omacursor: install Appearance → Extenders → Cursor menu entry? [Y/n] "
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
    warn "OmaCursor needs ${missing[*]} for: Appearance → Extenders → Cursor — Adwaita recolor mockups + apply — install manually: pacman -S ${missing[*]}"
    return 1
  fi

  note "OmaCursor needs ${missing[*]} — Appearance → Extenders → Cursor — Adwaita recolor mockups + apply"
  # Inline pkg add (interactive or --yes). Prompts stay in this TTY.
  printf '%s\n' "OmaCursor"
  printf '%s\n' "io.github.alxwolfenstein97.omacursor"
  printf '%s\n' "Appearance → Extenders → Cursor — Adwaita recolor mockups + apply"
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
  note "theme-set hook skipped — run: $here/tools/install-theme-hook.sh"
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
    ("omatty", "io.github.alxwolfenstein97.omatty"),
    ("omahud", "io.github.alxwolfenstein97.omahud"),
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
     && grep -qF '"appearance.extenders.cursor"' "$menu_file"; then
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
  note "Appearance menu skipped — run: $here/tools/install-style-menu.sh"
fi
if (( ! quiet )); then
  note "Appearance → Extenders → Cursor is live; if the row is missing, run: omarchy-shell shell rescanPlugins"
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

# ----------------------------------------------------------- legacy SDDM migration
# Omarchy 4.6 default is greetd; old SDDM cursor wiring is unsupported.
# One-off, ownership-aware cleanup: revoke/remove only OmaCursor-owned artifacts.
# Never hangs in --quiet; prints manual command if privileges are unavailable.
legacy_sddm_artifacts=()
[[ -f $state/sddm-linked ]] && legacy_sddm_artifacts+=("$state/sddm-linked")
[[ -e /etc/sudoers.d/omacursor_sddm ]] && legacy_sddm_artifacts+=(/etc/sudoers.d/omacursor_sddm)
[[ -e /etc/sudoers.d/omacursor-sddm ]] && legacy_sddm_artifacts+=(/etc/sudoers.d/omacursor-sddm)
[[ -e /usr/local/lib/omacursor ]] && legacy_sddm_artifacts+=(/usr/local/lib/omacursor)
[[ -e /etc/sddm.conf.d/99-omacursor.conf ]] && legacy_sddm_artifacts+=(/etc/sddm.conf.d/99-omacursor.conf)
[[ -e /etc/sddm/omacursor-hyprland.lua ]] && legacy_sddm_artifacts+=(/etc/sddm/omacursor-hyprland.lua)
[[ -f /usr/share/icons/Omarchy/.omacursor-owned || -f /var/lib/sddm/.icons/default/cursors/.omacursor-owned || -f /usr/share/icons/default/cursors/.omacursor-owned ]] && legacy_sddm_artifacts+=(owned-sddm-icon-state)
if [[ -L /usr/share/icons/Adwaita/cursors ]]; then
  _adw_target=$(readlink /usr/share/icons/Adwaita/cursors 2>/dev/null || true)
  case "$_adw_target" in
    /usr/share/icons/Omarchy/*|/usr/share/icons/Omarchy|Omarchy|Omarchy/*) legacy_sddm_artifacts+=(adwaita-omarchy-link) ;;
  esac
fi
[[ -d /usr/share/icons/Adwaita/cursors.omacursor-stock ]] && legacy_sddm_artifacts+=(/usr/share/icons/Adwaita/cursors.omacursor-stock)
if ((${#legacy_sddm_artifacts[@]} > 0)); then
  note "legacy SDDM cursor wiring detected (unsupported on Omarchy 4.6) — removing OmaCursor-owned artifacts"
  sddm_cleanup='
      set -u
      ok=0

      omarchy_owned=0
      if [[ -f /usr/share/icons/Omarchy/.omacursor-owned ]] \
        || { [[ -f /usr/share/icons/Omarchy/index.theme ]] \
          && grep -q "OmaCursor recolor" /usr/share/icons/Omarchy/index.theme 2>/dev/null; }; then
        omarchy_owned=1
      fi

      adwaita_omarchy_link=0
      if [[ -L /usr/share/icons/Adwaita/cursors ]]; then
        target=$(readlink /usr/share/icons/Adwaita/cursors 2>/dev/null || true)
        case "$target" in
          /usr/share/icons/Omarchy/*|/usr/share/icons/Omarchy|Omarchy|Omarchy/*) adwaita_omarchy_link=1 ;;
        esac
      fi

      if (( omarchy_owned )); then
        rm -rf /usr/share/icons/Omarchy || ok=1
        if [[ -d /usr/share/icons/Omarchy.omacursor-prebak && ! -e /usr/share/icons/Omarchy ]]; then
          mv /usr/share/icons/Omarchy.omacursor-prebak /usr/share/icons/Omarchy || ok=1
        fi
      fi

      if [[ -f /usr/share/icons/default/cursors/.omacursor-owned ]]; then
        rm -rf /usr/share/icons/default/cursors || ok=1
        if [[ -d /usr/share/icons/default/cursors.omacursor-prebak && ! -e /usr/share/icons/default/cursors ]]; then
          mv /usr/share/icons/default/cursors.omacursor-prebak /usr/share/icons/default/cursors || ok=1
        fi
        rm -f /usr/share/icons/default/.omacursor-cursors-owned || ok=1
      fi

      # Only touch Adwaita wiring when it still points at Omarchy cursor wiring.
      if (( adwaita_omarchy_link )); then
        rm -f /usr/share/icons/Adwaita/cursors || ok=1
        if [[ -d /usr/share/icons/Adwaita/cursors.omacursor-stock && ! -e /usr/share/icons/Adwaita/cursors ]]; then
          mv /usr/share/icons/Adwaita/cursors.omacursor-stock /usr/share/icons/Adwaita/cursors || ok=1
        fi
      fi

      if [[ -f /usr/share/icons/default/index.theme.omacursor-bak && -f /usr/share/icons/default/index.theme ]] \
        && grep -qE "Generated by OmaCursor|Managed by OmaCursor|OmaCursor" /usr/share/icons/default/index.theme 2>/dev/null; then
        cp -f /usr/share/icons/default/index.theme.omacursor-bak /usr/share/icons/default/index.theme || ok=1
        rm -f /usr/share/icons/default/index.theme.omacursor-bak || ok=1
      fi

      if [[ -f /var/lib/sddm/.icons/default/cursors/.omacursor-owned ]]; then
        rm -rf /var/lib/sddm/.icons/default/cursors || ok=1
        if [[ -d /var/lib/sddm/.icons/default/cursors.omacursor-prebak && ! -e /var/lib/sddm/.icons/default/cursors ]]; then
          mv /var/lib/sddm/.icons/default/cursors.omacursor-prebak /var/lib/sddm/.icons/default/cursors || ok=1
        fi
        rm -f /var/lib/sddm/.icons/default/index.theme 2>/dev/null || true
        rmdir /var/lib/sddm/.icons/default 2>/dev/null || true
        rmdir /var/lib/sddm/.icons 2>/dev/null || true
      fi
      rm -f /var/lib/sddm/.icons/default/.omacursor-owned || ok=1

      if [[ -f /etc/sddm.conf.d/99-omacursor.conf ]] \
        && grep -qE "Generated by OmaCursor|Managed by OmaCursor" /etc/sddm.conf.d/99-omacursor.conf 2>/dev/null; then
        rm -f /etc/sddm.conf.d/99-omacursor.conf || ok=1
      fi
      if [[ -f /etc/sddm/omacursor-hyprland.lua ]] \
        && grep -qE "Generated by OmaCursor|Managed by OmaCursor" /etc/sddm/omacursor-hyprland.lua 2>/dev/null; then
        rm -f /etc/sddm/omacursor-hyprland.lua || ok=1
      fi
      rm -f /etc/sudoers.d/omacursor_sddm /etc/sudoers.d/omacursor-sddm || ok=1
      rm -f /var/log/omacursor-sddm.log 2>/dev/null || true
      rm -rf /usr/local/lib/omacursor || ok=1

      # Do not report success unless the privileged grant/helper are gone.
      [[ ! -e /etc/sudoers.d/omacursor_sddm ]] || ok=1
      [[ ! -e /etc/sudoers.d/omacursor-sddm ]] || ok=1
      [[ ! -e /usr/local/lib/omacursor ]] || ok=1
      exit "$ok"
  '

  root_artifacts=0
  for pth in /etc/sudoers.d/omacursor_sddm /etc/sudoers.d/omacursor-sddm /usr/local/lib/omacursor /etc/sddm.conf.d/99-omacursor.conf /etc/sddm/omacursor-hyprland.lua /usr/share/icons/Omarchy/.omacursor-owned /var/lib/sddm/.icons/default/cursors/.omacursor-owned /usr/share/icons/default/.omacursor-cursors-owned /usr/share/icons/default/cursors/.omacursor-owned /usr/share/icons/Adwaita/cursors.omacursor-stock; do
    [[ -e $pth || -L $pth ]] && root_artifacts=1 && break
  done
  if (( ! root_artifacts )) && [[ -L /usr/share/icons/Adwaita/cursors ]]; then
    _adw_target=$(readlink /usr/share/icons/Adwaita/cursors 2>/dev/null || true)
    case "$_adw_target" in
      /usr/share/icons/Omarchy/*|/usr/share/icons/Omarchy|Omarchy|Omarchy/*) root_artifacts=1 ;;
    esac
  fi

  cleaned=0
  if (( root_artifacts )); then
    if command -v sudo >/dev/null 2>&1 && sudo -n bash -c "$sddm_cleanup" >/dev/null 2>&1; then
      cleaned=1
    fi
  else
    cleaned=1
  fi

  if (( cleaned )); then
    rm -f "$state/sddm-linked" 2>/dev/null || true
    (( quiet )) || note "removed legacy SDDM wiring (owned artifacts only)"
  else
    warn "legacy SDDM wiring detected but not removed automatically (no passwordless sudo). Manual cleanup: sudo $here/uninstall.sh --yes"
  fi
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

note "done — Appearance > Extenders > Cursor, or '$here/bin/omacursor switcher'"
exit 0
