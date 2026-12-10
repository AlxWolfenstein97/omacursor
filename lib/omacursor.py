#!/usr/bin/env python3
"""OmaCursor — Adwaita cursors recolored from any Omarchy palette.

Discovers every theme with a colors.toml (no extra theme assets). Appearance-menu
mockups are a Catppuccin-style grid of real Adwaita frames recolored with the
same fill/outline map as apply — not live desktop captures. Apply writes an
alternating XCursor slot under ~/.local/share/icons/Omarchy-{a,b} (Hyprland
caches by theme *name*, so same-name overwrites never reload until reboot),
points the session at the new slot, and optionally mirrors to SDDM.
"""

from __future__ import annotations

import argparse
import json
import multiprocessing as mp
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import time
from concurrent.futures import ProcessPoolExecutor, as_completed
from functools import lru_cache
from pathlib import Path
from typing import Any




class _PilProxy:
    """Lazy PIL module stand-in — bare Image.foo works; clear needs no pillow."""

    __slots__ = ("_name", "_mod")

    def __init__(self, name: str):
        object.__setattr__(self, "_name", name)
        object.__setattr__(self, "_mod", None)

    def _load(self):
        mod = object.__getattribute__(self, "_mod")
        if mod is not None:
            return mod
        from PIL import Image as _Image, ImageDraw as _ImageDraw, ImageFont as _ImageFont

        mapping = {"Image": _Image, "ImageDraw": _ImageDraw, "ImageFont": _ImageFont}
        for key, value in mapping.items():
            object.__setattr__(globals()[key], "_mod", value)
        return object.__getattribute__(self, "_mod")

    def __getattr__(self, item: str):
        return getattr(self._load(), item)

    def __repr__(self) -> str:
        return f"<lazy PIL.{object.__getattribute__(self, '_name')}>"


Image = _PilProxy("Image")
ImageDraw = _PilProxy("ImageDraw")
ImageFont = _PilProxy("ImageFont")

PLUGIN_ID = "io.github.alxwolfenstein97.omacursor"
# Stable public name (symlink → active slot). SDDM always gets this name under
# /usr/share/icons/Omarchy when --with-sddm is enabled.
CURSOR_THEME_NAME = "Omarchy"
SLOT_A = "Omarchy-a"
SLOT_B = "Omarchy-b"
SLOTS = (SLOT_A, SLOT_B)
ADWAITA_CURSORS = Path("/usr/share/icons/Adwaita/cursors")
XCURSOR_IMAGE_TYPE = 0xFFFD0002
HEX_RE = re.compile(r"^#?[0-9A-Fa-f]{6}$")

MENU_START = "  // omacursor:start"
MENU_END = "  // omacursor:end"
HYPR_START = "-- omacursor:start"
HYPR_END = "-- omacursor:end"


def home() -> Path:
    return Path(os.environ.get("OMACURSOR_HOME", Path.home())).expanduser()


def omarchy_path() -> Path:
    return Path(os.environ.get("OMARCHY_PATH", "/usr/share/omarchy"))


def plugin_dir() -> Path:
    override = os.environ.get("OMACURSOR_PLUGIN_DIR")
    if override:
        return Path(override).expanduser()
    return Path(__file__).resolve().parent.parent


def paths() -> dict[str, Path]:
    h = home()
    icons = Path(
        os.environ.get(
            "OMACURSOR_ICONS_DIR",
            h / ".local/share/icons",
        )
    )
    state = Path(
        os.environ.get("OMACURSOR_STATE_DIR", h / ".local/state/omarchy/omacursor")
    )
    return {
        "user_themes": h / ".config/omarchy/themes",
        "stock_themes": omarchy_path() / "themes",
        "cursor_theme": icons / CURSOR_THEME_NAME,
        "icons": icons,
        "state": state,
        "slot_file": state / "slot",
        "sddm_marker": state / "sddm-linked",
        "cache": Path(
            os.environ.get("OMACURSOR_CACHE_DIR", h / ".cache/omarchy/omacursor")
        ),
        "menu": h / ".config/omarchy/extensions/omarchy-menu.jsonc",
        "hooks": h / ".config/omarchy/hooks/theme-set.d",
        "current_theme_name": h / ".local/state/omarchy/current/theme.name",
        "hyprland": h / ".config/hypr/hyprland.lua",
        "hypr_envs": h / ".config/hypr/omacursor-envs.lua",
        "env_d": h / ".config/environment.d/99-omacursor.conf",
    }


def note(msg: str) -> None:
    print(f"omacursor: {msg}", file=sys.stderr)


def slugify(name: str) -> str:
    cleaned = re.sub(r"<[^>]+>", "", name or "")
    return cleaned.strip().lower().replace(" ", "-")


def pretty_name(slug: str) -> str:
    return re.sub(
        r"(^|-)([a-z])",
        lambda m: (" " if m.group(1) == "-" else "") + m.group(2).upper(),
        slugify(slug),
    )


def parse_hex(value: str, fallback: str) -> str:
    raw = (value or fallback).strip().strip('"').strip("'")
    if not HEX_RE.match(raw):
        raw = fallback
    if not raw.startswith("#"):
        raw = "#" + raw
    return raw.lower()


def hex_to_rgb(value: str) -> tuple[int, int, int]:
    h = parse_hex(value, "#000000").lstrip("#")
    return int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16)


def rgb_to_hex(rgb: tuple[int, int, int]) -> str:
    return "#{:02x}{:02x}{:02x}".format(*(max(0, min(255, int(c))) for c in rgb))


def mix(a: str, b: str, t: float) -> str:
    ar, ag, ab = hex_to_rgb(a)
    br, bg, bb = hex_to_rgb(b)
    return rgb_to_hex(
        (
            round(ar + (br - ar) * t),
            round(ag + (bg - ag) * t),
            round(ab + (bb - ab) * t),
        )
    )


def lighten(color: str, amount: float) -> str:
    return mix(color, "#ffffff", amount)


def darken(color: str, amount: float) -> str:
    return mix(color, "#000000", amount)


def luma(color: str) -> float:
    r, g, b = hex_to_rgb(color)
    return 0.299 * r + 0.587 * g + 0.114 * b


def contrast_ratio(a: str, b: str) -> float:
    """WCAG contrast ratio between two colors (1.0 to 21.0)."""
    def lum(color: str) -> float:
        out = []
        for c in hex_to_rgb(color):
            c = c / 255
            out.append(c / 12.92 if c <= 0.03928 else ((c + 0.055) / 1.055) ** 2.4)
        return 0.2126 * out[0] + 0.7152 * out[1] + 0.0722 * out[2]
    hi, lo = sorted((lum(a), lum(b)), reverse=True)
    return (hi + 0.05) / (lo + 0.05)


