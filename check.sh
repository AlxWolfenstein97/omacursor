#!/usr/bin/env bash
# Lightweight self-check for OmaCursor.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fail=0
pass() { printf 'ok  %s\n' "$1"; }
bad()  { printf 'FAIL %s\n' "$1"; fail=1; }

[[ -x $here/bin/omacursor ]] || bad "omacursor not executable"
[[ -x $here/bin/omacursor-switcher ]] || bad "omacursor-switcher not executable"
[[ -x $here/lib/cleanup-legacy-sddm.sh ]] || bad "legacy SDDM cleanup script not executable"
[[ -f $here/manifest.json ]] || bad "manifest.json missing"
[[ -f $here/lib/omacursor.py ]] || bad "lib/omacursor.py missing"
[[ -d /usr/share/icons/Adwaita/cursors ]] && pass "adwaita-cursors present" || bad "adwaita-cursors present"

# Real Omarchy, saved before the fixture below replaces OMARCHY_PATH.
real_omarchy="${OMARCHY_PATH:-/usr/share/omarchy}"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# Applying talks to the running session (pointer, GTK settings, the user
# environment). Stand-ins keep this check off the desktop it runs on.
mkdir -p "$tmp/session-bin"
for c in hyprctl systemctl dbus-update-activation-environment omarchy-shell; do
  printf '#!/bin/sh\nexit 0\n' >"$tmp/session-bin/$c"
  chmod +x "$tmp/session-bin/$c"
done
# gsettings remembers the pointer name, so the check can see what was applied.
cat >"$tmp/session-bin/gsettings" <<STUB
#!/bin/sh
[ "\$3" = cursor-theme ] || exit 0
case \$1 in
  get) cat "$tmp/session-cursor" 2>/dev/null ;;
  set) printf "'%s'\n" "\$4" >"$tmp/session-cursor" ;;
esac
STUB
chmod +x "$tmp/session-bin/gsettings"
export PATH="$tmp/session-bin:$PATH"
mkdir -p "$tmp/themes/fixture" "$tmp/icons" "$tmp/state" "$tmp/cache" \
  "$tmp/.config/omarchy/themes" "$tmp/.config/omarchy/extensions" \
  "$tmp/.config/hypr" "$tmp/.config/environment.d" \
  "$tmp/.config/gtk-3.0" "$tmp/.local/state/omarchy/current"
# GTK 3 has a file with the user's own pointer in it; GTK 4 has none yet.
gtk3="$tmp/.config/gtk-3.0/settings.ini" gtk4="$tmp/.config/gtk-4.0/settings.ini"
printf '# chroma:managed\n[Settings]\ngtk-theme-name=mine\ngtk-cursor-theme-name = Bibata\n\n[Other]\ngtk-cursor-theme-name=x\n' >"$gtk3"
cp "$gtk3" "$tmp/gtk3.before"

mkdir -p "$tmp/adwaita/cursors"
for name in default pointer text progress; do
  src="/usr/share/icons/Adwaita/cursors/$name"
  if [[ -L $src ]]; then
    ln -s "$(readlink "$src")" "$tmp/adwaita/cursors/$name"
  elif [[ -f $src ]]; then
    cp -a "$src" "$tmp/adwaita/cursors/$name"
  fi
done
for name in left_ptr arrow; do
  src="/usr/share/icons/Adwaita/cursors/$name"
  [[ -e $src ]] || continue
  if [[ -L $src ]]; then
    ln -sf "$(readlink "$src")" "$tmp/adwaita/cursors/$name"
  else
    cp -a "$src" "$tmp/adwaita/cursors/$name" 2>/dev/null || true
  fi
done

