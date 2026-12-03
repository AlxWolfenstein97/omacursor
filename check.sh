#!/usr/bin/env bash
# Lightweight self-check for OmaCursor.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fail=0
pass() { printf 'ok  %s\n' "$1"; }
bad()  { printf 'FAIL %s\n' "$1"; fail=1; }

[[ -x $here/bin/omacursor ]] || bad "omacursor not executable"
[[ -x $here/bin/omacursor-switcher ]] || bad "omacursor-switcher not executable"
[[ -x $here/bin/omacursor-sync-sddm ]] || bad "omacursor-sync-sddm not executable"
[[ -x $here/bin/omacursor-link-sddm ]] || bad "omacursor-link-sddm not executable"
[[ -f $here/manifest.json ]] || bad "manifest.json missing"
[[ -f $here/lib/omacursor.py ]] || bad "lib/omacursor.py missing"
[[ -d /usr/share/icons/Adwaita/cursors ]] && pass "adwaita-cursors present" || bad "adwaita-cursors present"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/themes/fixture" "$tmp/icons" "$tmp/state" "$tmp/cache" \
  "$tmp/.config/omarchy/themes" "$tmp/.config/omarchy/extensions" \
  "$tmp/.config/hypr" "$tmp/.config/environment.d" \
  "$tmp/.local/state/omarchy/current"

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
accent = "#FF3D9A"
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
grep -q "$slot1" "$tmp/.config/hypr/omacursor-envs.lua" && pass "hypr envs slot" || bad "hypr envs slot"
grep -q "$slot1" "$tmp/.config/environment.d/99-omacursor.conf" && pass "environment.d" || bad "environment.d"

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

# Second set must flip the slot name (live-reload contract)
if "$here/bin/omacursor" set fixture --quiet; then
  slot2=$(cat "$tmp/state/slot")
  [[ $slot1 != "$slot2" ]] && pass "slot flipped ($slot1 → $slot2)" || bad "slot flipped ($slot1 → $slot2)"
else
  bad "second set"
fi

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

if command -v omarchy >/dev/null 2>&1; then
  if omarchy plugin validate "$here" >/dev/null 2>&1; then
    pass "omarchy plugin validate"
  else
    bad "omarchy plugin validate"
  fi
fi

# SDDM root helper must refuse an arbitrary user-controlled cursor source
# (HANCORE-linux, marketplace issue #14120).
if python3 - "$tmp" "$here" <<'PY'
import importlib.util
import os
import sys
from importlib.machinery import SourceFileLoader
from pathlib import Path

tmp = Path(sys.argv[1])
here = Path(sys.argv[2])
path = here / "bin" / "omacursor-sync-sddm"
loader = SourceFileLoader("sync_sddm", str(path))
spec = importlib.util.spec_from_loader("sync_sddm", loader)
mod = importlib.util.module_from_spec(spec)
loader.exec_module(mod)

uid = os.getuid()
home = tmp / "sddm-home"
icons = home / ".local/share/icons"


def theme(name: str) -> Path:
    slot = icons / name
    (slot / "cursors").mkdir(parents=True)
    (slot / "cursors" / "left_ptr").write_bytes(b"Xcur")
    (slot / "index.theme").write_text(
        "[Icon Theme]\nComment=OmaCursor recolor of Adwaita\n"
    )
    return slot


def accept(target) -> bool:
    link = icons / "Omarchy"
    if link.is_symlink() or link.exists():
        link.unlink()
    link.symlink_to(target)
    src = mod.resolve_src(home)
    return src is not None and mod.validate_src(src, home, uid) is not None


theme("Omarchy-a")
assert accept("Omarchy-a"), "legitimate OmaCursor slot rejected"

outside = home / "elsewhere"
(outside / "cursors").mkdir(parents=True)
(outside / "cursors" / "left_ptr").write_bytes(b"Xcur")
(outside / "index.theme").write_text(
    "[Icon Theme]\nComment=OmaCursor recolor of Adwaita\n"
)
assert not accept(outside), "accepted a source outside icons/"
assert not accept("/root"), "accepted /root as a cursor source"