# WCAG's minimum for non-text shapes: below it the outline would blur into the fill.
MIN_OUTLINE_CONTRAST = 3.0


def on_color(base: str, candidates: list[str]) -> str:
    base_l = luma(base)
    return max(candidates, key=lambda c: abs(luma(c) - base_l))


def atomic_write(path: Path, text: str, mode: int = 0o644) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=str(path.parent), prefix=f".{path.name}.", suffix=".tmp")
    try:
        os.fchmod(fd, mode)
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(text)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def read_colors_toml(path: Path) -> dict[str, str]:
    data: dict[str, str] = {}
    text = path.read_text(encoding="utf-8")
    for line in text.splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("#") or "=" not in stripped:
            continue
        key, _, value = stripped.partition("=")
        key = key.strip()
        value = value.strip().strip('"').strip("'")
        if key:
            data[key] = value
    return data


def theme_dir(slug: str) -> Path | None:
    slug = slugify(slug)
    for root in (paths()["user_themes"], paths()["stock_themes"]):
        candidate = root / slug
        if (candidate / "colors.toml").is_file():
            return candidate
    return None


def _theme_available(entry: Path, root: Path) -> bool:
    """Respect Omarchy's hardware-only gate for stock themes.

    A built-in theme for another machine ships a ``hardware`` file listing the
    device-tree compatible strings it targets (for example the ARM-only
    anduril-bluechip theme).  Omarchy's own ``omarchy theme list`` hides those;
    extenders scan the stock theme directory directly and must apply the same
    gate so they never offer a theme that cannot work here.  User themes are
    never gated: dropping one in ~/.config/omarchy/themes is an explicit choice.
    """
    hardware = entry / "hardware"
    if root != paths()["stock_themes"] or not hardware.is_file():
        return True
    try:
        wanted = {
            line.strip().lower()
            for line in hardware.read_text(encoding="utf-8").splitlines()
            if line.strip()
        }
    except OSError:
        return True
    if not wanted:
        return True
    for source in (
        Path("/proc/device-tree/compatible"),
        Path("/sys/firmware/devicetree/base/compatible"),
    ):
        try:
            data = source.read_bytes()
        except OSError:
            continue
        have = {
            item.decode("utf-8", "replace").strip().lower()
            for item in data.split(b"\0")
            if item.strip()
        }
        return bool(wanted & have)
    return False


def list_theme_slugs() -> list[str]:
    found: set[str] = set()
    for root in (paths()["user_themes"], paths()["stock_themes"]):
        if not root.is_dir():
            continue
        for entry in root.iterdir():
            if entry.name.startswith("."):
                continue
            if entry.is_dir() or entry.is_symlink():
                if (entry / "colors.toml").is_file() and _theme_available(entry, root):
                    found.add(entry.name)
    return sorted(found)


def current_omarchy_slug() -> str | None:
    name_path = paths()["current_theme_name"]
    if name_path.is_file():
        return slugify(name_path.read_text(encoding="utf-8").strip())
    return None


def current_omacursor_slug() -> str | None:
    current = paths()["state"] / "current"
    if current.is_file():
        return slugify(current.read_text(encoding="utf-8").strip())
    return None


def palette_from_theme(slug: str) -> dict[str, Any]:
    directory = theme_dir(slug)
    if directory is None:
        raise FileNotFoundError(f"theme not found or missing colors.toml: {slug}")

    raw = read_colors_toml(directory / "colors.toml")
    mode = (raw.get("mode") or "dark").strip().lower()
    dark = mode != "light"

    background = parse_hex(raw.get("background", ""), "#1e1e2e")
    dark_background = parse_hex(raw.get("dark_background", ""), darken(background, 0.15))
    darker_background = parse_hex(raw.get("darker_background", ""), darken(background, 0.35))
    lighter_background = parse_hex(raw.get("lighter_background", ""), lighten(background, 0.12))
    foreground = parse_hex(raw.get("foreground", ""), "#cdd6f4")
    dark_foreground = parse_hex(raw.get("dark_foreground", ""), "#6c7086")
    light_foreground = parse_hex(raw.get("light_foreground", ""), foreground)
    bright_foreground = parse_hex(raw.get("bright_foreground", ""), light_foreground)
    muted = parse_hex(raw.get("muted", ""), dark_foreground)
    selection = parse_hex(raw.get("selection", ""), lighter_background)
    accent = parse_hex(raw.get("accent", raw.get("blue", "")), "#89b4fa")
    red = parse_hex(raw.get("red", ""), "#f38ba8")
    green = parse_hex(raw.get("green", ""), "#a6e3a1")
    yellow = parse_hex(raw.get("yellow", ""), "#f9e2af")

    # Adwaita is black fill + white outline. Map fill → accent and outline →
    # the theme background, which is what Catppuccin's own cursors do (inner =
    # accent, border = base). A theme whose accent sits too close to its
    # background falls back to the highest-contrast ink instead.
    fill = accent
    if contrast_ratio(fill, background) >= MIN_OUTLINE_CONTRAST:
        outline = background
    else:
        outline = on_color(
            fill,
            [
                darker_background,
                dark_background,
                background,
                bright_foreground,
                foreground,
                "#111111",
                "#ffffff",
            ],
        )
    # Soft midtone for spinner/anti-alias mid-grays
    mid = mix(fill, outline, 0.45)

    return {
        "slug": slugify(slug),
        "name": pretty_name(slug),
        "mode": "dark" if dark else "light",
        "background": background,
        "dark_background": dark_background,
        "darker_background": darker_background,
        "lighter_background": lighter_background,
        "foreground": foreground,
        "dark_foreground": dark_foreground,
        "bright_foreground": bright_foreground,
        "muted": muted,
        "selection": selection,
        "accent": accent,
        "red": red,
        "green": green,
        "yellow": yellow,
        "fill": fill,
        "outline": outline,
        "mid": mid,
        "desktop": darker_background if dark else lighten(background, 0.08),
        "panel": dark_background if dark else background,
        "window": background,
        "window_border": mix(accent, muted, 0.35),
    }


# --------------------------------------------------------------------------- Xcursor


def _remap_pixel(
    r: int, g: int, b: int, a: int, fill: tuple[int, int, int], outline: tuple[int, int, int]
) -> tuple[int, int, int, int]:
    if a == 0:
        return r, g, b, a
    # Luma-lerp keeps Adwaita's anti-aliased edges intact.
    t = (0.299 * r + 0.587 * g + 0.114 * b) / 255.0
    nr = round(fill[0] + (outline[0] - fill[0]) * t)
    ng = round(fill[1] + (outline[1] - fill[1]) * t)
    nb = round(fill[2] + (outline[2] - fill[2]) * t)
    return nr, ng, nb, a