cat >"$tmp/themes/fixture/colors.toml" <<'EOF'
mode = "dark"
accent = "#FF3D9A"  # a note after the value
background = "#0B0618"
foreground = "#F2E8FF"
dark_background = "#070412"
darker_background = "#04020C"
lighter_background = "#1A1030"
muted = "#5A4A78"
selection = "#2A1848"
bright_foreground = "#FFFFFF"
red = "#FF3355"
green = "#3DFF9A"
yellow = "#FFD400"
blue = "#5B7CFF"
magenta = "#FF3D9A"
cyan = "#00E8FF"
EOF

ln -s "$tmp/themes/fixture" "$tmp/.config/omarchy/themes/fixture"
printf 'fixture\n' >"$tmp/.local/state/omarchy/current/theme.name"
printf -- '-- Learn how to configure Hyprland\nrequire("hypr.autostart")\n' >"$tmp/.config/hypr/hyprland.lua"
printf '{}\n' >"$tmp/.config/omarchy/extensions/omarchy-menu.jsonc"

export OMACURSOR_HOME="$tmp"
export OMACURSOR_PLUGIN_DIR="$here"
export OMARCHY_PATH="$tmp"
export OMACURSOR_ICONS_DIR="$tmp/icons"
export OMACURSOR_STATE_DIR="$tmp/state"
export OMACURSOR_CACHE_DIR="$tmp/cache"
export OMACURSOR_ADWAITA="$tmp/adwaita/cursors"

if [[ -d $real_omarchy/themes/catppuccin ]]; then
  if out=$(env -u OMACURSOR_ADWAITA python3 "$here/tests/parity.py" "$real_omarchy" "$here/lib" "$tmp/parity" 2>&1); then
    pass "cursor colors match Catppuccin's cursors, outline contrast holds ($(grep -c '^ok' <<<"$out") checks)"
  else
    grep '^FAIL' <<<"$out" || printf '%s\n' "$out" | tail -5
    bad "cursor parity"
  fi
else
  printf 'skip cursor parity (no Omarchy at %s)\n' "$real_omarchy"
fi

if "$here/bin/omacursor" set fixture --quiet; then
  pass "set fixture"
else
  bad "set fixture"
fi

slot1=$(cat "$tmp/state/slot" 2>/dev/null || true)
[[ -n $slot1 ]] && pass "slot written ($slot1)" || bad "slot written"
[[ -d $tmp/icons/$slot1/cursors ]] && pass "wrote slot cursors" || bad "wrote slot cursors"
[[ -L $tmp/icons/Omarchy ]] && pass "stable Omarchy symlink" || bad "stable Omarchy symlink"
[[ "$(cat "$tmp/state/current")" == "fixture" ]] && pass "state current" || bad "state current"
grep -q 'omacursor-envs' "$tmp/.config/hypr/hyprland.lua" && pass "hypr require" || bad "hypr require"
grep -q '"XCURSOR_THEME", "Omarchy"' "$tmp/.config/hypr/omacursor-envs.lua" && pass "hypr envs name the stable link" || bad "hypr envs name the stable link"
grep -qx 'XCURSOR_THEME=Omarchy' "$tmp/.config/environment.d/99-omacursor.conf" && pass "environment.d names the stable link" || bad "environment.d names the stable link"
# X11 programs such as Steam take the pointer from GTK's settings.ini.
[[ $(<"$gtk3") == $'# chroma:managed\n[Settings]\ngtk-theme-name=mine\ngtk-cursor-theme-name=Omarchy\n\n[Other]\ngtk-cursor-theme-name=x' ]] \
  && pass "GTK 3 names the pointer, the rest of the file stays" || bad "GTK 3 settings.ini: $(<"$gtk3")"
[[ $(cat "$gtk4" 2>/dev/null) == $'[Settings]\ngtk-cursor-theme-name=Omarchy' ]] \
  && pass "GTK 4 names the pointer in a new file" || bad "GTK 4 settings.ini"
gtk_before=$(stat -c '%i %Y' "$gtk3" "$gtk4")
# Hyprland reloads its config when a file it reads is written (resetting
# the screen zoom), so later switches must leave both files untouched.
hypr_before=$(stat -c '%i %Y' "$tmp/.config/hypr/omacursor-envs.lua" "$tmp/.config/hypr/hyprland.lua")

