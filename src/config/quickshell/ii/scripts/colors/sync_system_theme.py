#!/usr/bin/env python3
"""Sync Quickshell Material You colors.json to KDE Plasma 6, Qt (Prism/Darkly/qt6ct), Kvantum, and GTK3/GTK4."""

from __future__ import annotations

import argparse
import configparser
import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path
from typing import Dict, Tuple

XDG_CONFIG_HOME = Path(os.environ.get("XDG_CONFIG_HOME", Path.home() / ".config"))
XDG_DATA_HOME = Path(os.environ.get("XDG_DATA_HOME", Path.home() / ".local" / "share"))
XDG_STATE_HOME = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local" / "state"))

DEFAULT_COLORS_JSON = XDG_STATE_HOME / "quickshell" / "user" / "generated" / "colors.json"
DEFAULT_MATERIAL_SCSS = XDG_STATE_HOME / "quickshell" / "user" / "generated" / "material_colors.scss"


def normalize_hex(value: str, fallback: str = "#000000") -> str:
    if not isinstance(value, str):
        return fallback
    s = value.strip()
    if not s.startswith("#"):
        s = "#" + s
    if re.fullmatch(r"#[0-9a-fA-F]{6}", s):
        return s.lower()
    if re.fullmatch(r"#[0-9a-fA-F]{8}", s):
        return "#" + s[-6:].lower()
    return fallback


def hex_to_rgb_tuple(hex_color: str) -> Tuple[int, int, int]:
    h = normalize_hex(hex_color).lstrip("#")
    return int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16)


def hex_to_rgb_str(hex_color: str) -> str:
    r, g, b = hex_to_rgb_tuple(hex_color)
    return f"{r},{g},{b}"


def hex_to_argb(hex_color: str, alpha: str = "ff") -> str:
    h = normalize_hex(hex_color).lstrip("#")
    return f"#{alpha}{h}"