def _remap_bgra_numpy(
    chunk: Any, fill: tuple[int, int, int], outline: tuple[int, int, int]
) -> Any:
    """Vectorized BGRA luma-lerp (numpy). chunk is (N, 4) uint8."""
    import numpy as np

    out = chunk.copy()
    a = chunk[:, 3]
    mask = a != 0
    if not mask.any():
        return out
    # XCursor stores BGRA
    b = chunk[mask, 0].astype(np.float32)
    g = chunk[mask, 1].astype(np.float32)
    r = chunk[mask, 2].astype(np.float32)
    t = (0.299 * r + 0.587 * g + 0.114 * b) / 255.0
    fill_a = np.array(fill, dtype=np.float32)
    out_a = np.array(outline, dtype=np.float32)
    rgb = fill_a + (out_a - fill_a) * t[:, None]
    rgb = np.clip(np.rint(rgb), 0, 255).astype(np.uint8)
    out[mask, 2] = rgb[:, 0]
    out[mask, 1] = rgb[:, 1]
    out[mask, 0] = rgb[:, 2]
    return out


def recolor_xcursor(data: bytes, fill: tuple[int, int, int], outline: tuple[int, int, int]) -> bytes:
    if data[:4] != b"Xcur":
        return data
    out = bytearray(data)
    _magic, header, _version, ntoc = struct.unpack_from("<IIII", data, 0)
    try:
        import numpy as np
    except ImportError:
        np = None  # type: ignore[assignment]
    for i in range(ntoc):
        typ, _subtype, pos = struct.unpack_from("<III", data, header + i * 12)
        if typ != XCURSOR_IMAGE_TYPE:
            continue
        chunk_header, _ct, _cs, _cv, width, height, _xhot, _yhot, _delay = struct.unpack_from(
            "<IIIIIIIII", data, pos
        )
        pix = pos + chunk_header
        nbytes = width * height * 4
        if np is not None and nbytes > 0:
            flat = np.frombuffer(
                bytes(out[pix : pix + nbytes]), dtype=np.uint8
            ).reshape(-1, 4)
            remapped = _remap_bgra_numpy(flat, fill, outline)
            out[pix : pix + nbytes] = remapped.reshape(-1).tobytes()
            continue
        # No numpy: hand the frame to Pillow so the remap runs in C. The
        # per-pixel loop below stays as a last resort for a Pillow-less apply.
        if nbytes > 0:
            try:
                frame = Image.frombytes(
                    "RGBA", (width, height), bytes(out[pix : pix + nbytes]), "raw", "BGRA"
                )
                tinted = _recolor_rgba(frame, fill, outline)
                out[pix : pix + nbytes] = tinted.tobytes("raw", "BGRA")
                continue
            except Exception:  # noqa: BLE001
                pass
        for j in range(width * height):
            o = pix + j * 4
            b, g, r, a = out[o], out[o + 1], out[o + 2], out[o + 3]
            nr, ng, nb, na = _remap_pixel(r, g, b, a, fill, outline)
            out[o] = nb
            out[o + 1] = ng
            out[o + 2] = nr
            out[o + 3] = na
    return bytes(out)


def adwaita_source() -> Path:
    override = os.environ.get("OMACURSOR_ADWAITA")
    if override:
        return Path(override)
    if not ADWAITA_CURSORS.is_dir():
        raise FileNotFoundError(
            "Adwaita cursors missing — install adwaita-cursors (pacman -S adwaita-cursors)"
        )
    return ADWAITA_CURSORS


def write_index_theme(dest: Path, display: str, theme_name: str) -> None:
    atomic_write(
        dest / "index.theme",
        (
            "[Icon Theme]\n"
            f"Name={theme_name}\n"
            f"Comment=OmaCursor recolor of Adwaita — {display}\n"
            "Example=left_ptr\n"
            "Inherits=hicolor\n"
        ),
    )


def current_slot() -> str:
    path = paths()["slot_file"]
    if path.is_file():
        value = path.read_text(encoding="utf-8").strip()
        if value in SLOTS:
            return value
    return SLOT_A


def next_slot(current: str | None = None) -> str:
    active = current or current_slot()
    return SLOT_B if active == SLOT_A else SLOT_A


def slot_dir(name: str) -> Path:
    return paths()["icons"] / name


def point_stable_symlink(slot: str) -> None:
    """Keep ~/.local/share/icons/Omarchy → active slot for SDDM sync / docs."""
    stable = paths()["cursor_theme"]
    target = slot_dir(slot)
    if stable.is_symlink():
        stable.unlink()
    elif stable.is_dir():
        # A real icon tree may predate OmaCursor; preserve it instead of
        # deleting a user's Omarchy icon copy on first install.
        prebak = paths()["icons"] / "Omarchy-omacursor-prebak"
        if prebak.is_symlink() or prebak.is_file():
            prebak.unlink()
        elif prebak.is_dir():
            shutil.rmtree(prebak)
        stable.rename(prebak)
    elif stable.exists():
        stable.unlink()
    stable.symlink_to(target.name)


def generate_cursor_theme(slug: str, dest_name: str | None = None) -> Path:
    """Recolor stock Adwaita into a slot directory (does not touch the live slot)."""
    palette = palette_from_theme(slug)
    src = adwaita_source()
    name = dest_name or next_slot()
    dest = slot_dir(name)
    cursors = dest / "cursors"

    # Stage into a temp dir then swap — never mutate the live slot in place.
    staging = dest.parent / f".{name}.staging"
    if staging.exists():
        shutil.rmtree(staging)
    (staging / "cursors").mkdir(parents=True)

    fill = hex_to_rgb(palette["fill"])
    outline = hex_to_rgb(palette["outline"])

    entries = sorted(src.iterdir(), key=lambda p: (p.is_symlink(), p.name))
    for entry in entries:
        target = staging / "cursors" / entry.name
        if entry.is_symlink():
            target.symlink_to(os.readlink(entry))
            continue
        if not entry.is_file():
            continue
        data = entry.read_bytes()
        if data[:4] == b"Xcur":
            data = recolor_xcursor(data, fill, outline)
        target.write_bytes(data)

    write_index_theme(staging, palette["name"], name)

    if dest.exists():
        shutil.rmtree(dest)
    staging.rename(dest)
    return dest


def cursor_size() -> int:
    env = os.environ.get("XCURSOR_SIZE") or os.environ.get("HYPRCURSOR_SIZE")
    if env and env.isdigit():
        return int(env)
    try:
        result = subprocess.run(
            ["gsettings", "get", "org.gnome.desktop.interface", "cursor-size"],
            check=False,
            capture_output=True,
            text=True,
        )
        value = (result.stdout or "").strip().strip("'")
        if value.isdigit():
            return int(value)
    except FileNotFoundError:
        pass
    return 24