if [[ -f $tmp/icons/$slot1/cursors/default ]]; then
  python3 - <<PY && pass "xcursor magic" || bad "xcursor magic"
from pathlib import Path
import os
slot = Path(os.environ["OMACURSOR_STATE_DIR"], "slot").read_text().strip()
p = Path(os.environ["OMACURSOR_ICONS_DIR"]) / slot / "cursors/default"
assert p.read_bytes()[:4] == b"Xcur"
PY
else
  bad "xcursor magic"
fi

# Same colors again: nothing rebuilt or reloaded, the live slot stays.
if "$here/bin/omacursor" set fixture --quiet; then
  slot2=$(cat "$tmp/state/slot")
  [[ $slot1 == "$slot2" ]] && pass "same colors keep the live slot ($slot2)" || bad "same colors rebuilt ($slot1 → $slot2)"
  # Something else put stock Adwaita back: the same colors re-apply the slot.
  echo "'Adwaita'" >"$tmp/session-cursor"
  "$here/bin/omacursor" set fixture --quiet
  [[ $(cat "$tmp/session-cursor") == "'$slot2'" ]] && pass "same colors put the pointer back after Adwaita" || bad "pointer left on Adwaita"
  [[ $(stat -c '%i %Y' "$tmp/.config/hypr/omacursor-envs.lua" "$tmp/.config/hypr/hyprland.lua") == "$hypr_before" ]] \
    && pass "a switch leaves Hyprland's config files untouched" \
    || bad "a switch rewrote Hyprland's config files"
  [[ $(stat -c '%i %Y' "$gtk3" "$gtk4") == "$gtk_before" ]] \
    && pass "a switch leaves GTK's settings.ini untouched" || bad "a switch rewrote GTK's settings.ini"
  # An install from before this line existed gets it without a color change.
  sed -i '/^gtk-cursor-theme-name=Omarchy/d' "$gtk4"
  "$here/bin/omacursor" set fixture --quiet
  grep -qx 'gtk-cursor-theme-name=Omarchy' "$gtk4" && pass "same colors still add the GTK line" || bad "same colors skip the GTK line"
  blanks=$(awk '/omacursor:end/{f=1;next} f&&/^[[:space:]]*$/{n++;next} f{exit} END{print n+0}' "$tmp/.config/hypr/hyprland.lua")
  [[ $blanks -le 1 ]] && pass "no blank lines pile up after the block ($blanks)" || bad "blank lines pile up after the block ($blanks)"
else
  bad "second set"
fi

# Theme mixing: a different theme pins; the desktop's own theme or `follow` unpins.
mkdir -p "$tmp/.config/omarchy/themes/second"
sed 's/^accent = .*/accent = "#33CC66"/' "$tmp/themes/fixture/colors.toml" >"$tmp/.config/omarchy/themes/second/colors.toml"
"$here/bin/omacursor" set second --quiet
[[ $(cat "$tmp/state/pin" 2>/dev/null) == second ]] && pass "picking another theme pins it" || bad "picking another theme pins it"
# New colors go into the other slot, then the name flips (live-reload contract).
slot3=$(cat "$tmp/state/slot")
[[ $slot3 != "$slot2" ]] && pass "new colors flip the slot ($slot2 → $slot3)" || bad "new colors flip the slot ($slot2 → $slot3)"
"$here/bin/omacursor" sync --quiet
[[ $("$here/bin/omacursor" current) == second ]] && pass "desktop sync keeps the pin" || bad "desktop sync keeps the pin"
"$here/bin/omacursor" set default --quiet
"$here/bin/omacursor" sync --quiet
[[ $(cat "$tmp/state/pin" 2>/dev/null) == default && ! -L $tmp/icons/Omarchy ]] && pass "the Default tile pins stock Adwaita" || bad "the Default tile pins stock Adwaita"
"$here/bin/omacursor" set fixture --quiet
[[ ! -e $tmp/state/pin ]] && pass "picking the desktop theme unpins" || bad "picking the desktop theme unpins"
"$here/bin/omacursor" set second --quiet
"$here/bin/omacursor" follow --quiet
[[ ! -e $tmp/state/pin && $("$here/bin/omacursor" current) == fixture ]] && pass "follow unpins and catches up" || bad "follow unpins and catches up"
"$here/bin/omacursor" set second --quiet
rm -r "$tmp/.config/omarchy/themes/second"
"$here/bin/omacursor" sync --quiet
[[ ! -e $tmp/state/pin && $("$here/bin/omacursor" current) == fixture ]] && pass "a removed pinned theme falls back to the desktop" || bad "a removed pinned theme falls back to the desktop"