evil = theme("Omarchy-b")
(evil / "cursors" / "leak").symlink_to("/etc/passwd")
assert not accept("Omarchy-b"), "accepted an escaping symlink"
(evil / "cursors" / "leak").unlink()
(evil / "cursors" / "left_ptr").unlink()
assert not accept("Omarchy-b"), "accepted a tree without left_ptr"

# The privileged copy must never traverse a directory symlink, even if one
# appears after validation (HANCORE-linux race on #14120).
copy_src = tmp / "copy-src"
(copy_src / "cursors").mkdir(parents=True)
(copy_src / "cursors" / "left_ptr").write_bytes(b"Xcur")
(copy_src / "cursors" / "alias").symlink_to("left_ptr")
outside_copy = tmp / "copy-outside"
outside_copy.mkdir()
(outside_copy / "secret").write_text("root-only")
(copy_src / "cursors" / "linkdir").symlink_to("../../copy-outside", target_is_directory=True)
try:
    mod._copy_tree_nofollow(copy_src / "cursors", tmp / "copy-dst", uid)
except RuntimeError:
    pass
else:
    raise AssertionError("followed an escaping directory symlink")
assert not (tmp / "copy-dst" / "linkdir" / "secret").exists()
(copy_src / "cursors" / "linkdir").unlink()
mod._copy_tree_nofollow(copy_src / "cursors", tmp / "copy-dst2", uid)
assert (tmp / "copy-dst2" / "left_ptr").read_bytes() == b"Xcur"
assert (tmp / "copy-dst2" / "alias").is_symlink()

# A full copy must stop at the byte budget or the deadline instead of filling
# staging or running forever (HANCORE-linux #14120).
budget_src = tmp / "budget-src"
(budget_src / "cursors").mkdir(parents=True)
(budget_src / "cursors" / "left_ptr").write_bytes(b"Xcur" * 1024)
orig_budget = mod.SYNC_COPY_MAX_BYTES
mod.SYNC_COPY_MAX_BYTES = 1024
try:
    mod._copy_tree_nofollow(budget_src / "cursors", tmp / "budget-dst", uid)
except RuntimeError:
    pass
else:
    raise AssertionError("accepted a cursor tree over the byte budget")
finally:
    mod.SYNC_COPY_MAX_BYTES = orig_budget

orig_deadline = mod.SYNC_COPY_DEADLINE
mod.SYNC_COPY_DEADLINE = -1
try:
    mod._copy_tree_nofollow(copy_src / "cursors", tmp / "deadline-dst", uid)
except RuntimeError:
    pass
else:
    raise AssertionError("accepted a cursor copy past its deadline")
finally:
    mod.SYNC_COPY_DEADLINE = orig_deadline
print("ok")
PY
then
  pass "sddm rejects unsafe cursor source"
else
  bad "sddm rejects unsafe cursor source"
fi

# SDDM writes must be fd-relative: a symlink planted at .icons/default (or as
# default/cursors) is moved aside, never written through, and its target is
# never chowned (HANCORE-linux #14120).
if python3 - "$tmp" "$here" <<'PY'
import importlib.util
import os
import sys
from importlib.machinery import SourceFileLoader
from pathlib import Path

tmp = Path(sys.argv[1])
here = Path(sys.argv[2])
loader = SourceFileLoader("sync_sddm", str(here / "bin" / "omacursor-sync-sddm"))
spec = importlib.util.spec_from_loader("sync_sddm", loader)
mod = importlib.util.module_from_spec(spec)
loader.exec_module(mod)
mod.pwd.getpwnam = lambda name: (_ for _ in ()).throw(KeyError(name))

sddm = tmp / "sddm"
(sddm / ".icons").mkdir(parents=True)
target = tmp / "sddm-target"
target.mkdir()
(target / "keep").write_text("keep")
(sddm / ".icons" / "default").symlink_to(target, target_is_directory=True)
system_icons = tmp / "system-icons"
(system_icons / "cursors").mkdir(parents=True)
(system_icons / "cursors" / "left_ptr").write_bytes(b"Xcur")
(system_icons / "cursors" / "default").symlink_to("left_ptr")
mod.SDDM_BASE = sddm
mod.SYSTEM_ICONS = system_icons