def _run(cmd: list[str]) -> None:
    try:
        subprocess.run(cmd, check=False, capture_output=True, text=True)
    except FileNotFoundError:
        pass


def ensure_hypr_envs(theme_name: str) -> None:
    """Persist XCURSOR_THEME across Hyprland reloads / logins."""
    p = paths()
    atomic_write(
        p["hypr_envs"],
        (
            f"-- Generated by OmaCursor ({PLUGIN_ID}); do not edit by hand.\n"
            f'hl.env("XCURSOR_THEME", "{theme_name}")\n'
        ),
    )
    # Login shells / uwsm also read environment.d
    atomic_write(
        p["env_d"],
        (
            f"# Generated by OmaCursor ({PLUGIN_ID}); do not edit by hand.\n"
            f"XCURSOR_THEME={theme_name}\n"
        ),
    )
    hl = p["hyprland"]
    if not hl.is_file():
        return
    content = hl.read_text(encoding="utf-8")
    content = remove_marked(content, HYPR_START, HYPR_END)
    block = f"\n{HYPR_START}\nrequire(\"hypr.omacursor-envs\")\n{HYPR_END}\n"
    if "require(\"hypr.autostart\")" in content:
        content = content.replace(
            'require("hypr.autostart")',
            'require("hypr.autostart")' + block,
            1,
        )
    else:
        content = content.rstrip() + "\n" + block
    atomic_write(hl, content)


def _drop_owned_file(path: Path) -> bool:
    """Remove only a file OmaCursor generated; leave user replacements alone."""
    if not path.is_file():
        return False
    try:
        text = path.read_text(encoding="utf-8")
        empty = path.stat().st_size == 0
    except OSError:
        return False
    if not (empty or "Generated by OmaCursor" in text or "Managed by OmaCursor" in text):
        return False
    try:
        path.unlink()
    except OSError:
        return False
    return True


def remove_hypr_envs() -> None:
    p = paths()
    _drop_owned_file(p["hypr_envs"])
    _drop_owned_file(p["env_d"])
    hl = p["hyprland"]
    if hl.is_file():
        content = hl.read_text(encoding="utf-8")
        if HYPR_START in content:
            atomic_write(hl, remove_marked(content, HYPR_START, HYPR_END))


def force_reload_cursor(theme_name: str, size: int) -> None:
    """Hyprland caches cursors by theme name — bounce via Adwaita then the new slot."""
    _run(["hyprctl", "setcursor", "Adwaita", str(size)])
    time.sleep(0.05)
    _run(["hyprctl", "setcursor", theme_name, str(size)])
    # Nudge shape cache: size ±0 then restore (no-op visually on most setups)
    _run(["hyprctl", "setcursor", theme_name, str(size)])


def maybe_sync_sddm(quiet: bool = False) -> None:
    """Legacy Omarchy 4.5 SDDM wiring is unsupported on 4.6 and removed."""
    return


def apply_cursor_theme(theme_name: str, quiet: bool = False) -> None:
    size = cursor_size()
    ensure_hypr_envs(theme_name)
    force_reload_cursor(theme_name, size)

    _run(["systemctl", "--user", "set-environment", f"XCURSOR_THEME={theme_name}"])
    _run(["systemctl", "--user", "set-environment", f"XCURSOR_SIZE={size}"])
    _run(
        [
            "dbus-update-activation-environment",
            "--systemd",
            f"XCURSOR_THEME={theme_name}",
            f"XCURSOR_SIZE={size}",
        ]
    )
    _run(["gsettings", "set", "org.gnome.desktop.interface", "cursor-theme", theme_name])
    _run(["gsettings", "set", "org.gnome.desktop.interface", "cursor-size", str(size)])

    maybe_sync_sddm(quiet=quiet)

    if not quiet:
        note(f"applied {theme_name} (size {size})")


def _remove_owned_theme_dir(path: Path) -> None:
    """Remove an OmaCursor slot; keep a user's real icon tree of the same name."""
    if path.is_symlink():
        path.unlink()
        return
    if not path.is_dir():
        return
    try:
        owned = "OmaCursor recolor" in (path / "index.theme").read_text(encoding="utf-8")
    except OSError:
        owned = False
    if owned:
        shutil.rmtree(path)


def revert_cursor_theme(quiet: bool = False) -> None:
    remove_hypr_envs()
    icons = paths()["icons"]
    for name in (*SLOTS, CURSOR_THEME_NAME):
        _remove_owned_theme_dir(icons / name)
    prebak = icons / "Omarchy-omacursor-prebak"
    if prebak.is_dir() and not (icons / CURSOR_THEME_NAME).exists():
        prebak.rename(icons / CURSOR_THEME_NAME)

    size = cursor_size()
    force_reload_cursor("Adwaita", size)
    _run(["systemctl", "--user", "unset-environment", "XCURSOR_THEME"])
    _run(["gsettings", "set", "org.gnome.desktop.interface", "cursor-theme", "Adwaita"])

    # Best-effort: clear legacy Omarchy-4.5 SDDM cursor override if present.
    marker = paths()["sddm_marker"]
    cleanup = plugin_dir() / "lib" / "cleanup-legacy-sddm.sh"
    legacy_artifacts = marker.is_file() or any(
        Path(p).exists() or Path(p).is_symlink()
        for p in (
            "/etc/sudoers.d/omacursor_sddm",
            "/etc/sudoers.d/omacursor-sddm",
            "/usr/local/lib/omacursor",
            "/etc/sddm.conf.d/99-omacursor.conf",
            "/etc/sddm/omacursor-hyprland.lua",
            "/usr/share/icons/Omarchy/.omacursor-owned",
            "/var/lib/sddm/.icons/default/cursors/.omacursor-owned",
            "/usr/share/icons/default/cursors/.omacursor-owned",
            "/usr/share/icons/default/.omacursor-cursors-owned",
            "/usr/share/icons/Adwaita/cursors.omacursor-stock",
        )
    )
    if not legacy_artifacts and Path("/usr/share/icons/Adwaita/cursors").is_symlink():
        try:
            target = os.readlink("/usr/share/icons/Adwaita/cursors")
        except OSError:
            target = ""
        legacy_artifacts = target in {"/usr/share/icons/Omarchy", "Omarchy"} or target.startswith("/usr/share/icons/Omarchy/") or target.startswith("Omarchy/")
    if legacy_artifacts and cleanup.is_file():
        r = subprocess.run(["sudo", "-n", "bash", str(cleanup)], check=False, capture_output=True, text=True)
        if r.returncode == 0:
            marker.unlink(missing_ok=True)
        else:
            note("legacy SDDM cleanup skipped (no passwordless sudo); run uninstall.sh --yes")
    elif marker.is_file():
        marker.unlink(missing_ok=True)

    slot_file = paths()["slot_file"]
    if slot_file.is_file():
        slot_file.unlink()
    current = paths()["state"] / "current"
    if current.is_file():
        current.unlink()
    if not quiet:
        note("reverted to Adwaita")


