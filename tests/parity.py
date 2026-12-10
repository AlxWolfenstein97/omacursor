"""OmaCursor palette parity.

Catppuccin's own cursors (catppuccin/cursors, src/templates/svgs.tera, MIT)
color each accent variant with inner = the accent and border = the flavor's
base. Omarchy's Catppuccin themes must give the same pair: fill = accent,
outline = background. Every stock theme must keep the outline at least 3:1
against the fill (WCAG non-text contrast), and a recolored Adwaita cursor must
really be painted in those two colors.

usage: parity.py <omarchy-path> <omacursor-lib-dir> <scratch-dir>
"""
import os
import struct
import sys
from collections import Counter
from pathlib import Path

omarchy, lib, scratch = Path(sys.argv[1]), sys.argv[2], Path(sys.argv[3])
os.environ.update(OMARCHY_PATH=str(omarchy), OMACURSOR_HOME=str(scratch),
                  OMACURSOR_ICONS_DIR=str(scratch / "icons"),
                  OMACURSOR_STATE_DIR=str(scratch / "state"),
                  OMACURSOR_CACHE_DIR=str(scratch / "cache"))
os.environ.pop("OMACURSOR_ADWAITA", None)
sys.path.insert(0, lib)
import omacursor  # noqa: E402

fail = 0


def check(cond, label):
    global fail
    print(("ok  " if cond else "FAIL ") + label)
    if not cond:
        fail = 1


# Catppuccin palette values for the default blue accent variant.
CATPPUCCIN = {"catppuccin": ("#89b4fa", "#1e1e2e"),        # Mocha blue, base
              "catppuccin-latte": ("#1e66f5", "#eff1f5")}  # Latte blue, base

for slug, (inner, border) in CATPPUCCIN.items():
    pal = omacursor.palette_from_theme(slug)
    check(pal["fill"].lower() == inner, f"{slug}: fill {pal['fill']} = catppuccin inner {inner}")
    check(pal["outline"].lower() == border, f"{slug}: outline {pal['outline']} = catppuccin border {border}")

for theme in sorted((omarchy / "themes").iterdir()):
    if not (theme / "colors.toml").is_file():
        continue
    pal = omacursor.palette_from_theme(theme.name)
    ratio = omacursor.contrast_ratio(pal["fill"], pal["outline"])
    check(ratio >= omacursor.MIN_OUTLINE_CONTRAST,
          f"{theme.name}: outline contrast {ratio:.1f}:1")


def opaque_colors(path):
    data = path.read_bytes()
    pos = struct.unpack_from("<III", data, 16)[2]
    w, h = struct.unpack_from("<9I", data, pos)[4:6]
    px = struct.unpack_from(f"<{w * h}I", data, pos + 36)
    return Counter("#%06x" % (p & 0xFFFFFF) for p in px if p >> 24 == 255)


try:
    src = omacursor.adwaita_source()
except Exception:  # noqa: BLE001
    src = None
if src and (Path(src) / "default").exists():
    dest = omacursor.generate_cursor_theme("catppuccin", "OmaCursor-parity")
    colors = opaque_colors(dest / "cursors" / "default")
    top = {c for c, _ in colors.most_common(2)}
    check(top == {"#89b4fa", "#1e1e2e"},
          f"recolored Adwaita default cursor is painted {sorted(top)}")
else:
    print("skip recolored cursor (no Adwaita cursors installed)")

sys.exit(fail)