mod._point_sddm_defaults()
assert (target / "keep").read_text() == "keep"
assert not (target / "cursors").exists(), "wrote cursors through a symlink"
assert (sddm / ".icons" / "default").is_dir()
assert not (sddm / ".icons" / "default").is_symlink()
assert (sddm / ".icons" / "default" / "cursors" / "left_ptr").read_bytes() == b"Xcur"
assert (sddm / ".icons" / "default" / "cursors" / ".omacursor-owned").is_file()
assert any(p.name.startswith("default.omacursor-aside") for p in (sddm / ".icons").iterdir())

# A symlinked cursors entry inside a real default dir is set aside too.
import shutil
shutil.rmtree(sddm / ".icons" / "default" / "cursors")
(sddm / ".icons" / "default" / "cursors").symlink_to(target, target_is_directory=True)
mod._point_sddm_defaults()
assert not (target / "default").exists()
assert (sddm / ".icons" / "default" / "cursors").is_dir()
assert not (sddm / ".icons" / "default" / "cursors").is_symlink()

mod._restore_sddm_defaults()
assert not (sddm / ".icons" / "default" / "cursors").exists()
assert (target / "keep").read_text() == "keep"

# A pre-existing greeter cursors tree and index.theme must come back on revert,
# not merely be kept under a timestamp.
greeter = sddm / ".icons" / "default"
greeter.mkdir(parents=True, exist_ok=True)
(greeter / "cursors").mkdir()
(greeter / "cursors" / "user-cursor").write_bytes(b"user")
(greeter / "index.theme").write_text("[Icon Theme]\nName=user-greeter\n")
mod._point_sddm_defaults()
assert (greeter / "cursors.omacursor-prebak" / "user-cursor").read_bytes() == b"user"
assert (greeter / "index.theme.omacursor-bak").read_text() == "[Icon Theme]\nName=user-greeter\n"
mod._restore_sddm_defaults()
assert (greeter / "cursors" / "user-cursor").read_bytes() == b"user"
assert (greeter / "index.theme").read_text() == "[Icon Theme]\nName=user-greeter\n"
print("ok")
PY
then
  pass "sddm never follows symlinks under /var/lib/sddm"
else
  bad "sddm never follows symlinks under /var/lib/sddm"
fi

# Theme-set hook ownership: marker present, foreign hooks are backed up/kept.
[[ $(grep -c 'omacursor:managed-hook' "$here/omarchy/theme-set-hook") -eq 1 ]] \
  && pass "hook carries ownership marker" || bad "hook ownership marker missing"
grep -q 'hook_is_ours' "$here/install.sh" "$here/uninstall.sh" \
  && pass "hook ownership checks wired" || bad "hook ownership checks missing"
! grep -q 'shutil\.copytree(' "$here/bin/omacursor-sync-sddm" \
  && pass "privileged copy avoids copytree" || bad "privileged copy still uses copytree"

# Revert/uninstall must only remove OmaCursor-owned files and icon trees.
"$here/bin/omacursor" revert --quiet
[[ ! -e $tmp/.config/environment.d/99-omacursor.conf ]] \
  && pass "revert removes owned environment.d" || bad "revert leaves owned environment.d"
[[ ! -e $tmp/.config/hypr/omacursor-envs.lua ]] \
  && pass "revert removes owned hypr envs" || bad "revert leaves owned hypr envs"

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

"$here/bin/omacursor" revert --quiet
[[ -f $tmp/.config/environment.d/99-omacursor.conf ]] \
  && pass "revert keeps unowned environment.d" \
  || bad "revert deletes unowned environment.d"
[[ -d $tmp/icons/Omarchy && ! -L $tmp/icons/Omarchy ]] \
  && pass "revert restores pre-existing icon tree" \
  || bad "revert loses pre-existing icon tree"

# uninstall.sh must remove only OmaCursor-owned files/trees. Skip when real
# SDDM wiring exists: that branch elevates and would touch the host.
if [[ -e /etc/sddm.conf.d/99-omacursor.conf || -e /usr/share/icons/Omarchy \
  || -e /usr/local/lib/omacursor ]]; then
  pass "uninstall ownership test (SDDM linked; skipped host teardown)"
else
  mkdir -p "$tmp/bin"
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

if (( fail )); then
  echo "omacursor check: FAILED"
  exit 1
fi
echo "omacursor check: all good"
exit 0