# --------------------------------------------------------------------------- mockups


@lru_cache(maxsize=None)
def try_font(size: int) -> ImageFont.ImageFont | ImageFont.FreeTypeFont:
    candidates = [
        "/usr/share/fonts/TTF/JetBrainsMonoNerdFont-Regular.ttf",
        "/usr/share/fonts/TTF/JetBrainsMono-Regular.ttf",
        "/usr/share/fonts/noto/NotoSans-Regular.ttf",
        "/usr/share/fonts/TTF/DejaVuSans.ttf",
    ]
    for path in candidates:
        if Path(path).is_file():
            try:
                return ImageFont.truetype(path, size)
            except OSError:
                continue
    return ImageFont.load_default()


MOCKUP_SIZE = (1536, 864)
SAFE_X = 120
# Bump when render_mockup chrome / grid changes so cached tiles re-draw.
MOCKUP_LAYOUT_VERSION = "3"


def _input_token(path: Path | None) -> str:
    """Cheap staleness key (mtime_ns:size) for colors.toml / PSF / etc."""
    if path is None:
        return "none"
    try:
        st = path.stat()
    except OSError:
        return "missing"
    return f"{st.st_mtime_ns}:{st.st_size}"


def _preview_meta_path(dest: Path) -> Path:
    return Path(str(dest) + ".meta")


def _preview_fresh(dest: Path, fingerprint: str) -> bool:
    if not dest.is_file():
        return False
    try:
        return _preview_meta_path(dest).read_text(encoding="utf-8").strip() == fingerprint
    except OSError:
        return False


def _write_preview_meta(dest: Path, fingerprint: str) -> None:
    try:
        _preview_meta_path(dest).write_text(fingerprint + "\n", encoding="utf-8")
    except OSError:
        pass


def _preview_fingerprint(slug: str) -> str:
    if slugify(slug) == "default":
        return f"layout:{MOCKUP_LAYOUT_VERSION}|default"
    directory = theme_dir(slug)
    colors = (directory / "colors.toml") if directory else None
    return f"layout:{MOCKUP_LAYOUT_VERSION}|colors:{_input_token(colors)}"


# Catppuccin-style dense grid: every unique Adwaita state (symlinks collapsed).
MOCKUP_CURSOR_ORDER = (
    "default",
    "pointer",
    "context-menu",
    "help",
    "progress",
    "wait",
    "copy",
    "alias",
    "no-drop",
    "not-allowed",
    "grab",
    "grabbing",
    "text",
    "vertical-text",
    "cell",
    "crosshair",
    "all-scroll",
    "all-resize",
    "n-resize",
    "s-resize",
    "e-resize",
    "w-resize",
    "ne-resize",
    "nw-resize",
    "se-resize",
    "sw-resize",
    "ns-resize",
    "ew-resize",
    "nesw-resize",
    "nwse-resize",
    "col-resize",
    "row-resize",
    "zoom-in",
    "zoom-out",
    "X_cursor",
)
MOCKUP_FRAME_SIZE = 48
MOCKUP_ICON_SCALE = 2
MOCKUP_GRID_COLS = 7


def _xcursor_frame(data: bytes, preferred_size: int = MOCKUP_FRAME_SIZE) -> Image.Image | None:
    """First frame of the size closest to preferred_size (skips animation tails)."""
    if data[:4] != b"Xcur":
        return None
    _magic, header, _version, ntoc = struct.unpack_from("<IIII", data, 0)
    best: Image.Image | None = None
    best_dist = 10**9
    seen_sizes: set[int] = set()
    for i in range(ntoc):
        typ, subtype, pos = struct.unpack_from("<III", data, header + i * 12)
        if typ != XCURSOR_IMAGE_TYPE or subtype in seen_sizes:
            continue
        seen_sizes.add(subtype)
        chunk_header, _ct, _cs, _cv, width, height, _xhot, _yhot, _delay = struct.unpack_from(
            "<IIIIIIIII", data, pos
        )
        pix = data[pos + chunk_header : pos + chunk_header + width * height * 4]
        im = Image.frombytes("RGBA", (width, height), pix, "raw", "BGRA")
        dist = abs(subtype - preferred_size)
        if dist < best_dist:
            best_dist = dist
            best = im
    return best


@lru_cache(maxsize=1)
def _adwaita_mockup_bases() -> tuple[tuple[str, Image.Image], ...]:
    """Stock Adwaita frames once — mockups only remap colors."""
    src = adwaita_source()
    frames: list[tuple[str, Image.Image]] = []
    for name in MOCKUP_CURSOR_ORDER:
        path = src / name
        if not path.exists():
            continue
        try:
            data = path.resolve().read_bytes()
        except OSError:
            continue
        frame = _xcursor_frame(data)
        if frame is not None:
            frames.append((name, frame))
    return tuple(frames)


def _recolor_rgba(
    im: Image.Image, fill: tuple[int, int, int], outline: tuple[int, int, int]
) -> Image.Image:
    """Remap Adwaita fill→outline; numpy when available, else pure-Python."""
    try:
        import numpy as np
    except ImportError:
        # Pillow-only fallback: luma becomes the blend mask, so the whole
        # remap runs in C instead of a Python loop over every pixel. Same
        # fill→outline luma lerp as _remap_pixel; alpha=0 pixels are invisible
        # when the caller pastes with the alpha channel as mask.
        alpha = im.getchannel("A")
        luma = im.convert("RGB").convert("L")
        tinted = Image.composite(
            Image.new("RGB", im.size, outline),
            Image.new("RGB", im.size, fill),
            luma,
        )
        # Keep the source RGB under fully transparent pixels, matching the
        # per-pixel path exactly. A binary mask, not alpha itself, so partially
        # transparent edge pixels are not blended back toward the source.
        opaque = alpha.point(lambda value: 255 if value else 0)
        tinted = Image.composite(tinted, im.convert("RGB"), opaque).convert("RGBA")
        tinted.putalpha(alpha)
        return tinted

    arr = np.asarray(im, dtype=np.uint8)
    out = arr.copy()
    a = arr[:, :, 3]
    mask = a != 0
    if mask.any():
        rgb = arr[:, :, :3].astype(np.float32)
        t = (0.299 * rgb[:, :, 0] + 0.587 * rgb[:, :, 1] + 0.114 * rgb[:, :, 2]) / 255.0
        fill_a = np.array(fill, dtype=np.float32)
        out_a = np.array(outline, dtype=np.float32)
        new = fill_a + (out_a - fill_a) * t[:, :, None]
        out[mask, :3] = np.clip(np.rint(new[mask]), 0, 255).astype(np.uint8)
    return Image.fromarray(out, "RGBA")