if "$here/bin/omacursor" preview fixture >/dev/null; then
  [[ -f $tmp/cache/previews/fixture.png ]] && pass "preview png" || bad "preview png"
else
  bad "preview fixture"
fi

if "$here/bin/omacursor" install-menu >/dev/null; then
  menu="$tmp/.config/omarchy/extensions/omarchy-menu.jsonc"
  grep -q 'appearance.extenders.cursor' "$menu" \
    && pass "menu entry" || bad "menu entry"
  grep -q '"appearance.extenders"' "$menu" \
    && pass "menu parent" || bad "menu parent"
else
  bad "menu entry"
fi

# Hardware-only stock theme gate: Omarchy hides built-ins for other machines
# (anduril-bluechip is ARM-only). The pickers must not offer it on x86 while
# still keeping a user-installed theme that carries the same hardware file.
stock="${OMARCHY_PATH}/themes"
mkdir -p "$stock/stock-ok" "$stock/arm-only" "$tmp/.config/omarchy/themes/user-arm-only"
for theme_dir in "$stock/stock-ok" "$stock/arm-only" "$tmp/.config/omarchy/themes/user-arm-only"; do
  cp "$tmp/.config/omarchy/themes/fixture/colors.toml" "$theme_dir/colors.toml"
done
printf 'anduril,bluechip\n' >"$stock/arm-only/hardware"
printf 'anduril,bluechip\n' >"$tmp/.config/omarchy/themes/user-arm-only/hardware"
listed=$("$here/bin/omacursor" list)
grep -qx 'stock-ok' <<<"$listed" && pass "stock theme listed" || bad "stock theme listed"
grep -qx 'user-arm-only' <<<"$listed" && pass "user hardware theme kept" || bad "user hardware theme kept"
grep -qx 'arm-only' <<<"$listed" && bad "stock hardware theme hidden" || pass "stock hardware theme hidden"

if command -v omarchy >/dev/null 2>&1; then
  if omarchy plugin validate "$here" >/dev/null 2>&1; then
    pass "omarchy plugin validate"
  else
    bad "omarchy plugin validate"
  fi
fi

# Old SDDM wiring (Omarchy 4.5): one script removes it, only what OmaCursor
# made, and its note is deleted only after a removal that left nothing behind.
# Run on copies of the system paths, so nothing here needs root.
if out=$(bash "$here/tests/legacy-sddm.sh" "$here" 2>&1); then
  if grep -q '^skip' <<<"$out"; then
    printf '%s\n' "$out"
  else
    pass "old SDDM wiring: removal, ownership and retry ($(grep -c '^ok' <<<"$out") checks)"
  fi
else
  grep '^FAIL' <<<"$out" || printf '%s\n' "$out" | tail -5
  bad "old SDDM wiring"