def relative_luminance(hex_color: str) -> float:
    r, g, b = hex_to_rgb_tuple(hex_color)
    return (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255.0


def load_colors(colors_json_path: Path, scss_path: Path) -> Dict[str, str]:
    raw: Dict[str, str] = {}
    if colors_json_path.is_file():
        data = json.loads(colors_json_path.read_text(encoding="utf-8"))
        if isinstance(data, dict):
            for k, v in data.items():
                if isinstance(v, str):
                    raw[k] = normalize_hex(v)
                elif isinstance(v, dict):
                    for subk in ("default", "dark", "light"):
                        if isinstance(v.get(subk), str):
                            raw[k] = normalize_hex(v[subk])
                            break
    elif scss_path.is_file():
        for line in scss_path.read_text(encoding="utf-8").splitlines():
            m = re.match(r"^\s*\$([A-Za-z0-9_]+)\s*:\s*(#[0-9a-fA-F]{6})\s*;", line)
            if m:
                key = re.sub(r"([a-z0-9])([A-Z])", r"\1_\2", m.group(1)).lower()
                raw[key] = m.group(2).lower()
    else:
        raise FileNotFoundError(f"Neither {colors_json_path} nor {scss_path} exists")

    bg = raw.get("background") or raw.get("surface") or "#151217"
    is_dark = relative_luminance(bg) < 0.5

    defaults = {
        "background": "#151217" if is_dark else "#fef7ff",
        "on_background": "#e7e0e8" if is_dark else "#1d1b20",
        "surface": bg,
        "surface_dim": "#151217" if is_dark else "#ded8e1",
        "surface_bright": "#3b383e" if is_dark else "#fef7ff",
        "surface_container_lowest": "#0f0d12" if is_dark else "#ffffff",
        "surface_container_low": "#1d1a20" if is_dark else "#f7f2fa",
        "surface_container": "#211e24" if is_dark else "#f3edf7",
        "surface_container_high": "#2c292f" if is_dark else "#ece6f0",
        "surface_container_highest": "#37333a" if is_dark else "#e6e0e9",
        "on_surface": "#e7e0e8" if is_dark else "#1d1b20",
        "surface_variant": "#4a454e" if is_dark else "#e7e0ec",
        "on_surface_variant": "#ccc4ce" if is_dark else "#49454f",
        "inverse_surface": "#e7e0e8" if is_dark else "#322f35",
        "inverse_on_surface": "#322f35" if is_dark else "#f5eff7",
        "inverse_primary": "#6750a4" if is_dark else "#dab9ff",
        "surface_tint": "#dab9ff" if is_dark else "#6750a4",
        "outline": "#958e98" if is_dark else "#79747e",
        "outline_variant": "#4a454e" if is_dark else "#cac4d0",
        "shadow": "#000000",
        "scrim": "#000000",
        "primary": "#dab9ff" if is_dark else "#6750a4",
        "on_primary": "#3f1e62" if is_dark else "#ffffff",
        "primary_container": "#543876" if is_dark else "#eaddff",
        "on_primary_container": "#efdbff" if is_dark else "#21005d",
        "secondary": "#d0c1da" if is_dark else "#625b71",
        "on_secondary": "#362c3f" if is_dark else "#ffffff",
        "secondary_container": "#4d4257" if is_dark else "#e8def8",
        "on_secondary_container": "#eddcf6" if is_dark else "#1d192b",
        "tertiary": "#f2b8c6" if is_dark else "#7d5260",
        "on_tertiary": "#4b2530" if is_dark else "#ffffff",
        "tertiary_container": "#643b46" if is_dark else "#ffd8e4",
        "on_tertiary_container": "#ffd9e2" if is_dark else "#31111d",
        "error": "#ffb4ab" if is_dark else "#b3261e",
        "on_error": "#690005" if is_dark else "#ffffff",
        "error_container": "#93000a" if is_dark else "#f9dedc",
        "on_error_container": "#ffdad6" if is_dark else "#410e0b",
        "success": "#b5ccba" if is_dark else "#4f6354",
        "on_success": "#213528" if is_dark else "#ffffff",
        "success_container": "#374b3e" if is_dark else "#d1e8d5",
        "on_success_container": "#d1e8d5" if is_dark else "#0c1f13",
    }
    merged = dict(defaults)
    merged.update(raw)
    return merged


def resolve_surface_roles(c: Dict[str, str], is_dark: bool) -> Dict[str, str]:
    """Map Material 3 tokens onto upstream end-4 layer surfaces (colLayer1..colLayer4).

    Avoids raw background / surface_container_lowest on primary views and window chrome
    so dark themes keep crisp elevation steps across View, Window/Sidebar, Header, Button,
    and Tooltip/Popover surfaces.
    """
    if is_dark:
        return {
            "view_bg": c["surface_container_low"],            # Layer 1: recessed content pane
            "view_alt": c["surface_container"],               # Layer 2: alternating rows
            "window_bg": c["surface_container"],              # Layer 2: window chrome / sidebar
            "window_alt": c["surface_container_high"],        # Layer 3: secondary window surface
            "complementary_bg": c["surface_container"],       # Layer 2: side panels / docks
            "complementary_alt": c["surface_container_high"],
            "header_bg": c["surface_container_high"],         # Layer 3: active titlebar / toolbar
            "header_alt": c["surface_container"],
            "header_inactive_bg": c["surface_container"],     # Layer 2: unfocused header
            "header_inactive_alt": c["surface_container_low"],
            "button_bg": c["surface_container_high"],         # Layer 3: interactive controls
            "button_alt": c["surface_container_highest"],     # Layer 4: hover / alternate control
            "card_bg": c["surface_container_high"],           # Layer 3: cards & dialogs
            "dialog_bg": c["surface_container_high"],
            "tooltip_bg": c["surface_container_highest"],     # Layer 4: tooltips & popovers
            "tooltip_alt": c["surface_container_high"],
            "light_bevel": c["surface_container_highest"],
            "midlight_bevel": c["surface_container_high"],
            "mid_bevel": c["outline_variant"],
            "dark_bevel": c["surface"],
            "disabled_effect": c["surface_container"],
            "inactive_effect": c["surface_container_lowest"],
            "insensitive_bg": c["surface_container_low"],
            "sidebar_bg": c["surface_container"],
            "sidebar_backdrop": c["surface_container_low"],
            "secondary_sidebar_bg": c["surface_container_low"],
        }
    return {
        "view_bg": c["surface_container_lowest"],             # Pure light content canvas
        "view_alt": c["surface_container_low"],
        "window_bg": c["surface_container_low"],              # Subtle tinted window chrome
        "window_alt": c["surface_container"],
        "complementary_bg": c["surface_container"],
        "complementary_alt": c["surface_container_high"],
        "header_bg": c["surface_container"],
        "header_alt": c["surface_container_low"],
        "header_inactive_bg": c["surface_container_low"],
        "header_inactive_alt": c["surface"],
        "button_bg": c["surface_container_high"],
        "button_alt": c["surface_container_highest"],
        "card_bg": c["surface_container"],
        "dialog_bg": c["surface_container"],
        "tooltip_bg": c["surface_container_highest"],
        "tooltip_alt": c["surface_container_high"],
        "light_bevel": c["surface_bright"],
        "midlight_bevel": c["surface_container"],
        "mid_bevel": c["outline_variant"],
        "dark_bevel": c["outline"],
        "disabled_effect": c["surface_container"],
        "inactive_effect": c["surface_dim"],
        "insensitive_bg": c["surface_dim"],
        "sidebar_bg": c["surface_container_low"],
        "sidebar_backdrop": c["surface"],
        "secondary_sidebar_bg": c["surface_container"],
    }


def run_cmd(cmd: list[str], quiet: bool = True) -> subprocess.CompletedProcess | None:
    if not shutil.which(cmd[0]):
        return None
    return subprocess.run(
        cmd,
        stdout=subprocess.DEVNULL if quiet else None,
        stderr=subprocess.DEVNULL if quiet else None,
        text=True,
        check=False,
    )


def build_kde_colors_ini(c: Dict[str, str], is_dark: bool, scheme_id: str, display_name: str) -> str:
    s = resolve_surface_roles(c, is_dark)
    inactive_enable = "true" if is_dark else "false"

    def color_block(bg_norm: str, bg_alt: str, fg_norm: str, fg_inact: str | None = None) -> str:
        fgi = fg_inact or c["outline"]
        return "\n".join(
            [
                f"BackgroundAlternate={hex_to_rgb_str(bg_alt)}",
                f"BackgroundNormal={hex_to_rgb_str(bg_norm)}",
                f"DecorationFocus={hex_to_rgb_str(c['primary'])}",
                f"DecorationHover={hex_to_rgb_str(c['primary'])}",
                f"ForegroundActive={hex_to_rgb_str(c['primary'])}",
                f"ForegroundInactive={hex_to_rgb_str(fgi)}",
                f"ForegroundLink={hex_to_rgb_str(c['primary'])}",
                f"ForegroundNegative={hex_to_rgb_str(c['error'])}",
                f"ForegroundNeutral={hex_to_rgb_str(c['tertiary'])}",
                f"ForegroundNormal={hex_to_rgb_str(fg_norm)}",
                f"ForegroundPositive={hex_to_rgb_str(c['success'])}",
                f"ForegroundVisited={hex_to_rgb_str(c['tertiary'])}",
            ]
        )

    return f"""[ColorEffects:Disabled]
ChangeSelectionColor=
Color={hex_to_rgb_str(s['disabled_effect'])}
ColorAmount=0.5
ColorEffect=3
ContrastAmount=0.65
ContrastEffect=1
Enable=true
IntensityAmount=0.1
IntensityEffect=2

[ColorEffects:Inactive]
ChangeSelectionColor=true
Color={hex_to_rgb_str(s['inactive_effect'])}
ColorAmount=0.025
ColorEffect=2
ContrastAmount=0.1
ContrastEffect=2
Enable={inactive_enable}
IntensityAmount=0
IntensityEffect=0

[Colors:Button]
{color_block(s['button_bg'], s['button_alt'], c['on_surface'])}

[Colors:Complementary]
{color_block(s['complementary_bg'], s['complementary_alt'], c['on_surface_variant'])}

[Colors:Header]
{color_block(s['header_bg'], s['header_alt'], c['on_surface'])}

[Colors:Header][Inactive]
{color_block(s['header_inactive_bg'], s['header_inactive_alt'], c['on_surface_variant'], c['outline'])}

[Colors:Selection]
BackgroundAlternate={hex_to_rgb_str(c['primary'])}
BackgroundNormal={hex_to_rgb_str(c['primary_container'])}
DecorationFocus={hex_to_rgb_str(c['primary'])}
DecorationHover={hex_to_rgb_str(c['primary'])}
ForegroundActive={hex_to_rgb_str(c['on_primary_container'])}
ForegroundInactive={hex_to_rgb_str(c['on_primary_container'])}
ForegroundLink={hex_to_rgb_str(c['on_primary_container'])}
ForegroundNegative={hex_to_rgb_str(c['error'])}
ForegroundNeutral={hex_to_rgb_str(c['tertiary'])}
ForegroundNormal={hex_to_rgb_str(c['on_primary_container'])}
ForegroundPositive={hex_to_rgb_str(c['success'])}
ForegroundVisited={hex_to_rgb_str(c['tertiary'])}

[Colors:Tooltip]
{color_block(s['tooltip_bg'], s['tooltip_alt'], c['on_surface'])}

[Colors:View]
{color_block(s['view_bg'], s['view_alt'], c['on_surface'])}

[Colors:Window]
{color_block(s['window_bg'], s['window_alt'], c['on_surface_variant'])}

[General]
ColorScheme={scheme_id}
Name={display_name}
shadeSortColumn=true

[WM]
activeBackground={hex_to_rgb_str(s['header_bg'])}
activeBlend={hex_to_rgb_str(c['on_surface'])}
activeForeground={hex_to_rgb_str(c['on_surface'])}
inactiveBackground={hex_to_rgb_str(s['header_inactive_bg'])}
inactiveBlend={hex_to_rgb_str(c['on_surface_variant'])}
inactiveForeground={hex_to_rgb_str(c['on_surface_variant'])}
"""


def write_atomic(path: Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(content, encoding="utf-8")
    tmp.replace(path)


def kread_kdeglobals(group: str, key: str) -> str:
    if shutil.which("kreadconfig6"):
        res = subprocess.run(
            ["kreadconfig6", "--file", "kdeglobals", "--group", group, "--key", key],
            capture_output=True,
            text=True,
            check=False,
        )
        if res.returncode == 0:
            return res.stdout.strip()
    return ""


def kwrite_kdeglobals(group: str, key: str, value: str) -> None:
    if shutil.which("kwriteconfig6"):
        run_cmd(["kwriteconfig6", "--file", "kdeglobals", "--group", group, "--key", key, value])


def sync_kde(c: Dict[str, str], is_dark: bool, widget_style: str | None) -> None:
    schemes_dir = XDG_DATA_HOME / "color-schemes"
    schemes_dir.mkdir(parents=True, exist_ok=True)

    base = "MaterialYouDark" if is_dark else "MaterialYouLight"
    display_base = "Material You Dark" if is_dark else "Material You Light"

    # Keep canonical MaterialYouDark.colors / MaterialYouLight.colors up to date
    write_atomic(schemes_dir / f"{base}.colors", build_kde_colors_ini(c, is_dark, base, display_base))

    # Ping-pong scheme name so plasma-apply-colorscheme never skips on same name
    current_scheme = kread_kdeglobals("General", "ColorScheme")
    next_scheme = f"{base}B" if current_scheme == f"{base}A" else f"{base}A"
    next_display = f"{display_base} ({'B' if next_scheme.endswith('B') else 'A'})"
    next_ini = build_kde_colors_ini(c, is_dark, next_scheme, next_display)
    write_atomic(schemes_dir / f"{next_scheme}.colors", next_ini)

    applied = False
    if shutil.which("plasma-apply-colorscheme"):
        res = run_cmd(["plasma-apply-colorscheme", next_scheme])
        applied = res is not None and res.returncode == 0

    if not applied:
        # Fallback: materialize [Colors:*] and [WM] directly into kdeglobals via kwriteconfig6
        section = ""
        for line in next_ini.splitlines():
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            if line.startswith("[") and line.endswith("]"):
                section = line[1:-1]
                continue
            if "=" in line and section:
                k, v = line.split("=", 1)
                if "][" in section:
                    groups = section.split("][")
                    cmd = ["kwriteconfig6", "--file", "kdeglobals"]
                    for g in groups:
                        cmd.extend(["--group", g])
                    cmd.extend(["--key", k, v])
                    run_cmd(cmd)
                else:
                    kwrite_kdeglobals(section, k, v)

    primary_rgb = hex_to_rgb_str(c["primary"])
    kwrite_kdeglobals("General", "AccentColor", primary_rgb)
    kwrite_kdeglobals("General", "LastUsedCustomAccentColor", primary_rgb)

    if widget_style:
        kwrite_kdeglobals("KDE", "widgetStyle", widget_style)
    elif not kread_kdeglobals("KDE", "widgetStyle"):
        kwrite_kdeglobals("KDE", "widgetStyle", "darkly")

    # Broadcast KGlobalSettings::PaletteChanged (type=0, arg=0) to Qt6/KF6 apps & xdg-desktop-portal-kde
    run_cmd([
        "dbus-send", "--session", "--type=signal",
        "/KGlobalSettings", "org.kde.KGlobalSettings.notifyChange",
        "int32:0", "int32:0",
    ])
    run_cmd(["qdbus6", "org.kde.KWin", "/KWin", "reconfigure"])


def sync_kvantum(c: Dict[str, str], is_dark: bool) -> None:
    s = resolve_surface_roles(c, is_dark)
    kv_dir = XDG_CONFIG_HOME / "Kvantum"
    theme_dir = kv_dir / "MaterialAdw"
    theme_dir.mkdir(parents=True, exist_ok=True)

    kv_main = kv_dir / "kvantum.kvconfig"
    if kv_main.is_file():
        lines = kv_main.read_text(encoding="utf-8").splitlines()
        updated = False
        out = []
        for line in lines:
            if re.match(r"^\s*theme\s*=", line):
                out.append("theme=MaterialAdw")
                updated = True
            else:
                out.append(line)
        if not updated:
            out.append("theme=MaterialAdw")
        write_atomic(kv_main, "\n".join(out) + "\n")
    else:
        write_atomic(kv_main, "[General]\ntheme=MaterialAdw\n")

    kv_colors = {
        "window.color": s["window_bg"],
        "base.color": s["view_bg"],
        "alt.base.color": s["view_alt"],
        "button.color": s["button_bg"],
        "light.color": s["light_bevel"],
        "mid.light.color": s["midlight_bevel"],
        "dark.color": s["dark_bevel"],
        "mid.color": s["mid_bevel"],
        "highlight.color": c["primary_container"],
        "inactive.highlight.color": c["secondary_container"],
        "tooltip.base.color": s["tooltip_bg"],
        "text.color": c["on_surface"],
        "window.text.color": c["on_surface_variant"],
        "button.text.color": c["on_surface"],
        "disabled.text.color": c["outline"],
        "tooltip.text.color": c["on_surface"],
        "highlight.text.color": c["on_primary_container"],
        "link.color": c["primary"],
        "link.visited.color": c["tertiary"],
        "progress.indicator.text.color": c["on_primary_container"],
    }

    kvconfig_path = theme_dir / "MaterialAdw.kvconfig"
    if kvconfig_path.is_file():
        lines = kvconfig_path.read_text(encoding="utf-8").splitlines()
        seen = set()
        out = []
        in_general = False
        general_end_idx = -1
        for line in lines:
            stripped = line.strip()
            if stripped.startswith("[") and stripped.endswith("]"):
                if in_general:
                    general_end_idx = len(out)
                in_general = stripped in ("[%General]", "[General]")
                out.append(line)
                continue
            if in_general and "=" in line and not stripped.startswith("#"):
                key = line.split("=", 1)[0].strip()
                if key in kv_colors:
                    out.append(f"{key}={kv_colors[key]}")
                    seen.add(key)
                    continue
            out.append(line)
        missing = [f"{k}={v}" for k, v in kv_colors.items() if k not in seen]
        if missing:
            if general_end_idx >= 0:
                out[general_end_idx:general_end_idx] = missing
            elif any(l.strip() in ("[%General]", "[General]") for l in out):
                out.extend(missing)
            else:
                out.insert(0, "[%General]")
                out[1:1] = missing
        write_atomic(kvconfig_path, "\n".join(out) + "\n")
    else:
        body = ["[%General]"] + [f"{k}={v}" for k, v in kv_colors.items()]
        write_atomic(kvconfig_path, "\n".join(body) + "\n")

    # Render MaterialAdw.svg from an immutable template if present
    svg_tmpl = theme_dir / "MaterialAdw.svg.tmpl"
    if svg_tmpl.is_file():
        svg_text = svg_tmpl.read_text(encoding="utf-8")
        for token, val in c.items():
            svg_text = svg_text.replace(f"{{{{{token}}}}}", val)
        write_atomic(theme_dir / "MaterialAdw.svg", svg_text)


def update_ini_section(path: Path, section: str, updates: Dict[str, str]) -> None:
    parser = configparser.ConfigParser(interpolation=None)
    parser.optionxform = str
    if path.is_file():
        parser.read(path, encoding="utf-8")
    if not parser.has_section(section):
        parser.add_section(section)
    for k, v in updates.items():
        parser.set(section, k, v)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    with tmp.open("w", encoding="utf-8") as fh:
        parser.write(fh, space_around_delimiters=False)
    tmp.replace(path)


def sync_gtk(c: Dict[str, str], is_dark: bool) -> None:
    s = resolve_surface_roles(c, is_dark)
    shade = "rgba(0, 0, 0, 0.36)" if is_dark else "rgba(0, 0, 0, 0.12)"
    css = f"""/* Generated by Quickshell sync_system_theme.py from Material You colors.json */
@define-color accent_color {c['primary']};
@define-color accent_bg_color {c['primary']};
@define-color accent_fg_color {c['on_primary']};

@define-color destructive_color {c['error']};
@define-color destructive_bg_color {c['error_container']};
@define-color destructive_fg_color {c['on_error_container']};

@define-color success_color {c['success']};
@define-color success_bg_color {c['success_container']};
@define-color success_fg_color {c['on_success_container']};

@define-color warning_color {c['tertiary']};
@define-color warning_bg_color {c['tertiary_container']};
@define-color warning_fg_color {c['on_tertiary_container']};

@define-color error_color {c['error']};
@define-color error_bg_color {c['error_container']};
@define-color error_fg_color {c['on_error_container']};

@define-color window_bg_color {s['window_bg']};
@define-color window_fg_color {c['on_surface']};

@define-color view_bg_color {s['view_bg']};
@define-color view_fg_color {c['on_surface']};

@define-color overview_bg_color {s['view_bg']};
@define-color overview_fg_color {c['on_surface']};

@define-color headerbar_bg_color {s['header_bg']};
@define-color headerbar_fg_color {c['on_surface']};
@define-color headerbar_border_color {c['outline_variant']};
@define-color headerbar_backdrop_color {s['header_inactive_bg']};
@define-color headerbar_shade_color {shade};

@define-color card_bg_color {s['card_bg']};
@define-color card_fg_color {c['on_surface']};
@define-color card_shade_color {shade};

@define-color dialog_bg_color {s['dialog_bg']};
@define-color dialog_fg_color {c['on_surface']};

@define-color popover_bg_color {s['tooltip_bg']};
@define-color popover_fg_color {c['on_surface']};

@define-color sidebar_bg_color {s['sidebar_bg']};
@define-color sidebar_fg_color {c['on_surface_variant']};
@define-color sidebar_backdrop_color {s['sidebar_backdrop']};
@define-color sidebar_border_color {c['outline_variant']};
@define-color secondary_sidebar_bg_color {s['secondary_sidebar_bg']};
@define-color secondary_sidebar_fg_color {c['on_surface_variant']};
@define-color sidebar_row_active_bg_color {c['secondary_container']};
@define-color sidebar_row_active_fg_color {c['on_secondary_container']};

/* Legacy GTK3 compatibility aliases */
@define-color theme_bg_color @window_bg_color;
@define-color theme_fg_color @window_fg_color;
@define-color theme_base_color @view_bg_color;
@define-color theme_text_color @view_fg_color;
@define-color theme_selected_bg_color @accent_bg_color;
@define-color theme_selected_fg_color @accent_fg_color;
@define-color insensitive_bg_color {s['insensitive_bg']};
@define-color insensitive_fg_color {c['outline']};
@define-color borders {c['outline_variant']};
"""

    # Breeze GTK theme color defines (kde-gtk-config format), so GTK apps
    # using the Breeze theme follow the same Material You palette.
    breeze_map = {
        "borders": c["outline_variant"], "content_view_bg": s["view_bg"],
        "error_color": c["error"], "error_color_backdrop": c["error"],
        "error_color_insensitive": c["outline"], "error_color_insensitive_backdrop": c["outline"],
        "insensitive_base_color": s["window_bg"], "insensitive_base_fg_color": c["outline"],
        "insensitive_bg_color": s["window_bg"], "insensitive_borders": c["outline_variant"],
        "insensitive_fg_color": c["outline"], "insensitive_selected_bg_color": s["window_bg"],
        "insensitive_selected_fg_color": c["outline"],
        "insensitive_unfocused_bg_color": s["window_bg"], "insensitive_unfocused_fg_color": c["outline"],
        "insensitive_unfocused_selected_bg_color": s["window_bg"],
        "insensitive_unfocused_selected_fg_color": c["outline"],
        "link_color": c["primary"], "link_visited_color": c["secondary"],
        "success_color": c["success"], "success_color_backdrop": c["success"],
        "success_color_insensitive": c["outline"], "success_color_insensitive_backdrop": c["outline"],
        "theme_base_color": s["view_bg"], "theme_bg_color": s["window_bg"],
        "theme_button_background_backdrop": s["button_bg"],
        "theme_button_background_backdrop_insensitive": s["window_bg"],
        "theme_button_background_insensitive": s["window_bg"],
        "theme_button_background_normal": s["button_bg"],
        "theme_button_decoration_focus": c["primary"],
        "theme_button_decoration_focus_backdrop": c["primary"],
        "theme_button_decoration_focus_backdrop_insensitive": c["outline"],
        "theme_button_decoration_focus_insensitive": c["outline"],
        "theme_button_decoration_hover": c["primary"],
        "theme_button_decoration_hover_backdrop": c["primary"],
        "theme_button_decoration_hover_backdrop_insensitive": c["outline"],
        "theme_button_decoration_hover_insensitive": c["outline"],
        "theme_button_foreground_active": c["on_primary"],
        "theme_button_foreground_active_backdrop": c["on_surface_variant"],
        "theme_button_foreground_active_backdrop_insensitive": c["outline"],
        "theme_button_foreground_active_insensitive": c["outline"],
        "theme_button_foreground_backdrop": c["on_surface"],
        "theme_button_foreground_backdrop_insensitive": c["outline"],
        "theme_button_foreground_insensitive": c["outline"],
        "theme_button_foreground_normal": c["on_surface"],
        "theme_fg_color": c["on_surface_variant"],
        "theme_header_background": s["header_bg"],
        "theme_header_background_backdrop": s["header_inactive_bg"],
        "theme_header_background_light": s["header_bg"],
        "theme_header_foreground": c["on_surface_variant"],
        "theme_header_foreground_backdrop": c["on_surface_variant"],
        "theme_header_foreground_insensitive": c["on_surface_variant"],
        "theme_header_foreground_insensitive_backdrop": c["on_surface_variant"],
        "theme_hovering_selected_bg_color": c["primary_fixed_dim"],
        "theme_selected_bg_color": c["primary"], "theme_selected_fg_color": c["on_primary"],
        "theme_text_color": c["on_surface"],
        "theme_titlebar_background": s["header_bg"],
        "theme_titlebar_background_backdrop": s["header_inactive_bg"],
        "theme_titlebar_background_light": s["header_bg"],
        "theme_titlebar_foreground": c["on_surface_variant"],
        "theme_titlebar_foreground_backdrop": c["on_surface_variant"],
        "theme_titlebar_foreground_insensitive": c["on_surface_variant"],
        "theme_titlebar_foreground_insensitive_backdrop": c["on_surface_variant"],
        "theme_unfocused_base_color": s["view_bg"], "theme_unfocused_bg_color": s["window_bg"],
        "theme_unfocused_fg_color": c["on_surface_variant"],
        "theme_unfocused_selected_bg_color": c["secondary_container"],
        "theme_unfocused_selected_bg_color_alt": c["secondary_container"],
        "theme_unfocused_selected_fg_color": c["on_secondary_container"],
        "theme_unfocused_text_color": c["on_surface"],
        "theme_unfocused_view_bg_color": s["window_bg"],
        "theme_unfocused_view_text_color": c["outline"],
        "theme_view_active_decoration_color": c["inverse_primary"],
        "theme_view_hover_decoration_color": c["inverse_primary"],
        "tooltip_background": s["tooltip_bg"], "tooltip_border": c["outline_variant"],
        "tooltip_text": c["on_surface"],
        "unfocused_borders": c["outline_variant"],
        "unfocused_insensitive_borders": c["outline_variant"],
        "warning_color": c["tertiary"], "warning_color_backdrop": c["tertiary"],
        "warning_color_insensitive": c["outline"],
        "warning_color_insensitive_backdrop": c["outline"],
    }
    css += "\n/* Breeze GTK defines */\n" + "".join(
        f"@define-color {k}_breeze {v};\n" for k, v in sorted(breeze_map.items())
    )

    gtk_theme = "Breeze"
    prefer_dark = "1" if is_dark else "0"

    for ver in ("gtk-3.0", "gtk-4.0"):
        gdir = XDG_CONFIG_HOME / ver
        gdir.mkdir(parents=True, exist_ok=True)
        write_atomic(gdir / "colors.css", css)

        gtk_css = gdir / "gtk.css"
        if gtk_css.is_file():
            existing = gtk_css.read_text(encoding="utf-8")
            if "colors.css" not in existing:
                write_atomic(gtk_css, "@import 'colors.css';\n" + existing)
        else:
            write_atomic(gtk_css, "@import 'colors.css';\n")

        update_ini_section(
            gdir / "settings.ini",
            "Settings",
            {
                "gtk-theme-name": gtk_theme,
                "gtk-application-prefer-dark-theme": prefer_dark,
            },
        )

    run_cmd([
        "gsettings", "set", "org.gnome.desktop.interface",
        "color-scheme", "prefer-dark" if is_dark else "prefer-light",
    ])
    run_cmd(["gsettings", "set", "org.gnome.desktop.interface", "gtk-theme", gtk_theme])
    # xsettingsd overrides settings.ini for GTK apps; keep it in sync.
    xs = XDG_CONFIG_HOME / "xsettingsd" / "xsettingsd.conf"
    if xs.is_file():
        text = xs.read_text(encoding="utf-8")
        text = re.sub(r'^Net/ThemeName .*$', f'Net/ThemeName "{gtk_theme}"', text, flags=re.M)
        write_atomic(xs, text)
        run_cmd(["pkill", "-HUP", "xsettingsd"])


def sync_qtct(c: Dict[str, str], is_dark: bool, widget_style: str | None) -> None:
    s = resolve_surface_roles(c, is_dark)
    fg = "#fefefe" if c["on_surface"] == "#ffffff" else c["on_surface"]
    fg_window = "#fefefe" if c["on_surface_variant"] == "#ffffff" else c["on_surface_variant"]
    fg_sel = "#fefefe" if c["on_primary_container"] == "#ffffff" else c["on_primary_container"]
    fg_sel_inact = "#fefefe" if c["on_secondary_container"] == "#ffffff" else c["on_secondary_container"]

    active_21 = [
        hex_to_argb(fg_window),             # 0 WindowText
        hex_to_argb(s["button_bg"]),        # 1 Button
        hex_to_argb(s["light_bevel"]),      # 2 Light
        hex_to_argb(s["midlight_bevel"]),   # 3 Midlight
        hex_to_argb(s["dark_bevel"]),       # 4 Dark
        hex_to_argb(s["mid_bevel"]),        # 5 Mid
        hex_to_argb(fg),                    # 6 Text
        hex_to_argb(fg),                    # 7 BrightText
        hex_to_argb(fg),                    # 8 ButtonText
        hex_to_argb(s["view_bg"]),          # 9 Base
        hex_to_argb(s["window_bg"]),        # 10 Window
        hex_to_argb(c["shadow"]),           # 11 Shadow
        hex_to_argb(c["primary_container"]),  # 12 Highlight
        hex_to_argb(fg_sel),                # 13 HighlightedText
        hex_to_argb(c["primary"]),          # 14 Link
        hex_to_argb(c["tertiary"]),         # 15 LinkVisited
        hex_to_argb(s["view_alt"]),         # 16 AlternateBase
        "#ff000000",                        # 17 NoRole
        hex_to_argb(s["tooltip_bg"]),       # 18 ToolTipBase
        hex_to_argb(fg),                    # 19 ToolTipText
        hex_to_argb(c["outline"]),          # 20 PlaceholderText
    ]
    active_22 = active_21 + [hex_to_argb(c["primary"])]  # 21 Accent (Qt 6.6+)

    inactive_21 = list(active_21)
    inactive_21[12] = hex_to_argb(c["secondary_container"])
    inactive_21[13] = hex_to_argb(fg_sel_inact)
    inactive_22 = inactive_21 + [hex_to_argb(c["secondary"])]

    disabled_21 = list(active_21)
    dim_text = hex_to_argb(c["outline"], "b3")
    for idx in (0, 6, 8, 13, 19):
        disabled_21[idx] = dim_text
    disabled_21[12] = hex_to_argb(s["button_bg"])
    disabled_22 = disabled_21 + [hex_to_argb(c["outline"])]

    style = widget_style or kread_kdeglobals("KDE", "widgetStyle") or "darkly"

    for qtct_name, include_accent in (("qt6ct", True), ("qt5ct", False)):
        qdir = XDG_CONFIG_HOME / qtct_name
        if qtct_name == "qt5ct" and not qdir.exists() and not shutil.which("qt5ct"):
            continue
        colors_file = qdir / "colors" / "MaterialYou.conf"
        act = active_22 if include_accent else active_21
        inact = inactive_22 if include_accent else inactive_21
        dis = disabled_22 if include_accent else disabled_21
        scheme_text = (
            "[ColorScheme]\n"
            f"active_colors={', '.join(act)}\n"
            f"disabled_colors={', '.join(dis)}\n"
            f"inactive_colors={', '.join(inact)}\n"
        )
        write_atomic(colors_file, scheme_text)
        update_ini_section(
            qdir / f"{qtct_name}.conf",
            "Appearance",
            {
                "color_scheme_path": str(colors_file),
                "custom_palette": "true",
                "style": style,
                "standard_dialogs": "xdgdesktopportal",
            },
        )


def main() -> int:
    parser = argparse.ArgumentParser(description="Sync Quickshell Material You colors to KDE/Qt/Kvantum/GTK")
    parser.add_argument("--colors-json", type=Path, default=DEFAULT_COLORS_JSON)
    parser.add_argument("--scss", type=Path, default=DEFAULT_MATERIAL_SCSS)
    parser.add_argument("--mode", choices=("dark", "light", "auto"), default="auto")
    parser.add_argument("--widget-style", default=None, help="Optional KDE widgetStyle override (e.g. darkly or kvantum)")
    parser.add_argument("--skip-kde", action="store_true")
    parser.add_argument("--skip-kvantum", action="store_true")
    parser.add_argument("--skip-gtk", action="store_true")
    parser.add_argument("--skip-qtct", action="store_true")
    args = parser.parse_args()

    try:
        colors = load_colors(args.colors_json, args.scss)
    except Exception as exc:
        print(f"[sync_system_theme] Failed to load colors: {exc}", file=sys.stderr)
        return 1

    if args.mode == "auto":
        is_dark = relative_luminance(colors["background"]) < 0.5
    else:
        is_dark = args.mode == "dark"

    if not args.skip_kde:
        sync_kde(colors, is_dark, args.widget_style)
        if not args.skip_gtk:
            # Wait briefly so kded6 kde-gtk-config finishes before writing Material 3 colors.css
            time.sleep(0.25)

    if not args.skip_kvantum:
        sync_kvantum(colors, is_dark)

    if not args.skip_gtk:
        sync_gtk(colors, is_dark)

    if not args.skip_qtct:
        sync_qtct(colors, is_dark, args.widget_style)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())