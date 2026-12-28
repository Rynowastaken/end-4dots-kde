#!/usr/bin/env python3
"""Helper for end-4 window/workspace actions on KDE Plasma 6 Wayland lacking native KWin shortcuts.

Commands:
  float-toggle          Toggle active window between floating (un-tiled/un-maximized) and maximized
  scratchpad-send       Stash the active window into the scratchpad stack and minimize it
  scratchpad-toggle     Toggle the top scratchpad window on the current virtual desktop
  desktop-delta <N>     Jump N virtual desktops forward/backward (e.g. -5 or +5, clamped)
  desktop-busy <dir>    Switch to previous (-1) or next (+1) occupied virtual desktop
  resize <W> <H>        Resize active window to exact WxH (e.g. 640 480)
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import uuid
from pathlib import Path

STATE_DIR = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state")) / "qs-ii-kde-keybinds"
SCRATCHPAD_FILE = STATE_DIR / "scratchpad.json"


def _qdbus_bin() -> str:
    for name in ("qdbus6", "qdbus-qt6", "qdbus"):
        exe = shutil.which(name)
        if exe:
            return exe
    raise RuntimeError("qdbus6 not found on PATH")


def _run_kwin_oneshot(js_code: str) -> None:
    """Load, run, and unload a temporary KWin 6 JS script via org.kde.KWin /Scripting."""
    qdbus = _qdbus_bin()
    plugin_name = f"qs_ii_act_{uuid.uuid4().hex[:10]}"
    fd, tmp_path = tempfile.mkstemp(prefix=f"{plugin_name}_", suffix=".js")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(js_code)
        res = subprocess.run(
            [qdbus, "org.kde.KWin", "/Scripting", "org.kde.kwin.Scripting.loadScript", tmp_path, plugin_name],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            check=False,
        )
        script_id = res.stdout.strip()
        if res.returncode != 0 or not script_id:
            return
        subprocess.run(
            [qdbus, "org.kde.KWin", f"/Scripting/Script{script_id}", "org.kde.kwin.Script.run"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
        )
        subprocess.run(
            [qdbus, "org.kde.KWin", "/Scripting", "org.kde.kwin.Scripting.unloadScript", plugin_name],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
        )
    finally:
        try:
            os.unlink(tmp_path)
        except OSError:
            pass


def _bridge_get_state() -> dict:
    """Fetch current window/desktop snapshot from org.kde.qs /bridge."""
    qdbus = _qdbus_bin()
    res = subprocess.run(
        [qdbus, "org.kde.qs", "/bridge", "org.kde.qs.bridge.getWindows"],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        check=False,
    )
    if res.returncode != 0 or not res.stdout.strip():
        return {}
    try:
        return json.loads(res.stdout)
    except json.JSONDecodeError:
        return {}


def _load_scratchpad() -> list[str]:
    if not SCRATCHPAD_FILE.exists():
        return []
    try:
        data = json.loads(SCRATCHPAD_FILE.read_text(encoding="utf-8"))
        if isinstance(data, list):
            return [str(x) for x in data if x]
    except (OSError, json.JSONDecodeError):
        pass
    return []


def _save_scratchpad(ids: list[str]) -> None:
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    SCRATCHPAD_FILE.write_text(json.dumps(ids, indent=2) + "\n", encoding="utf-8")


def _notify(title: str, body: str) -> None:
    exe = shutil.which("notify-send")
    if exe:
        subprocess.run([exe, title, body, "-a", "Quickshell"], check=False)


def cmd_float_toggle() -> int:
    js = """
    var w = workspace.activeWindow;
    if (w && !w.desktopWindow && !w.dock) {
        var area = workspace.clientArea(KWin.MaximizeArea, w);
        var g = w.frameGeometry;
        var isTiledOrMax = (w.tile !== null && w.tile !== undefined) ||
            (Math.abs(g.width - area.width) <= 8 && Math.abs(g.height - area.height) <= 8);
        if (isTiledOrMax) {
            w.tile = null;
            w.setMaximize(false, false);
            var nw = Math.round(area.width * 0.68);
            var nh = Math.round(area.height * 0.72);
            w.frameGeometry = {
                x: Math.round(area.x + (area.width - nw) / 2),
                y: Math.round(area.y + (area.height - nh) / 2),
                width: nw,
                height: nh
            };
        } else {
            w.setMaximize(true, true);
        }
    }
    """
    _run_kwin_oneshot(js)
    return 0


def cmd_resize(width: int, height: int) -> int:
    js = f"""
    var w = workspace.activeWindow;
    if (w && !w.desktopWindow && !w.dock) {{
        w.tile = null;
        w.setMaximize(false, false);
        var area = workspace.clientArea(KWin.MaximizeArea, w);
        var nw = {width};
        var nh = {height};
        w.frameGeometry = {{
            x: Math.round(area.x + (area.width - nw) / 2),
            y: Math.round(area.y + (area.height - nh) / 2),
            width: nw,
            height: nh
        }};
    }}
    """
    _run_kwin_oneshot(js)
    return 0


def cmd_scratchpad_send() -> int:
    state = _bridge_get_state()
    windows = state.get("windows", [])
    active = next((w for w in windows if w.get("active") or w.get("focused")), None)
    if not active:
        return 0
    win_id = str(active.get("id", ""))
    if not win_id:
        return 0

    existing_ids = {str(w.get("id", "")) for w in windows}
    stack = [x for x in _load_scratchpad() if x in existing_ids and x != win_id]
    stack.insert(0, win_id)
    _save_scratchpad(stack)

    win_id_js = json.dumps(win_id)
    js = f"""
    var target = {win_id_js};
    var wins = workspace.windowList();
    for (var i = 0; i < wins.length; i++) {{
        var w = wins[i];
        if (String(w.internalId) === target) {{
            w.minimized = true;
            break;
        }}
    }}
    """
    _run_kwin_oneshot(js)
    return 0


def cmd_scratchpad_toggle() -> int:
    state = _bridge_get_state()
    windows = state.get("windows", [])
    by_id = {str(w.get("id", "")): w for w in windows}
    stack = [x for x in _load_scratchpad() if x in by_id]
    _save_scratchpad(stack)

    if not stack:
        _notify("Scratchpad empty", "Use Super+Alt+S to send the active window to the scratchpad.")
        return 0

    top_id = stack[0]
    top_win = by_id[top_id]
    top_id_js = json.dumps(top_id)

    if (top_win.get("active") or top_win.get("focused")) and not top_win.get("minimized"):
        js = f"""
        var target = {top_id_js};
        var wins = workspace.windowList();
        for (var i = 0; i < wins.length; i++) {{
            var w = wins[i];
            if (String(w.internalId) === target) {{
                w.minimized = true;
                break;
            }}
        }}
        """
    else:
        js = f"""
        var target = {top_id_js};
        var wins = workspace.windowList();
        for (var i = 0; i < wins.length; i++) {{
            var w = wins[i];
            if (String(w.internalId) === target) {{
                w.desktops = [workspace.currentDesktop];
                w.minimized = false;
                w.keepAbove = true;
                workspace.activeWindow = w;
                break;
            }}
        }}
        """
    _run_kwin_oneshot(js)
    return 0


def _switch_to_desktop_index(target_1based: int) -> None:
    qdbus = _qdbus_bin()
    res = subprocess.run(
        [qdbus, "org.kde.KWin", "/KWin", "org.kde.KWin.setCurrentDesktop", str(target_1based)],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        check=False,
    )
    if res.returncode != 0:
        js = f"""
        var ds = workspace.desktops;
        var idx = Math.max(0, Math.min(ds.length - 1, {target_1based - 1}));
        workspace.currentDesktop = ds[idx];
        """
        _run_kwin_oneshot(js)


def cmd_desktop_delta(delta: int) -> int:
    js = f"""
    var ds = workspace.desktops;
    var cur = ds.indexOf(workspace.currentDesktop);
    if (cur >= 0 && ds.length > 0) {{
        var next = Math.max(0, Math.min(ds.length - 1, cur + ({delta})));
        workspace.currentDesktop = ds[next];
    }}
    """
    _run_kwin_oneshot(js)
    return 0


def cmd_desktop_busy(direction: int) -> int:
    state = _bridge_get_state()
    windows = state.get("windows", [])
    cur_desktop = int(state.get("currentDesktop", 1) or 1)
    occupied: set[int] = set()
    for w in windows:
        if w.get("minimized"):
            continue
        d = w.get("desktop")
        if isinstance(d, int) and d > 0:
            occupied.add(d)
        for dx in w.get("desktops", []) or []:
            if isinstance(dx, int) and dx > 0:
                occupied.add(dx)

    if not occupied:
        return 0

    if direction > 0:
        candidates = sorted(d for d in occupied if d > cur_desktop)
        target = candidates[0] if candidates else min(occupied)
    else:
        candidates = sorted((d for d in occupied if d < cur_desktop), reverse=True)
        target = candidates[0] if candidates else max(occupied)

    _switch_to_desktop_index(target)
    return 0


def main() -> int:
    if len(sys.argv) < 2:
        print(__doc__, file=sys.stderr)
        return 2

    action = sys.argv[1]
    if action == "float-toggle":
        return cmd_float_toggle()
    if action == "scratchpad-send":
        return cmd_scratchpad_send()
    if action == "scratchpad-toggle":
        return cmd_scratchpad_toggle()
    if action == "desktop-delta" and len(sys.argv) >= 3:
        return cmd_desktop_delta(int(sys.argv[2]))
    if action == "desktop-busy" and len(sys.argv) >= 3:
        return cmd_desktop_busy(int(sys.argv[2]))
    if action == "resize" and len(sys.argv) >= 4:
        return cmd_resize(int(sys.argv[2]), int(sys.argv[3]))

    print(f"Unknown action: {' '.join(sys.argv[1:])}", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())