fi
# Only that script may call sudo or pkexec.
! grep -v '^[[:space:]]*#' "$here/install.sh" "$here/uninstall.sh" "$here/lib/omacursor.py" \
  "$here/omarchy/theme-set-hook" "$here"/bin/* \
  | grep -Eq '\b(sudo|pkexec)[[:space:]]+(-[A-Za-z]+[[:space:]]+)*[A-Za-z"$]' \
  && pass "no sudo or pkexec call outside lib/cleanup-legacy-sddm.sh" \
  || bad "sudo or pkexec is called outside lib/cleanup-legacy-sddm.sh"
# And that script never hands a script to root: sudo runs single system
# commands there, pkexec not at all.
! grep -v '^[[:space:]]*#' "$here/lib/cleanup-legacy-sddm.sh" \
  | grep -Eq '\bpkexec\b|\bsudo\b[^#]*\b(bash|sh|self|source)\b' \
  && pass "the cleanup never runs a script as root" \
  || bad "the cleanup hands a script to sudo or pkexec"


# Revert/uninstall must only remove OmaCursor-owned files and icon trees.
"$here/bin/omacursor" revert --quiet
[[ ! -e $tmp/.config/environment.d/99-omacursor.conf ]] \
  && pass "revert removes owned environment.d" || bad "revert leaves owned environment.d"
[[ ! -e $tmp/.config/hypr/omacursor-envs.lua ]] \
  && pass "revert removes owned hypr envs" || bad "revert leaves owned hypr envs"
[[ $(<"$gtk3") == "$(sed 's/ = Bibata/=Bibata/' "$tmp/gtk3.before")" ]] \
  && pass "revert puts the user's own GTK pointer back" || bad "revert: GTK 3 settings.ini: $(<"$gtk3")"
[[ ! -e $gtk4 && ! -e $tmp/state/gtk-cursor-prior.json ]] \
  && pass "revert removes the GTK file it made" || bad "revert left GTK 4 settings.ini"
"$here/bin/omacursor-sync" --quiet
[[ ! -L $tmp/icons/Omarchy && ! -e $tmp/state/slot ]] \
  && pass "revert holds through a theme switch" || bad "a theme switch undid revert"
"$here/bin/omacursor" follow --quiet
[[ -L $tmp/icons/Omarchy && $("$here/bin/omacursor" current) == fixture ]] \
  && pass "follow turns it on again" || bad "follow left it off"
"$here/bin/omacursor" revert --quiet

printf 'XCURSOR_THEME=Adwaita\n' >"$tmp/.config/environment.d/99-omacursor.conf"
mkdir -p "$tmp/icons/Omarchy"
printf '[Icon Theme]\nName=User Omarchy\n' >"$tmp/icons/Omarchy/index.theme"

"$here/bin/omacursor" set fixture --quiet
[[ -L $tmp/icons/Omarchy ]] && pass "set replaces stable name with symlink" \
  || bad "set does not replace stable name with symlink"
[[ -d $tmp/icons/Omarchy-omacursor-prebak ]] \
  && pass "set preserves pre-existing icon tree" \
  || bad "set deletes pre-existing icon tree"

# Simulate a user replacing the generated env file after install.
printf 'XCURSOR_THEME=Adwaita\n' >"$tmp/.config/environment.d/99-omacursor.conf"

# And picking another pointer for GTK by hand.
sed -i 's/^gtk-cursor-theme-name=Omarchy/gtk-cursor-theme-name=Later/' "$gtk3"
"$here/bin/omacursor" revert --quiet
grep -qx 'gtk-cursor-theme-name=Later' "$gtk3" && pass "revert keeps a GTK pointer chosen since" || bad "revert undid a GTK pointer chosen since"
[[ -f $tmp/.config/environment.d/99-omacursor.conf ]] \
  && pass "revert keeps unowned environment.d" \
  || bad "revert deletes unowned environment.d"
[[ -d $tmp/icons/Omarchy && ! -L $tmp/icons/Omarchy ]] \
  && pass "revert restores pre-existing icon tree" \
  || bad "revert loses pre-existing icon tree"

# uninstall.sh must remove only OmaCursor-owned files/trees. Its old SDDM
# wiring step looks at an empty copy of the system paths, never at this
# machine; that copy is refused as root, so root skips this part.
if (( EUID == 0 )); then
  printf 'skip uninstall ownership test (running as root)\n'
else
  mkdir -p "$tmp/bin" "$tmp/no-old-wiring"
  for c in omarchy gsettings systemctl hyprctl omarchy-shell pacman sudo pkexec; do
    printf '#!/bin/sh\nexit 0\n' >"$tmp/bin/$c"
    chmod +x "$tmp/bin/$c"
  done
  sddm_home="$tmp/sddm-home"
  mkdir -p "$sddm_home/.config/environment.d" \
    "$sddm_home/.config/omarchy/hooks/theme-set.d" \
    "$sddm_home/.local/share/icons/Omarchy-a/cursors" \
    "$sddm_home/.local/share/icons/Omarchy-b/cursors"
  printf '#!/bin/sh\n# another project owns this name\n' \
    >"$sddm_home/.config/omarchy/hooks/theme-set.d/omacursor"
  printf '# Generated by OmaCursor (io.github.alxwolfenstein97.omacursor); do not edit by hand.\nXCURSOR_THEME=Omarchy\n' \
    >"$sddm_home/.config/environment.d/99-omacursor.conf"
  printf '[Icon Theme]\nComment=OmaCursor recolor of Adwaita — owned\n' \
    >"$sddm_home/.local/share/icons/Omarchy-a/index.theme"
  printf 'Xcur' >"$sddm_home/.local/share/icons/Omarchy-a/cursors/left_ptr"
  printf '[Icon Theme]\nName=User tree\n' \
    >"$sddm_home/.local/share/icons/Omarchy-b/index.theme"
  printf 'Xcur' >"$sddm_home/.local/share/icons/Omarchy-b/cursors/left_ptr"

  if OMACURSOR_HOME="$sddm_home" \
    OMACURSOR_ICONS_DIR="$sddm_home/.local/share/icons" \
    OMACURSOR_LEGACY_ROOT="$tmp/no-old-wiring" \
    HOME="$sddm_home" PATH="$tmp/bin:$PATH" "$here/uninstall.sh" >/dev/null 2>&1; then
    pass "uninstall exits clean"
  else
    bad "uninstall exits clean"
  fi
  [[ ! -e "$sddm_home/.config/environment.d/99-omacursor.conf" ]] \
    && pass "uninstall removes owned environment.d" \
    || bad "uninstall removes owned environment.d"
  [[ ! -d "$sddm_home/.local/share/icons/Omarchy-a" ]] \
    && pass "uninstall removes owned icon tree" \
    || bad "uninstall removes owned icon tree"
  [[ -d "$sddm_home/.local/share/icons/Omarchy-b" ]] \
    && pass "uninstall keeps unowned icon tree" \
    || bad "uninstall keeps unowned icon tree"
  [[ -f "$sddm_home/.config/omarchy/hooks/theme-set.d/omacursor" ]] \
    && pass "uninstall keeps foreign same-name hook" \
    || bad "uninstall deletes foreign same-name hook"
fi


# Every message names the menu row by its real label.
label=$(grep -oE '"label": "[^"]+"' "$here/lib/omacursor.py" | grep -v Extenders | head -1 | cut -d'"' -f4)
stale=$(grep -rhoE 'Extenders (→|>) [A-Za-z]+( [A-Z][a-z]+)?' "$here" --include=*.sh --include=*.md --include=*.py --include=*.qml \
  | sed -E 's/Extenders (→|>) //' | sort -u | grep -vxF "$label" || true)
[[ -n $label && -z $stale ]] && pass "messages name the menu row \"$label\"" || bad "messages name the menu row \"$label\", not: ${stale//$'\n'/, }"

if (( fail )); then
  echo "omacursor check: FAILED"
  exit 1
fi
echo "omacursor check: all good"
exit 0