def render_mockup(palette: dict[str, Any], dest: Path, size: tuple[int, int] = MOCKUP_SIZE) -> Path:
    """Catppuccin-style grid of recolored Adwaita states (same map as apply)."""
    w, h = size
    img = Image.new("RGB", size, hex_to_rgb(palette["desktop"]))
    draw = ImageDraw.Draw(img)
    font_sm = try_font(22)
    font_md = try_font(28)

    margin_x, margin_y = SAFE_X, 56
    draw.rectangle((margin_x, margin_y, w - margin_x, margin_y + 52), fill=hex_to_rgb(palette["panel"]))
    draw.text(
        (margin_x + 24, margin_y + 12),
        f"Cursors · {palette['name']}",
        font=font_md,
        fill=hex_to_rgb(palette["foreground"]),
    )
    chip = (w - margin_x - 160, margin_y + 12, w - margin_x - 24, margin_y + 40)
    draw.rounded_rectangle(chip, radius=8, fill=hex_to_rgb(palette["accent"]))
    draw.text(
        (chip[0] + 18, chip[1] + 4),
        "Adwaita",
        font=font_sm,
        fill=hex_to_rgb(on_color(palette["accent"], [palette["background"], palette["bright_foreground"]])),
    )

    win = (margin_x + 40, margin_y + 80, w - margin_x - 40, h - margin_y - 40)
    draw.rounded_rectangle(
        win,
        radius=16,
        fill=hex_to_rgb(palette["window"]),
        outline=hex_to_rgb(palette["window_border"]),
        width=3,
    )
    draw.rectangle(
        (win[0] + 2, win[1] + 2, win[2] - 2, win[1] + 48),
        fill=hex_to_rgb(palette["panel"]),
    )
    draw.text(
        (win[0] + 24, win[1] + 12),
        "All states",
        font=font_md,
        fill=hex_to_rgb(palette["foreground"]),
    )

    content = (win[0] + 20, win[1] + 64, win[2] - 20, win[3] - 20)
    draw.rounded_rectangle(content, radius=12, fill=hex_to_rgb(palette["lighter_background"]))

    fill = hex_to_rgb(palette["fill"])
    outline = hex_to_rgb(palette["outline"])
    bases = _adwaita_mockup_bases()
    cols = MOCKUP_GRID_COLS
    rows = max(1, (len(bases) + cols - 1) // cols)
    inner = (content[0] + 12, content[1] + 12, content[2] - 12, content[3] - 12)
    cell_w = (inner[2] - inner[0]) / cols
    cell_h = (inner[3] - inner[1]) / rows
    scale = MOCKUP_ICON_SCALE

    for i, (_name, base) in enumerate(bases):
        r, c = divmod(i, cols)
        tinted = _recolor_rgba(base, fill, outline)
        if scale != 1:
            tinted = tinted.resize(
                (base.width * scale, base.height * scale),
                Image.Resampling.NEAREST,
            )
        cx = int(inner[0] + (c + 0.5) * cell_w)
        cy = int(inner[1] + (r + 0.5) * cell_h)
        img.paste(tinted, (cx - tinted.width // 2, cy - tinted.height // 2), tinted)

    dest.parent.mkdir(parents=True, exist_ok=True)
    img.save(dest, format="PNG", compress_level=3)
    return dest


def preview_path(slug: str) -> Path:
    return paths()["cache"] / "previews" / f"{slugify(slug)}.png"


def generate_preview(slug: str, *, force: bool = False) -> Path:
    dest = preview_path(slug)
    fp = _preview_fingerprint(slug)
    if not force and _preview_fresh(dest, fp):
        return dest
    palette = palette_from_theme(slug)
    render_mockup(palette, dest)
    _write_preview_meta(dest, fp)
    return dest


def bust_image_picker_cache(preview_root: Path) -> None:
    try:
        os.utime(preview_root, None)
    except OSError:
        pass
    cache_dir = Path(
        os.environ.get(
            "OMACURSOR_IMAGE_SELECTOR_CACHE",
            home() / ".cache/omarchy/image-selector",
        )
    )
    if not cache_dir.is_dir():
        return
    needle = str(preview_root.resolve())
    for path in cache_dir.iterdir():
        name = path.name
        if not (
            name.endswith(".rows")
            or name.endswith(".signature")
            or name.endswith(".fast-signature")
            or name.endswith(".rows.lock")
        ):
            continue
        try:
            text = path.read_text(encoding="utf-8", errors="ignore")
        except OSError:
            continue
        if needle in text:
            try:
                path.unlink()
            except OSError:
                pass


def default_palette() -> dict[str, Any]:
    """Stock Adwaita black/white — the picker tile for reverting to default."""
    return {
        "slug": "default",
        "name": "Default",
        "mode": "dark",
        "background": "#2e2e2e",
        "dark_background": "#242424",
        "darker_background": "#1a1a1a",
        "lighter_background": "#3a3a3a",
        "foreground": "#eeeeee",
        "dark_foreground": "#888888",
        "bright_foreground": "#ffffff",
        "muted": "#777777",
        "selection": "#404040",
        "accent": "#000000",
        "red": "#c01c28",
        "green": "#2ec27e",
        "yellow": "#f5c211",
        "fill": "#000000",
        "outline": "#ffffff",
        "mid": "#808080",
        "desktop": "#1a1a1a",
        "panel": "#242424",
        "window": "#2e2e2e",
        "window_border": "#555555",
    }


def _preview_pool(workers: int) -> ProcessPoolExecutor:
    # Python 3.14 defaults to forkserver; that re-imports __main__ for every
    # worker when bin/* runs `python3 lib/<plugin>.py`. fork inherits the
    # already-loaded module and actually parallelizes Pillow work.
    try:
        ctx = mp.get_context("fork")
    except ValueError:
        ctx = mp.get_context()
    return ProcessPoolExecutor(max_workers=workers, mp_context=ctx)


def _preload_render() -> None:
    """Warm Pillow and the Adwaita frames before forking the pool.

    Workers then share the imported modules and decoded frames copy-on-write
    instead of each one re-importing Pillow and re-reading the cursor files.
    """
    Image._load()
    try:
        _adwaita_mockup_bases()
        try_font(22)
        try_font(28)
    except Exception:  # noqa: BLE001
        pass


def generate_default_preview(*, force: bool = False) -> Path:
    dest = preview_path("default")
    fp = _preview_fingerprint("default")
    if not force and _preview_fresh(dest, fp):
        return dest
    render_mockup(default_palette(), dest)
    _write_preview_meta(dest, fp)
    return dest


def _warm_one_preview(slug: str) -> str:
    """Process-pool worker — one mockup per call (already known dirty)."""
    if slug == "__default__":
        return str(generate_default_preview(force=True))
    return str(generate_preview(slug, force=True))


def warm_previews(slugs: list[str] | None = None) -> int:
    targets = slugs or list_theme_slugs()
    preview_root = paths()["cache"] / "previews"
    preview_root.mkdir(parents=True, exist_ok=True)
    wanted = {"default", *{slugify(s) for s in targets}}
    for existing in preview_root.glob("*.png"):
        if existing.stem not in wanted:
            existing.unlink(missing_ok=True)
            _preview_meta_path(existing).unlink(missing_ok=True)
    jobs: list[str] = []
    for slug in ("__default__", *targets):
        label = "default" if slug == "__default__" else slug
        if _preview_fresh(preview_path(label), _preview_fingerprint(label)):
            continue
        jobs.append(slug)
    if not jobs:
        return 0
    _preload_render()
    # Respect CPU affinity (containers, taskset); fall back on older Pythons.
    cpus = getattr(os, "process_cpu_count", os.cpu_count)() or 2
    workers = max(1, min(len(jobs), cpus))
    with _preview_pool(workers) as pool:
        futures = {pool.submit(_warm_one_preview, slug): slug for slug in jobs}
        for fut in as_completed(futures):
            slug = futures[fut]
            label = "default" if slug == "__default__" else slug
            try:
                fut.result()
            except Exception as error:  # noqa: BLE001
                note(f"preview {label}: {error}")
    bust_image_picker_cache(preview_root)
    return 0


# --------------------------------------------------------------------------- menu helpers


def remove_marked(content: str, start: str, end: str) -> str:
    pattern = re.compile(re.escape(start) + r".*?" + re.escape(end) + r"\n?", re.S)
    return pattern.sub("", content)


def menu_action() -> str:
    switcher = plugin_dir() / "bin" / "omacursor-switcher"
    setter = plugin_dir() / "bin" / "omacursor-set"
    return (
        f'theme="$({switcher})"; '
        f'if [[ $theme == default ]]; then {setter} default; '
        f'elif [[ -n $theme ]]; then {setter} "$theme"; fi'
    )


STYLE_EXTENDER_BLOCKS = (
    "omacursor",
    "omaobs",
    "omaboot",
    "omavt",
    "omahud",
)


def normalize_style_extender_menu_order(menu_path: Path) -> None:
    """Keep Extender rows in a stable file order.

    Each plugin's install-menu inserts at the top of the extensions object, so
    whichever service warms last wins the first slot and the Extenders submenu
    shuffles. Extract known blocks and rewrite them in a fixed sequence.
    """
    if not menu_path.is_file():
        return
    text = menu_path.read_text(encoding="utf-8")
    found: dict[str, str] = {}
    for name in STYLE_EXTENDER_BLOCKS:
        start, end = f"  // {name}:start", f"  // {name}:end"
        pattern = re.compile(re.escape(start) + r".*?" + re.escape(end), re.S)
        match = pattern.search(text)
        if not match:
            continue
        found[name] = match.group(0).strip("\n")
        text = pattern.sub("", text)
    if not found:
        return
    text = re.sub(r"\n{3,}", "\n\n", text)
    blocks = "\n\n".join(found[name] for name in STYLE_EXTENDER_BLOCKS if name in found)
    idx = text.rfind("}")
    if idx < 0:
        return
    head, tail = text[:idx].rstrip(), text[idx:]
    if head and not head.endswith("\n"):
        head += "\n"
    new = head + "\n" + blocks + "\n" + tail
    if not new.endswith("\n"):
        new += "\n"
    try:
        old = menu_path.read_text(encoding="utf-8")
    except OSError:
        old = ""
    if new != old:
        atomic_write(menu_path, new)

EXTENDER_PARENT = '  "appearance.extenders": {"icon": "\U000f03d8", "label": "Extenders"},'


def ensure_extender_parent(content: str) -> str:
    """Define the shared Appearance → Extenders row once, before its children."""
    if re.search(r'^[ \t]*"appearance\.extenders"[ \t]*:', content, re.M):
        return content
    brace = content.find("{")
    if brace < 0:
        raise RuntimeError("menu config has no root object")
    return content[: brace + 1] + "\n" + EXTENDER_PARENT + content[brace + 1 :]


def prune_extender_parent(content: str) -> str:
    """Drop the shared parent once the last extender child is gone."""
    if re.search(r'"appearance\.extenders\.[^"]+"', content):
        return content
    return re.sub(
        r'^[ \t]*"appearance\.extenders"[ \t]*:[ \t]*\{[^\n]*\},[ \t]*\n?',
        "",
        content,
        flags=re.M,
    )


def install_menu_entry() -> None:
    path = paths()["menu"]
    content = path.read_text(encoding="utf-8") if path.is_file() else "{\n}\n"
    content = remove_marked(content, MENU_START, MENU_END)
    entries = [
        (
            "appearance.extenders.cursor",
            {
                "icon": "󰇀",
                "label": "Cursor",
                "aliases": ["cursor", "pointer", "adwaita-cursor"],
                "description": "Preview Adwaita cursors recolored to any Omarchy palette and apply them",
                "action": menu_action(),
            },
        )
    ]
    brace = content.find("{")
    if brace < 0:
        raise RuntimeError(f"menu config has no root object: {path}")
    body = [MENU_START]
    for key, value in entries:
        body.append(f"  {json.dumps(key)}: {json.dumps(value, ensure_ascii=False)},")
    body.append(MENU_END)
    insertion = "\n".join(body) + "\n"
    updated = content[: brace + 1] + "\n" + insertion + content[brace + 1 :]
    atomic_write(path, ensure_extender_parent(updated))


    normalize_style_extender_menu_order(path)


def uninstall_menu_entry() -> None:
    path = paths()["menu"]
    if not path.is_file():
        return
    content = path.read_text(encoding="utf-8")
    if MENU_START in content:
        content = remove_marked(content, MENU_START, MENU_END)
        atomic_write(path, prune_extender_parent(content))


# --------------------------------------------------------------------------- commands


def cmd_list(_: argparse.Namespace) -> int:
    for slug in list_theme_slugs():
        print(slug)
    return 0


def cmd_current(_: argparse.Namespace) -> int:
    slug = current_omacursor_slug()
    if slug:
        print(slug)
        return 0
    return 1


def _prewarm_picker_cache(preview_root: Path) -> None:
    """Warm omarchy-menu-images' thumbnail cache in the background.

    Otherwise the first real open spends ~100 ms turning our already
    1536x864 tiles into the picker's JPEG cache. --cache-only does that and
    exits, so run it detached and at low priority: install stays quick and
    the picker opens from a warm cache.
    """
    if not preview_root.is_dir():
        return
    command = [
        "timeout",
        "120",
        "nice",
        "-n",
        "10",
        "ionice",
        "-c",
        "3",
        "omarchy-menu-images",
        "--cache-only",
        str(preview_root),
    ]
    try:
        subprocess.Popen(
            command,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
    except OSError:
        # A trimmed system may lack nice/ionice; the picker still works.
        try:
            subprocess.Popen(
                ["omarchy-menu-images", "--cache-only", str(preview_root)],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
        except OSError:
            pass


def cmd_preview(args: argparse.Namespace) -> int:
    if args.theme:
        path = generate_preview(args.theme)
        _prewarm_picker_cache(path.parent)
        print(path)
        return 0
    status = warm_previews()
    _prewarm_picker_cache(paths()["cache"] / "previews")
    return status


def cmd_generate(args: argparse.Namespace) -> int:
    if not args.theme:
        return warm_previews()
    dest = generate_cursor_theme(args.theme)
    print(dest)
    return 0


def cmd_set(args: argparse.Namespace) -> int:
    slug = slugify(args.theme)
    quiet = bool(args.quiet)
    if slug in {"default", "adwaita", "stock"}:
        revert_cursor_theme(quiet=quiet)
        return 0

    # Write into the *inactive* slot so Hyprland keeps serving the live one,
    # then flip the name — same-name overwrites are cached until reboot.
    slot = next_slot()
    generate_cursor_theme(slug, dest_name=slot)
    point_stable_symlink(slot)
    apply_cursor_theme(slot, quiet=quiet)

    state = paths()["state"]
    state.mkdir(parents=True, exist_ok=True)
    atomic_write(state / "current", slug + "\n")
    atomic_write(paths()["slot_file"], slot + "\n")
    try:
        if not _preview_fresh(preview_path(slug), _preview_fingerprint(slug)):
            generate_preview(slug)
    except Exception:  # noqa: BLE001
        pass
    if not quiet:
        note(f"set {slug} → {slot}")
    return 0


def cmd_sync(args: argparse.Namespace) -> int:
    slug = current_omarchy_slug()
    if not slug:
        if not args.quiet:
            note("no current Omarchy theme")
        return 1
    args.theme = slug
    return cmd_set(args)


def cmd_switcher(_: argparse.Namespace) -> int:
    warm_previews()
    preview_dir = paths()["cache"] / "previews"
    # omarchy-menu-images --selected needs a path under the preview dir (PNG),
    # not a bare slug — same pattern as OmaOBS / Plymouth.
    current = current_omacursor_slug() or current_omarchy_slug() or ""
    selected = ""
    if current and (preview_dir / f"{current}.png").is_file():
        selected = str(preview_dir / f"{current}.png")

    try:
        generate_default_preview()
    except Exception as error:  # noqa: BLE001
        note(f"preview default: {error}")

    # warm_previews() already busts the rows cache when it writes a tile, and
    # omarchy-menu-images notices a changed preview file by size/mtime. An
    # unconditional bust here threw away the rows on every open, turning a
    # 9 ms cached scan into a full rebuild each time.
    cmd = [
        "omarchy-menu-images",
        # Our tiles are already 1536×864. Let the picker draw them immediately
        # and warm omarchy-menu-images' JPEG cache in the background instead of
        # blocking the open on a thumbnail pass.
        "--lazy-thumbnails",
        "--print-name",
        "--show-labels",
        "--filterable",
    ]
    if selected:
        cmd.extend(["--selected", selected])
    cmd.append(str(preview_dir))

    try:
        result = subprocess.run(cmd, check=False, capture_output=True, text=True)
    except FileNotFoundError:
        note("omarchy-menu-images not found")
        return 1

    choice = (result.stdout or "").strip()
    if result.returncode != 0 and not choice:
        return result.returncode or 1
    if choice:
        print(choice)
    return 0


def cmd_install_menu(_: argparse.Namespace) -> int:
    install_menu_entry()
    note(f"menu entry → {paths()['menu']}")
    return 0


def cmd_uninstall_menu(_: argparse.Namespace) -> int:
    uninstall_menu_entry()
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="omacursor", description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)

    sub.add_parser("list", help="List Omarchy theme slugs with colors.toml").set_defaults(func=cmd_list)
    sub.add_parser("current", help="Print the last applied OmaCursor theme slug").set_defaults(
        func=cmd_current
    )

    generate = sub.add_parser("generate", help="Write Omarchy cursor theme, or warm all previews")
    generate.add_argument("theme", nargs="?", help="Theme slug or display name")
    generate.set_defaults(func=cmd_generate)

    preview = sub.add_parser("preview", help="Render mockup PNG(s)")
    preview.add_argument("theme", nargs="?", help="Theme slug; omit for all")
    preview.set_defaults(func=cmd_preview)

    set_cmd = sub.add_parser("set", help="Generate and apply recolored Adwaita cursors")
    set_cmd.add_argument("theme", help="Theme slug, display name, or 'default'")
    set_cmd.add_argument("--quiet", action="store_true")
    set_cmd.set_defaults(func=cmd_set)

    sync = sub.add_parser("sync", help="Apply the current Omarchy desktop theme to cursors")
    sync.add_argument("--quiet", action="store_true")
    sync.set_defaults(func=cmd_sync)

    sub.add_parser("switcher", help="Open the mockup picker and print the selected slug").set_defaults(
        func=cmd_switcher
    )
    sub.add_parser("install-menu", help="Add Appearance → Extenders → Cursor to the Omarchy menu").set_defaults(
        func=cmd_install_menu
    )
    sub.add_parser("uninstall-menu", help="Remove the Appearance → Extenders → Cursor menu entry").set_defaults(
        func=cmd_uninstall_menu
    )

    revert = sub.add_parser("revert", help="Restore stock Adwaita cursors")
    revert.add_argument("--quiet", action="store_true")
    revert.set_defaults(func=lambda a: (revert_cursor_theme(quiet=a.quiet), 0)[1])
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        return int(args.func(args))
    except BrokenPipeError:
        return 0
    except Exception as error:  # noqa: BLE001 — CLI boundary
        note(str(error))
        return 1


if __name__ == "__main__":
    sys.exit(main())
