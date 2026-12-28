#!/usr/bin/env python3
"""Quickshell <-> KWin 6 Wayland D-Bus Window Bridge.

Exposes org.kde.qs (/bridge, interface org.kde.qs.bridge) on the session bus,
maintains /tmp/qs_kwin_windows.json via atomic replacement, manages the KWin 6
event listener script (with automatic fallback snapshot polling), manages the
KWin 6 qs_dock_minimize scripted effect + dock icon target geometries, and
executes non-blocking KWin 6 window actions (activate, minimize, toggle-minimize,
close).
"""

import configparser
import json
import os
from pathlib import Path
import shlex
import signal
import sqlite3
import subprocess
import sys
import tempfile
import time
import dbus
import dbus.mainloop.glib
import dbus.service
from gi.repository import GLib

BUS_NAME = "org.kde.qs"
OBJECT_PATH = "/bridge"
INTERFACE_NAME = "org.kde.qs.bridge"

STATE_FILE = "/tmp/qs_kwin_windows.json"
DESKTOP_ICONS_FILE = "/tmp/qs_kwin_desktop_icons.json"
THUMBS_DIR = "/tmp/qs_kwin_thumbs"
KWIN_SCRIPT_PLUGIN = "quickshell-kde-bridge"
KWIN_SCRIPT_PATH = os.path.expanduser(
    "~/.local/share/kwin/scripts/quickshell-kde-bridge/contents/code/main.js"
)
RUNTIME_LISTENER_PATH = "/tmp/qs_kwin_listener.js"
MINIMIZE_EFFECT_ID = "qs_dock_minimize"
MINIMIZE_EFFECT_DIR = os.path.expanduser(
    f"~/.local/share/kwin/effects/{MINIMIZE_EFFECT_ID}"
)
GEOMETRY_SYNC_DEBOUNCE_MS = 120

_MINIMIZE_EFFECT_METADATA = json.dumps(
    {
        "KPackageStructure": "KWin/Effect",
        "KPlugin": {
            "Category": "Appearance",
            "Description": "Animate window minimize and restore to/from Quickshell dock icons",
            "EnabledByDefault": True,
            "Id": MINIMIZE_EFFECT_ID,
            "License": "GPL",
            "Name": "Quickshell Dock Minimize",
            "Version": "1.0",
        },
        "X-KDE-Ordering": 60,
        "X-KWin-Exclusive-Category": "minimize",
        "X-Plasma-API": "javascript",
        "X-Plasma-MainScript": "code/main.js",
    },
    indent=4,
) + "\n"

_MINIMIZE_EFFECT_JS = r"""
"use strict";

var qsDockMinimize = {
    durationMinimize: 250,
    durationRestore: 260,
    byId: {},
    byApp: {},
    dockFallback: {},

    loadConfig: function() {
        qsDockMinimize.durationMinimize = animationTime(250);
        qsDockMinimize.durationRestore = animationTime(260);
        var raw = String(effect.readConfig("targetGeometries", "") || "");
        if (!raw) {
            return;
        }
        try {
            var parsed = JSON.parse(raw);
            if (parsed && typeof parsed === "object") {
                qsDockMinimize.byId = (parsed.byId && typeof parsed.byId === "object") ? parsed.byId : {};
                qsDockMinimize.byApp = (parsed.byApp && typeof parsed.byApp === "object") ? parsed.byApp : {};
                qsDockMinimize.dockFallback = (parsed.dockFallback && typeof parsed.dockFallback === "object") ? parsed.dockFallback : {};
            }
        } catch (e) {
            print("[qs_dock_minimize] invalid targetGeometries JSON: " + e);
        }
    },

    validRect: function(r) {
        return r && typeof r.x === "number" && typeof r.y === "number" &&
            typeof r.w === "number" && typeof r.h === "number" &&
            r.w > 0 && r.h > 0;
    },

    resolveTargetRect: function(w) {
        var ids = Object.keys(qsDockMinimize.byId);
        for (var i = 0; i < ids.length; i++) {
            var wid = ids[i];
            try {
                if (effects.findWindow(wid) === w) {
                    var r = qsDockMinimize.byId[wid];
                    if (qsDockMinimize.validRect(r)) return r;
                }
            } catch (e) {}
        }

        var wc = String(w.windowClass || "").toLowerCase().trim();
        if (wc) {
            var parts = wc.split(/\s+/);
            for (var p = parts.length - 1; p >= 0; p--) {
                var tok = parts[p];
                if (!tok) continue;
                if (qsDockMinimize.validRect(qsDockMinimize.byApp[tok])) {
                    return qsDockMinimize.byApp[tok];
                }
                if (tok.indexOf(".") !== -1) {
                    var tail = tok.split(".").pop();
                    if (qsDockMinimize.validRect(qsDockMinimize.byApp[tail])) {
                        return qsDockMinimize.byApp[tail];
                    }
                }
            }
        }

        var ig = w.iconGeometry;
        if (ig && ig.width > 0 && ig.height > 0) {
            return { x: ig.x, y: ig.y, w: ig.width, h: ig.height };
        }

        var scrName = (w.screen && w.screen.name) ? String(w.screen.name) : "";
        if (scrName && qsDockMinimize.validRect(qsDockMinimize.dockFallback[scrName])) {
            return qsDockMinimize.dockFallback[scrName];
        }
        if (qsDockMinimize.validRect(qsDockMinimize.dockFallback["default"])) {
            return qsDockMinimize.dockFallback["default"];
        }
        if (w.screen && w.screen.geometry) {
            var sg = w.screen.geometry;
            return { x: sg.x + sg.width / 2 - 24, y: sg.y + sg.height - 56, w: 48, h: 48 };
        }
        return null;
    },

    shouldAnimate: function(w) {
        if (!w || w.specialWindow || w.dock || w.desktopWindow ||
            w.popupWindow || w.splash || w.tooltip || w.notification ||
            w.onScreenDisplay || w.skipSwitcher) {
            return false;
        }
        if (effects.hasActiveFullScreenEffect) {
            return false;
        }
        return true;
    },

    cancelExisting: function(w) {
        if (w && w._qsDockAnimIds) {
            try { cancel(w._qsDockAnimIds); } catch (e) {}
            w._qsDockAnimIds = null;
        }
    },

    onMinimizedChanged: function(w) {
        if (!qsDockMinimize.shouldAnimate(w)) {
            return;
        }
        var target = qsDockMinimize.resolveTargetRect(w);
        if (!target) {
            return;
        }
        var geo = w.geometry || w.frameGeometry;
        if (!geo || geo.width <= 0 || geo.height <= 0) {
            return;
        }

        qsDockMinimize.cancelExisting(w);

        var sx = Math.max(0.06, Math.min(0.45, target.w / geo.width));
        var sy = Math.max(0.06, Math.min(0.45, target.h / geo.height));
        var dx = (target.x + target.w / 2.0) - (geo.x + geo.width / 2.0);
        var dy = (target.y + target.h / 2.0) - (geo.y + geo.height / 2.0);

        if (w.minimized) {
            if (effect.isGrabbed(w, Effect.WindowMinimizedGrabRole)) {
                return;
            }
            var durMin = qsDockMinimize.durationMinimize;
            if (durMin <= 0) return;
            w._qsDockAnimIds = animate({
                window: w,
                duration: durMin,
                animations: [
                    {
                        type: Effect.Scale,
                        curve: QEasingCurve.InCubic,
                        from: { value1: 1.0, value2: 1.0 },
                        to: { value1: sx, value2: sy }
                    },
                    {
                        type: Effect.Translation,
                        curve: QEasingCurve.InOutCubic,
                        from: { value1: 0.0, value2: 0.0 },
                        to: { value1: dx, value2: dy }
                    },
                    {
                        type: Effect.Opacity,
                        curve: QEasingCurve.InQuad,
                        from: 1.0,
                        to: 0.0
                    }
                ]
            });
        } else {
            if (effect.isGrabbed(w, Effect.WindowUnminimizedGrabRole)) {
                return;
            }
            var durRes = qsDockMinimize.durationRestore;
            if (durRes <= 0) return;
            w._qsDockAnimIds = animate({
                window: w,
                duration: durRes,
                animations: [
                    {
                        type: Effect.Scale,
                        curve: QEasingCurve.OutCubic,
                        from: { value1: sx, value2: sy },
                        to: { value1: 1.0, value2: 1.0 }
                    },
                    {
                        type: Effect.Translation,
                        curve: QEasingCurve.OutCubic,
                        from: { value1: dx, value2: dy },
                        to: { value1: 0.0, value2: 0.0 }
                    },
                    {
                        type: Effect.Opacity,
                        curve: QEasingCurve.OutQuad,
                        from: 0.0,
                        to: 1.0
                    }
                ]
            });
        }
    },

    hookWindow: function(w) {
        if (!w || w._qsDockHooked) return;
        w._qsDockHooked = true;
        w.minimizedChanged.connect(function() {
            qsDockMinimize.onMinimizedChanged(w);
        });
    },

    init: function() {
        qsDockMinimize.loadConfig();
        effect.configChanged.connect(qsDockMinimize.loadConfig);
        effects.windowAdded.connect(qsDockMinimize.hookWindow);
        effects.windowDeleted.connect(function(w) {
            if (w) qsDockMinimize.cancelExisting(w);
        });
        var wins = effects.stackingOrder;
        for (var i = 0; i < wins.length; i++) {
            qsDockMinimize.hookWindow(wins[i]);
        }
    }
};

qsDockMinimize.init();
"""

# Cleanup delay (ms) before stopping/unloading oneshot KWin scripts.
ONESHOT_CLEANUP_DELAY_MS = 350
# Follow-up ground-truth snapshot delay (ms) after mutating window state.
POST_ACTION_REFRESH_DELAY_MS = 120
# Watchdog interval (seconds) to recover if KWin restarts or listener stalls.
WATCHDOG_INTERVAL_SEC = 5
# Max age (seconds) without a D-Bus update before watchdog triggers a snapshot.
STALE_THRESHOLD_SEC = 15.0

# In-memory icon resolution caches (rebuilt only on bridge restart).
_ICON_RESOLVE_CACHE: dict[tuple[str, str, str, str], tuple[str, str]] = {}
_THEME_CHAIN_CACHE: list[str] | None = None
_DESKTOP_ICON_INDEX: dict[str, str] | None = None

# Shared KWin 6 JS snippet to collect taskbar-eligible windows and push via D-Bus.
_KWIN_COLLECT_AND_PUSH_JS = r"""
function qsIsWindowMaximized(w) {
    if (!w || w.minimized || w.fullScreen) return false;
    try {
        var mm = (typeof w.maximizeMode === "function") ? w.maximizeMode() : w.maximizeMode;
        if (mm !== undefined && mm !== null) {
            var mmNum = Number(mm);
            if (!isNaN(mmNum)) {
                if (mmNum === 3) return true;
                if (mmNum === 0) return false;
            } else if (typeof mm === "object" && typeof mm.valueOf === "function") {
                var v = Number(mm.valueOf());
                if (!isNaN(v)) {
                    if (v === 3) return true;
                    if (v === 0) return false;
                }
            }
        }
    } catch (e) {
    }
    try {
        var areaOpt = (typeof KWin !== "undefined" && KWin.MaximizeArea !== undefined) ? KWin.MaximizeArea : 2;
        var area = workspace.clientArea(areaOpt, w);
        var fg = w.frameGeometry;
        if (area && fg && area.width > 0 && area.height > 0) {
            var tol = 6;
            if (Math.abs(fg.width - area.width) <= tol &&
                Math.abs(fg.height - area.height) <= tol &&
                Math.abs(fg.x - area.x) <= tol &&
                Math.abs(fg.y - area.y) <= tol) {
                return true;
            }
        }
    } catch (e) {
    }
    return false;
}

function qsCollectWindows() {
    var wins = workspace.windowList();
    var activeWin = workspace.activeWindow;
    var activeId = activeWin ? String(activeWin.internalId) : "";
    var allDesktops = workspace.desktops || [];
    var stackById = {};
    try {
        var stacking = workspace.stackingOrder;
        for (var s = 0; s < stacking.length; s++) {
            if (stacking[s]) stackById[String(stacking[s].internalId)] = s;
        }
    } catch (e) {
    }
    var result = [];
    for (var i = 0; i < wins.length; i++) {
        var w = wins[i];
        if (!w) continue;
        if (w.skipTaskbar || w.desktopWindow || w.dock || w.splash ||
            w.notification || w.onScreenDisplay || w.criticalNotification ||
            w.popupWindow || w.tooltip || w.comboBox || w.dndIcon) {
            continue;
        }
        var idStr = String(w.internalId || "");
        if (!idStr) continue;
        var desktopFile = String(w.desktopFileName || "");
        var resClass = String(w.resourceClass || "");
        var resName = String(w.resourceName || "");
        var appId = desktopFile || resClass || resName;
        if (!appId) continue;
        var isActive = Boolean(w.active) || (activeId !== "" && idStr === activeId);
        var isFullScreen = Boolean(w.fullScreen);
        var isMaximized = qsIsWindowMaximized(w);
        var outputName = "";
        try {
            if (w.output && w.output.name) {
                outputName = String(w.output.name);
            }
        } catch (e) {
        }
        var geo = w.frameGeometry;
        var desktopNums = [];
        var desktopName = "";
        if (w.desktops && w.desktops.length > 0) {
            for (var d = 0; d < w.desktops.length; d++) {
                var dt = w.desktops[d];
                if (!dt) continue;
                var idx = allDesktops.indexOf(dt);
                if (idx >= 0) {
                    desktopNums.push(idx + 1);
                } else if (typeof dt.x11DesktopNumber === "number" && dt.x11DesktopNumber > 0) {
                    desktopNums.push(dt.x11DesktopNumber);
                }
                if (!desktopName && dt.name) {
                    desktopName = String(dt.name);
                }
            }
        }
        result.push({
            id: idStr,
            appId: appId,
            title: String(w.caption || ""),
            activated: isActive,
            minimized: Boolean(w.minimized),
            maximized: isMaximized,
            fullscreen: isFullScreen,
            fullScreen: isFullScreen,
            output: outputName,
            desktopFileName: desktopFile,
            resourceClass: resClass,
            resourceName: resName,
            desktop: desktopNums.length > 0 ? desktopNums[0] : -1,
            desktops: desktopNums,
            desktopName: desktopName,
            pid: Number(w.pid || 0),
            x: geo ? Math.round(geo.x) : 0,
            y: geo ? Math.round(geo.y) : 0,
            width: geo ? Math.round(geo.width) : 0,
            height: geo ? Math.round(geo.height) : 0,
            stackIndex: stackById[idStr] !== undefined ? stackById[idStr] : -1,
            onAllDesktops: Boolean(w.onAllDesktops),
            keepAbove: Boolean(w.keepAbove),
            keepBelow: Boolean(w.keepBelow)
        });
    }
    return result;
}

function qsPushWindows() {
    try {
        var payload = JSON.stringify(qsCollectWindows());
        callDBus("org.kde.qs", "/bridge", "org.kde.qs.bridge", "updateWindows", payload);
    } catch (e) {
    }
}
"""

# Full persistent KWin 6 listener script (used when user script is missing or outdated).
_KWIN_LISTENER_JS = (
    "(function() {\n"
    + _KWIN_COLLECT_AND_PUSH_JS
    + r"""
var hooked = {};

function hookWindow(w) {
    if (!w) return;
    var id = String(w.internalId || "");
    if (!id || hooked[id]) return;
    hooked[id] = true;
    try {
        if (w.minimizedChanged) w.minimizedChanged.connect(qsPushWindows);
        if (w.maximizedChanged) w.maximizedChanged.connect(qsPushWindows);
        if (w.maximizedAboutToChange) w.maximizedAboutToChange.connect(qsPushWindows);
        if (w.tileChanged) w.tileChanged.connect(qsPushWindows);
        if (w.quickTileModeChanged) w.quickTileModeChanged.connect(qsPushWindows);
        if (w.interactiveMoveResizeFinished) w.interactiveMoveResizeFinished.connect(qsPushWindows);
        if (w.frameGeometryChanged) w.frameGeometryChanged.connect(function() {
            // Skip per-pixel updates while dragging; interactiveMoveResizeFinished covers the end.
            if (!w.move && !w.resize) qsPushWindows();
        });
        if (w.fullScreenChanged) w.fullScreenChanged.connect(qsPushWindows);
        if (w.outputChanged) w.outputChanged.connect(qsPushWindows);
        if (w.captionChanged) w.captionChanged.connect(qsPushWindows);
        if (w.desktopsChanged) w.desktopsChanged.connect(qsPushWindows);
        if (w.onAllDesktopsChanged) w.onAllDesktopsChanged.connect(qsPushWindows);
        if (w.keepAboveChanged) w.keepAboveChanged.connect(qsPushWindows);
        if (w.keepBelowChanged) w.keepBelowChanged.connect(qsPushWindows);
        if (w.skipTaskbarChanged) w.skipTaskbarChanged.connect(qsPushWindows);
        if (w.closed) {
            w.closed.connect(function() {
                delete hooked[id];
                qsPushWindows();
            });
        }
    } catch (e) {
    }
}

workspace.windowAdded.connect(function(w) {
    hookWindow(w);
    qsPushWindows();
});
workspace.windowRemoved.connect(function(w) {
    if (w) delete hooked[String(w.internalId || "")];
    qsPushWindows();
});
workspace.windowActivated.connect(function() {
    qsPushWindows();
});
if (workspace.currentDesktopChanged) {
    workspace.currentDesktopChanged.connect(qsPushWindows);
}

var initial = workspace.windowList();
for (var i = 0; i < initial.length; i++) {
    hookWindow(initial[i]);
}
qsPushWindows();
})();
"""
)

# Oneshot snapshot script (no persistent signal connections).
_KWIN_SNAPSHOT_JS = (
    "(function() {\n"
    + _KWIN_COLLECT_AND_PUSH_JS
    + "\nqsPushWindows();\n})();\n"
)

# Shared KWin 6 JS action body to restore, switch activity/desktop, raise, and focus `w`.
_ACTIVATE_WINDOW_JS = r"""
    if (w.activities && w.activities.length > 0 && workspace.currentActivity) {
        if (w.activities.indexOf(workspace.currentActivity) === -1) {
            workspace.currentActivity = w.activities[0];
        }
    }
    if (!w.onAllDesktops && w.desktops && w.desktops.length > 0) {
        var onCurDesktop = false;
        for (var d = 0; d < w.desktops.length; d++) {
            if (w.desktops[d] === workspace.currentDesktop) {
                onCurDesktop = true;
                break;
            }
        }
        if (!onCurDesktop) {
            workspace.currentDesktop = w.desktops[0];
        }
    }
    if (w.minimized) {
        w.minimized = false;
    }
    if (typeof workspace.raiseWindow === "function") {
        workspace.raiseWindow(w);
    }
    workspace.activeWindow = w;
"""

_TOGGLE_MINIMIZE_WINDOW_JS = (
    "    var isFocused = (Boolean(w.active) || workspace.activeWindow === w) && !Boolean(w.minimized);\n"
    "    if (isFocused) {\n"
    "        w.minimized = true;\n"
    "    } else {\n"
    + _ACTIVATE_WINDOW_JS
    + "    }\n"
)


def _log(msg: str) -> None:
    """Write diagnostic logs strictly to stderr so stdout remains pure JSON."""
    sys.stderr.write(f"[qs-kwin-bridge] {msg}\n")
    sys.stderr.flush()


def _norm_id(win_id: str) -> str:
    """Normalize KWin internalId UUIDs by stripping braces and lowercasing."""
    return str(win_id or "").strip().strip("{}").lower()


def _xdg_data_dirs() -> list[Path]:
    dirs: list[Path] = []
    xdg_home = Path(os.environ.get("XDG_DATA_HOME", os.path.expanduser("~/.local/share")))
    dirs.append(xdg_home)
    for raw in os.environ.get("XDG_DATA_DIRS", "/usr/local/share:/usr/share").split(":"):
        if raw:
            p = Path(raw)
            if p not in dirs:
                dirs.append(p)
    for extra in (
        Path(os.path.expanduser("~/.local/share/flatpak/exports/share")),
        Path("/var/lib/flatpak/exports/share"),
    ):
        if extra not in dirs:
            dirs.append(extra)
    return [d for d in dirs if d.is_dir()]


def _active_icon_theme_chain() -> list[str]:
    global _THEME_CHAIN_CACHE
    if _THEME_CHAIN_CACHE is not None:
        return _THEME_CHAIN_CACHE

    start_theme = os.environ.get("QS_ICON_THEME", "").strip()
    if not start_theme:
        kdeglobals = Path(os.path.expanduser("~/.config/kdeglobals"))
        if kdeglobals.is_file():
            cp = configparser.ConfigParser(interpolation=None, strict=False)
            try:
                cp.read(kdeglobals, encoding="utf-8")
                start_theme = cp.get("Icons", "Theme", fallback="").strip()
            except Exception:
                pass

    icon_roots = [Path(os.path.expanduser("~/.icons"))] + [d / "icons" for d in _xdg_data_dirs()]
    icon_roots = [r for r in icon_roots if r.is_dir()]

    chain: list[str] = []
    seen: set[str] = set()
    queue = [t for t in [start_theme, "breeze-plus-dark", "breeze-dark", "breeze", "hicolor"] if t]

    while queue:
        theme = queue.pop(0)
        if not theme or theme in seen:
            continue
        seen.add(theme)
        chain.append(theme)
        for root in icon_roots:
            idx = root / theme / "index.theme"
            if idx.is_file():
                cp = configparser.ConfigParser(interpolation=None, strict=False)
                try:
                    cp.read(idx, encoding="utf-8")
                    inherits = cp.get("Icon Theme", "Inherits", fallback="")
                    for parent in [p.strip() for p in inherits.split(",") if p.strip()]:
                        if parent not in seen:
                            queue.append(parent)
                except Exception:
                    pass
                break

    if "hicolor" not in seen:
        chain.append("hicolor")
    _THEME_CHAIN_CACHE = chain
    return chain


_EXEC_WRAPPERS = frozenset({
    "env", "flatpak", "sh", "bash", "dash", "zsh", "python", "python3",
    "electron", "node", "gio", "xdg-open", "kioclient", "kioclient5",
    "kstart", "kstart5", "dbus-launch", "prime-run", "gamemoderun",
})


def _extract_exec_basename(exec_line: str) -> str:
    if not exec_line:
        return ""
    try:
        tokens = shlex.split(exec_line)
    except ValueError:
        tokens = exec_line.split()
    for tok in tokens:
        if not tok or tok.startswith("%") or tok.startswith("-"):
            continue
        if "=" in tok and not tok.startswith("/"):
            continue
        base = os.path.basename(tok).lower()
        if base in _EXEC_WRAPPERS:
            continue
        return base
    return ""


def _build_desktop_icon_index() -> dict[str, str]:
    global _DESKTOP_ICON_INDEX
    if _DESKTOP_ICON_INDEX is not None:
        return _DESKTOP_ICON_INDEX

    index: dict[str, str] = {}
    desktop_files: list[Path] = []
    for data_dir in _xdg_data_dirs():
        app_dir = data_dir / "applications"
        if not app_dir.is_dir():
            continue
        desktop_files.extend(app_dir.rglob("*.desktop"))

    # Prefer primary .desktop entries over *-handler / *-url-handler helpers
    desktop_files.sort(
        key=lambda p: (
            1 if p.stem.lower().endswith(("-handler", "-url-handler")) else 0,
            str(p),
        )
    )

    for df in desktop_files:
        try:
            icon = ""
            wm_class = ""
            exec_line = ""
            in_entry = False
            with open(df, "r", encoding="utf-8", errors="ignore") as f:
                for line in f:
                    s = line.strip()
                    if s.startswith("["):
                        in_entry = (s == "[Desktop Entry]")
                        continue
                    if not in_entry:
                        continue
                    if s.startswith("Icon=") and not icon:
                        icon = s[5:].strip()
                    elif s.startswith("StartupWMClass=") and not wm_class:
                        wm_class = s[15:].strip()
                    elif s.startswith("Exec=") and not exec_line:
                        exec_line = s[5:].strip()
            if not icon:
                continue
            stem = df.stem.lower()
            index.setdefault(stem, icon)
            if "." in stem:
                index.setdefault(stem.rsplit(".", 1)[-1], icon)
            if wm_class:
                index.setdefault(wm_class.lower(), icon)
            exec_base = _extract_exec_basename(exec_line)
            if exec_base:
                index.setdefault(exec_base, icon)
        except OSError:
            continue

    _DESKTOP_ICON_INDEX = index
    return index


def _find_icon_file_on_disk(icon_name: str) -> str:
    if not icon_name:
        return ""
    if icon_name.startswith("file://"):
        raw_path = icon_name[7:]
        p = Path(raw_path)
        return p.as_uri() if p.is_file() else ""
    if icon_name.startswith("/"):
        p = Path(icon_name)
        return p.as_uri() if p.is_file() else ""

    exts = (".svg", ".svgz", ".png", ".xpm")
    has_ext = any(icon_name.lower().endswith(ext) for ext in exts)
    base_name = icon_name.rsplit(".", 1)[0] if has_ext else icon_name

    icon_roots = [Path(os.path.expanduser("~/.icons"))] + [d / "icons" for d in _xdg_data_dirs()]
    icon_roots = [r for r in icon_roots if r.is_dir()]
    preferred_subdirs = (
        "apps/48", "apps/64", "apps/scalable", "apps/32", "apps/128", "apps/256",
        "apps/24", "apps/22", "apps/16",
        "scalable/apps", "64x64/apps", "48x48/apps", "128x128/apps",
        "256x256/apps", "512x512/apps", "1024x1024/apps",
        "192x192/apps", "96x96/apps", "32x32/apps", "24x24/apps", "22x22/apps", "16x16/apps",
        "preferences/32", "preferences/48", "preferences/64",
        "categories/48", "categories/32", "categories/64",
        "devices/48", "devices/64", "status/48",
        "places/48", "places/64", "places/32",
        "mimetypes/48", "mimetypes/64",
    )

    for theme in _active_icon_theme_chain():
        for root in icon_roots:
            theme_dir = root / theme
            if not theme_dir.is_dir():
                continue
            for sub in preferred_subdirs:
                sub_dir = theme_dir / sub
                if not sub_dir.is_dir():
                    continue
                if has_ext:
                    exact = sub_dir / icon_name
                    if exact.is_file():
                        return exact.as_uri()
                for ext in exts:
                    cand = sub_dir / f"{base_name}{ext}"
                    if cand.is_file():
                        return cand.as_uri()

    for data_dir in _xdg_data_dirs():
        for base in (data_dir / "pixmaps", data_dir / "icons"):
            if not base.is_dir():
                continue
            if has_ext:
                exact = base / icon_name
                if exact.is_file():
                    return exact.as_uri()
            for ext in exts:
                cand = base / f"{base_name}{ext}"
                if cand.is_file():
                    return cand.as_uri()
    return ""


def _resolve_icon_for_window(
    desktop_file: str, app_id: str, res_class: str, res_name: str
) -> tuple[str, str]:
    key = (desktop_file, app_id, res_class, res_name)
    if key in _ICON_RESOLVE_CACHE:
        return _ICON_RESOLVE_CACHE[key]

    desktop_idx = _build_desktop_icon_index()
    candidates: list[str] = []
    for raw in (desktop_file, app_id, res_class, res_name):
        norm = raw.strip().removesuffix(".desktop")
        if not norm:
            continue
        low = norm.lower()
        if low in desktop_idx:
            candidates.append(desktop_idx[low])
        candidates.append(norm)
        if low != norm:
            candidates.append(low)
        if "." in low:
            candidates.append(low.rsplit(".", 1)[-1])

    if any(c.lower() in ("org.kde.dolphin", "dolphin") for c in candidates):
        candidates.append("system-file-manager")

    seen: set[str] = set()
    chosen_name = ""
    chosen_path = ""
    for cand in candidates:
        if not cand or cand in seen:
            continue
        seen.add(cand)
        if not chosen_name:
            chosen_name = cand
        path = _find_icon_file_on_disk(cand)
        if path:
            chosen_name = cand
            chosen_path = path
            break

    result = (chosen_name, chosen_path)
    _ICON_RESOLVE_CACHE[key] = result
    return result


def _atomic_write_file(target_path: str, content: str, prefix: str = ".qs_kwin_") -> None:
    """Atomically write content to target_path using a temp file in the same directory."""
    target_dir = os.path.dirname(os.path.abspath(target_path)) or "/tmp"
    fd, tmp_path = tempfile.mkstemp(prefix=prefix, suffix=".tmp", dir=target_dir)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(content)
            f.flush()
            os.fsync(f.fileno())
        os.chmod(tmp_path, 0o644)
        os.replace(tmp_path, target_path)
    except Exception as e:
        _log(f"atomic write error ({target_path}): {e}")
        try:
            os.unlink(tmp_path)
        except OSError:
            pass


def _atomic_write_state(content: str) -> None:
    """Atomically write STATE_FILE using a temp file in the same directory."""
    _atomic_write_file(STATE_FILE, content, prefix=".qs_kwin_windows_")


def _export_desktop_icon_map() -> None:
    """Resolve all desktop-entry icons to file:// URIs and export for pinned dock apps."""
    desktop_idx = _build_desktop_icon_index()
    icon_name_cache: dict[str, str] = {}
    resolved: dict[str, str] = {}
    for key, icon_name in desktop_idx.items():
        if icon_name not in icon_name_cache:
            icon_name_cache[icon_name] = _find_icon_file_on_disk(icon_name)
        uri = icon_name_cache[icon_name]
        if uri:
            resolved[key] = uri
            resolved.setdefault(icon_name.lower(), uri)
    _atomic_write_file(
        DESKTOP_ICONS_FILE,
        json.dumps(resolved, ensure_ascii=False),
        prefix=".qs_kwin_icons_",
    )
    _log(f"exported {len(resolved)} desktop icon mappings to {DESKTOP_ICONS_FILE}")


def _normalize_window_list(raw_list) -> list:
    """Normalize window objects to guarantee required fields for TaskbarApps.qml."""
    normalized = []
    for item in raw_list:
        if not isinstance(item, dict):
            continue
        win_id = str(item.get("id") or item.get("internalId") or "")
        if not win_id:
            continue
        desktop_file = str(item.get("desktopFileName") or "")
        res_class = str(item.get("resourceClass") or "")
        res_name = str(item.get("resourceName") or "")
        app_id = str(item.get("appId") or desktop_file or res_class or res_name or "")
        if not app_id:
            continue
        title = str(item.get("title") if "title" in item else item.get("caption", ""))
        activated = bool(
            item.get("activated") if "activated" in item else item.get("active", False)
        )
        minimized = bool(item.get("minimized", False))
        maximized = bool(item.get("maximized", False))
        fullscreen = bool(
            item.get("fullscreen") if "fullscreen" in item else item.get("fullScreen", False)
        )
        output_name = str(item.get("output") or item.get("screen") or "")
        desktops = item.get("desktops") if isinstance(item.get("desktops"), list) else []
        desktop_num = item.get("desktop")
        if desktop_num is None:
            desktop_num = desktops[0] if desktops else -1
        try:
            desktop_num = int(desktop_num)
        except (TypeError, ValueError):
            desktop_num = -1

        icon_name, icon_path = _resolve_icon_for_window(
            desktop_file, app_id, res_class, res_name
        )

        entry = dict(item)
        entry.update(
            {
                "id": win_id,
                "appId": app_id,
                "title": title,
                "activated": activated,
                "minimized": minimized,
                "maximized": maximized,
                "fullscreen": fullscreen,
                "fullScreen": fullscreen,
                "output": output_name,
                "desktopFileName": desktop_file,
                "resourceClass": res_class,
                "resourceName": res_name,
                "desktop": desktop_num,
                "desktops": desktops,
                "desktopName": str(item.get("desktopName") or ""),
                "onAllDesktops": bool(item.get("onAllDesktops", False)),
                "keepAbove": bool(item.get("keepAbove", False)),
                "keepBelow": bool(item.get("keepBelow", False)),
                "iconName": icon_name,
                "iconPath": icon_path,
            }
        )
        normalized.append(entry)
    return normalized


class QSKWinBridge(dbus.service.Object):
    def __init__(self, bus, path_name: str):
        super().__init__(bus, path_name)
        self.bus = bus
        self.windows: list = []
        self.windows_json: str = "[]"
        self._oneshot_seq: int = 0
        self._last_update_ts: float = 0.0
        self._refresh_pending: bool = False
        self._listener_loaded: bool = False
        self._window_order: dict = {}
        self._window_order_seq: int = 0
        self._pending_windows = None
        self._commit_timer_id = None
        self._geom_by_id: dict[str, dict] = {}
        self._geom_by_app: dict[str, dict] = {}
        self._geom_dock_fallback: dict[str, dict] = {}
        self._last_geom_payload: str = ""
        self._geom_sync_timer_id = None
        self._thumb_seq: int = 0
        self._thumb_files: dict[str, str] = {}

        if os.path.exists(STATE_FILE):
            try:
                with open(STATE_FILE, "r", encoding="utf-8") as f:
                    raw = f.read().strip() or "[]"
                parsed = json.loads(raw)
                if isinstance(parsed, list):
                    self.windows = _normalize_window_list(parsed)
                    self.windows_json = json.dumps(self.windows, ensure_ascii=False)
            except Exception as e:
                _log(f"failed to load initial state file: {e}")

        try:
            _export_desktop_icon_map()
        except Exception as e:
            _log(f"failed to export desktop icon map: {e}")

        # Emit initial JSON state on stdout for any stream consumer.
        print(self.windows_json, flush=True)

    # ------------------------------------------------------------------
    # KWin 6 Scripting D-Bus helpers
    # ------------------------------------------------------------------

    def _get_kwin_scripting(self):
        scripting = self.bus.get_object("org.kde.KWin", "/Scripting")
        return dbus.Interface(scripting, "org.kde.kwin.Scripting")

    def _run_kwin_script(self, script_path: str, plugin_name: str) -> int:
        iface = self._get_kwin_scripting()
        try:
            iface.unloadScript(plugin_name)
        except Exception:
            pass

        script_id = int(iface.loadScript(script_path, plugin_name, signature="ss"))
        if script_id < 0:
            _log(f"loadScript returned {script_id} for {plugin_name} ({script_path})")
            return script_id

        try:
            script_obj = self.bus.get_object("org.kde.KWin", f"/Scripting/Script{script_id}")
            dbus.Interface(script_obj, "org.kde.kwin.Script").run()
        except Exception as e:
            _log(f"Script{script_id}.run() failed ({e}); falling back to Scripting.start()")
            try:
                iface.start()
            except Exception as e2:
                _log(f"Scripting.start() fallback failed: {e2}")
        return script_id

    def _cleanup_oneshot(self, script_id: int, plugin_name: str, tmp_path: str) -> bool:
        """Non-blocking GLib timeout callback to stop/unload/remove oneshot script."""
        try:
            if script_id >= 0:
                try:
                    script_obj = self.bus.get_object(
                        "org.kde.KWin", f"/Scripting/Script{script_id}"
                    )
                    dbus.Interface(script_obj, "org.kde.kwin.Script").stop()
                except Exception:
                    pass
            try:
                self._get_kwin_scripting().unloadScript(plugin_name)
            except Exception:
                pass
        finally:
            try:
                os.unlink(tmp_path)
            except OSError:
                pass
        return False

    def _run_oneshot_js(self, js_code: str, prefix: str = "qs-kwin-oneshot") -> None:
        """Write JS to a temp file, run via KWin 6 Scripting, and clean up asynchronously."""
        self._oneshot_seq += 1
        plugin_name = f"{prefix}-{os.getpid()}-{self._oneshot_seq}"

        fd, tmp_path = tempfile.mkstemp(prefix="qs-kwin-", suffix=".js", dir="/tmp")
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as tf:
                tf.write(js_code)
            script_id = self._run_kwin_script(tmp_path, plugin_name)
            GLib.timeout_add(
                ONESHOT_CLEANUP_DELAY_MS,
                self._cleanup_oneshot,
                script_id,
                plugin_name,
                tmp_path,
            )
        except Exception as e:
            _log(f"_run_oneshot_js({plugin_name}) failed: {e}")
            try:
                os.unlink(tmp_path)
            except OSError:
                pass

    def _resolve_listener_script(self) -> str:
        """Use user's KWin listener script if it pushes fullscreen/maximized updates to org.kde.qs; else write runtime listener."""
        if os.path.isfile(KWIN_SCRIPT_PATH):
            try:
                with open(KWIN_SCRIPT_PATH, "r", encoding="utf-8") as f:
                    content = f.read()
                if (
                    "org.kde.qs" in content
                    and "updateWindows" in content
                    and "fullScreenChanged" in content
                    and "maximizedChanged" in content
                ):
                    return KWIN_SCRIPT_PATH
                _log(
                    f"Existing {KWIN_SCRIPT_PATH} is missing org.kde.qs/fullScreenChanged/maximizedChanged hooks; "
                    f"using built-in KWin 6 listener at {RUNTIME_LISTENER_PATH}"
                )
            except Exception as e:
                _log(f"Could not read {KWIN_SCRIPT_PATH}: {e}")

        fd, tmp_path = tempfile.mkstemp(prefix=".qs_kwin_listener_", suffix=".js", dir="/tmp")
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                f.write(_KWIN_LISTENER_JS)
            os.chmod(tmp_path, 0o644)
            os.replace(tmp_path, RUNTIME_LISTENER_PATH)
        except Exception as e:
            _log(f"Failed to write {RUNTIME_LISTENER_PATH}: {e}")
            try:
                os.unlink(tmp_path)
            except OSError:
                pass
        return RUNTIME_LISTENER_PATH

    def load_kwin_listener(self) -> bool:
        """Load the persistent KWin 6 event listener script (called via GLib timeout)."""
        try:
            script_path = self._resolve_listener_script()
            script_id = self._run_kwin_script(script_path, KWIN_SCRIPT_PLUGIN)
            self._listener_loaded = script_id >= 0
            if self._listener_loaded:
                _log(f"Loaded KWin listener ({script_path}) as Script{script_id}")
        except Exception as e:
            self._listener_loaded = False
            _log(f"load_kwin_listener error: {e}")
        return False

    def watchdog_tick(self) -> bool:
        """Periodic watchdog: reload listener or pull snapshot if updates stall."""
        now = time.monotonic()
        if not self._listener_loaded:
            self.load_kwin_listener()
            if not self._listener_loaded:
                self._run_oneshot_js(_KWIN_SNAPSHOT_JS, prefix="qs-kwin-snap")
        elif self._last_update_ts == 0.0 or (now - self._last_update_ts) > STALE_THRESHOLD_SEC:
            self._run_oneshot_js(_KWIN_SNAPSHOT_JS, prefix="qs-kwin-snap")
        return True

    def _schedule_refresh(self, delay_ms: int = POST_ACTION_REFRESH_DELAY_MS) -> None:
        """Debounced ground-truth snapshot refresh after a window action."""
        if self._refresh_pending:
            return
        self._refresh_pending = True

        def _do_refresh() -> bool:
            self._refresh_pending = False
            self._run_oneshot_js(_KWIN_SNAPSHOT_JS, prefix="qs-kwin-snap")
            return False

        GLib.timeout_add(delay_ms, _do_refresh)

    def _stabilize_window_order(self, normalized_list: list) -> list:
        """Keep deterministic first-seen ordering so KWin stacking shifts don't trigger JSON diffs."""
        live_ids = {w["id"] for w in normalized_list}
        for wid in list(self._window_order.keys()):
            if wid not in live_ids:
                del self._window_order[wid]
        for w in normalized_list:
            wid = w["id"]
            if wid not in self._window_order:
                self._window_order_seq += 1
                self._window_order[wid] = self._window_order_seq
        return sorted(normalized_list, key=lambda w: (self._window_order.get(w["id"], 0), w["id"]))

    def _flush_pending_windows(self) -> bool:
        self._commit_timer_id = None
        pending = self._pending_windows
        self._pending_windows = None
        if pending is not None:
            self._commit_windows(pending)
        return False

    def _commit_windows(self, normalized_list: list) -> None:
        """Persist window list atomically and emit JSON line on stdout."""
        normalized_list = self._stabilize_window_order(normalized_list)
        new_json = json.dumps(normalized_list, ensure_ascii=False)
        self.windows = normalized_list
        if new_json != self.windows_json or not os.path.exists(STATE_FILE):
            self.windows_json = new_json
            _atomic_write_state(self.windows_json)
            print(self.windows_json, flush=True)

    def _optimistic_update(self, win_id: str, mode: str) -> None:
        """Apply immediate optimistic state update before KWin's ground-truth snapshot arrives."""
        norm_target = _norm_id(win_id)
        if not norm_target or not self.windows:
            return

        target_entry = next(
            (w for w in self.windows if _norm_id(w.get("id", "")) == norm_target),
            None,
        )
        if target_entry is None:
            return

        will_minimize = (
            mode == "minimize"
            or (
                mode == "toggle"
                and bool(target_entry.get("activated"))
                and not bool(target_entry.get("minimized"))
            )
        )

        updated = []
        changed = False
        for item in self.windows:
            entry = dict(item)
            is_target = _norm_id(entry.get("id", "")) == norm_target
            if will_minimize:
                if is_target:
                    if not entry.get("minimized") or entry.get("activated"):
                        changed = True
                    entry["minimized"] = True
                    entry["activated"] = False
            else:
                if is_target:
                    if not entry.get("activated") or entry.get("minimized"):
                        changed = True
                    entry["activated"] = True
                    entry["minimized"] = False
                elif entry.get("activated"):
                    changed = True
                    entry["activated"] = False
            updated.append(entry)

        if changed:
            self._commit_windows(updated)

    def _exec_window_action(self, win_id: str, action_js: str) -> None:
        """Execute an action on a KWin window matched by normalized internalId."""
        target_norm = json.dumps(_norm_id(win_id))
        target_raw = json.dumps(str(win_id or ""))
        js = (
            "(function() {\n"
            f"  var targetNorm = {target_norm};\n"
            f"  var targetRaw = {target_raw};\n"
            "  function norm(s) { return String(s || '').replace(/[{}]/g, '').toLowerCase(); }\n"
            "  var wins = workspace.windowList();\n"
            "  var matched = null;\n"
            "  for (var i = 0; i < wins.length; i++) {\n"
            "    var w = wins[i];\n"
            "    if (!w) continue;\n"
            "    var wid = String(w.internalId || '');\n"
            "    if (wid === targetRaw || (targetNorm !== '' && norm(wid) === targetNorm)) {\n"
            "      matched = w;\n"
            "      break;\n"
            "    }\n"
            "  }\n"
            "  if (matched) {\n"
            "    var w = matched;\n"
            f"    {action_js}\n"
            "  }\n"
            "})();\n"
        )
        self._run_oneshot_js(js, prefix="qs-kwin-act")

    # ------------------------------------------------------------------
    # KWin 6 Minimize-to-Dock Scripted Effect management
    # ------------------------------------------------------------------

    def _get_kwin_effects(self):
        effects = self.bus.get_object("org.kde.KWin", "/Effects")
        return dbus.Interface(effects, "org.kde.kwin.Effects")

    def ensure_minimize_effect(self) -> bool:
        """Install and enable qs_dock_minimize scripted effect in KWin 6."""
        try:
            meta_path = os.path.join(MINIMIZE_EFFECT_DIR, "metadata.json")
            code_dir = os.path.join(MINIMIZE_EFFECT_DIR, "contents", "code")
            code_path = os.path.join(code_dir, "main.js")
            os.makedirs(code_dir, exist_ok=True)

            changed = False
            for path, expected in (
                (meta_path, _MINIMIZE_EFFECT_METADATA),
                (code_path, _MINIMIZE_EFFECT_JS),
            ):
                current = ""
                if os.path.isfile(path):
                    try:
                        with open(path, "r", encoding="utf-8") as f:
                            current = f.read()
                    except OSError:
                        pass
                if current != expected:
                    _atomic_write_file(path, expected, prefix=".qs_effect_")
                    changed = True

            for key, val in (
                (f"{MINIMIZE_EFFECT_ID}Enabled", "true"),
                ("squashEnabled", "false"),
                ("kwin4_effect_squashEnabled", "false"),
                ("magiclampEnabled", "false"),
            ):
                subprocess.run(
                    ["kwriteconfig6", "--file", "kwinrc", "--group", "Plugins", "--key", key, val],
                    check=False,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                )

            eff = self._get_kwin_effects()
            for competing in ("squash", "kwin4_effect_squash", "magiclamp"):
                try:
                    if eff.isEffectLoaded(competing):
                        eff.unloadEffect(competing)
                except Exception:
                    pass

            if changed:
                try:
                    eff.unloadEffect(MINIMIZE_EFFECT_ID)
                except Exception:
                    pass
            if not eff.isEffectLoaded(MINIMIZE_EFFECT_ID):
                loaded = bool(eff.loadEffect(MINIMIZE_EFFECT_ID))
                _log(f"loadEffect({MINIMIZE_EFFECT_ID}) -> {loaded}")
            else:
                eff.reconfigureEffect(MINIMIZE_EFFECT_ID)
        except Exception as e:
            _log(f"ensure_minimize_effect error: {e}")
        return False

    def _flush_icon_geometries(self, force: bool = False) -> bool:
        """Write targetGeometries JSON into kwinrc and notify KWin effect."""
        if self._geom_sync_timer_id is not None:
            GLib.source_remove(self._geom_sync_timer_id)
            self._geom_sync_timer_id = None

        payload = json.dumps(
            {
                "byId": self._geom_by_id,
                "byApp": self._geom_by_app,
                "dockFallback": self._geom_dock_fallback,
            },
            separators=(",", ":"),
            ensure_ascii=False,
        )
        if not force and payload == self._last_geom_payload:
            return False

        self._last_geom_payload = payload
        try:
            subprocess.run(
                [
                    "kwriteconfig6",
                    "--file", "kwinrc",
                    "--group", f"Effect-{MINIMIZE_EFFECT_ID}",
                    "--key", "targetGeometries",
                    payload,
                ],
                check=False,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            self._get_kwin_effects().reconfigureEffect(MINIMIZE_EFFECT_ID)
        except Exception as e:
            _log(f"_flush_icon_geometries error: {e}")
        return False

    def _schedule_geometry_flush(self) -> None:
        if self._geom_sync_timer_id is None:
            self._geom_sync_timer_id = GLib.timeout_add(
                GEOMETRY_SYNC_DEBOUNCE_MS, self._flush_icon_geometries
            )

    def _record_single_rect(self, win_id: str, x: int, y: int, w: int, h: int) -> None:
        if win_id and w > 0 and h > 0:
            self._geom_by_id[str(win_id)] = {
                "x": int(x), "y": int(y), "w": int(w), "h": int(h)
            }

    # ------------------------------------------------------------------
    # D-Bus methods on org.kde.qs.bridge
    # ------------------------------------------------------------------

    @dbus.service.method(INTERFACE_NAME, in_signature="s", out_signature="")
    def updateWindows(self, win_json):
        try:
            parsed = json.loads(str(win_json))
            if not isinstance(parsed, list):
                return
        except Exception as e:
            _log(f"updateWindows invalid JSON: {e}")
            return
        self._last_update_ts = time.monotonic()
        self._pending_windows = _normalize_window_list(parsed)
        if self._commit_timer_id is None:
            self._commit_timer_id = GLib.timeout_add(50, self._flush_pending_windows)

    @dbus.service.method(INTERFACE_NAME, in_signature="", out_signature="s")
    def getWindows(self):
        return self.windows_json

    @dbus.service.method(INTERFACE_NAME, in_signature="", out_signature="")
    def refreshWindows(self):
        _log("refreshWindows")
        self._run_oneshot_js(_KWIN_SNAPSHOT_JS, prefix="qs-kwin-snap")

    @dbus.service.method(INTERFACE_NAME, in_signature="siiii", out_signature="")
    def setIconGeometry(self, win_id, x, y, width, height):
        self._record_single_rect(str(win_id), int(x), int(y), int(width), int(height))
        self._flush_icon_geometries()

    @dbus.service.method(INTERFACE_NAME, in_signature="s", out_signature="")
    def setIconGeometries(self, geometries_json):
        try:
            data = json.loads(str(geometries_json))
            if not isinstance(data, dict):
                return
        except Exception as e:
            _log(f"setIconGeometries invalid JSON: {e}")
            return
        if isinstance(data.get("byId"), dict):
            self._geom_by_id.update(data["byId"])
        if isinstance(data.get("byApp"), dict):
            self._geom_by_app.update(data["byApp"])
        if isinstance(data.get("dockFallback"), dict):
            self._geom_dock_fallback.update(data["dockFallback"])
        live_ids = {w["id"] for w in self.windows}
        if live_ids:
            self._geom_by_id = {k: v for k, v in self._geom_by_id.items() if k in live_ids}
        self._schedule_geometry_flush()

    @dbus.service.method(INTERFACE_NAME, in_signature="siiii", out_signature="")
    def toggleMinimizeWindowAt(self, win_id, x, y, width, height):
        self._record_single_rect(str(win_id), int(x), int(y), int(width), int(height))
        self._flush_icon_geometries()
        self.toggleMinimizeWindow(win_id)

    @dbus.service.method(INTERFACE_NAME, in_signature="siiii", out_signature="")
    def activateWindowAt(self, win_id, x, y, width, height):
        self._record_single_rect(str(win_id), int(x), int(y), int(width), int(height))
        self._flush_icon_geometries()
        self.activateWindow(win_id)

    @dbus.service.method(INTERFACE_NAME, in_signature="siiii", out_signature="")
    def minimizeWindowAt(self, win_id, x, y, width, height):
        self._record_single_rect(str(win_id), int(x), int(y), int(width), int(height))
        self._flush_icon_geometries()
        self.minimizeWindow(win_id)

    @dbus.service.method(INTERFACE_NAME, in_signature="s", out_signature="")
    def activateWindow(self, win_id):
        win_id_str = str(win_id)
        _log(f"activateWindow: {win_id_str}")
        self._exec_window_action(win_id_str, _ACTIVATE_WINDOW_JS)
        self._optimistic_update(win_id_str, "activate")
        self._schedule_refresh()

    @dbus.service.method(INTERFACE_NAME, in_signature="s", out_signature="")
    def minimizeWindow(self, win_id):
        win_id_str = str(win_id)
        _log(f"minimizeWindow: {win_id_str}")
        self._exec_window_action(win_id_str, "w.minimized = true;")
        self._optimistic_update(win_id_str, "minimize")
        self._schedule_refresh()

    @dbus.service.method(INTERFACE_NAME, in_signature="s", out_signature="")
    def toggleMinimizeWindow(self, win_id):
        win_id_str = str(win_id)
        _log(f"toggleMinimizeWindow: {win_id_str}")
        self._exec_window_action(win_id_str, _TOGGLE_MINIMIZE_WINDOW_JS)
        self._optimistic_update(win_id_str, "toggle")
        self._schedule_refresh()

    @dbus.service.method(INTERFACE_NAME, in_signature="s", out_signature="")
    def activateOrMinimizeWindow(self, win_id):
        self.toggleMinimizeWindow(win_id)

    @dbus.service.method(INTERFACE_NAME, in_signature="s", out_signature="")
    def closeWindow(self, win_id):
        win_id_str = str(win_id)
        _log(f"closeWindow: {win_id_str}")
        self._exec_window_action(win_id_str, "w.closeWindow();")
        self._schedule_refresh()

    def _parse_app_keys(self, app_keys_csv: str) -> list[str]:
        keys: list[str] = []
        seen: set[str] = set()
        for raw in str(app_keys_csv or "").split(","):
            k = raw.strip().lower()
            if not k:
                continue
            for variant in (k, k[:-8] if k.endswith(".desktop") else k):
                if variant and variant not in seen:
                    seen.add(variant)
                    keys.append(variant)
        return keys

    def _recent_files_db_path(self) -> str:
        return os.path.expanduser("~/.local/share/kactivitymanagerd/resources/database")

    @dbus.service.method(INTERFACE_NAME, in_signature="", out_signature="s")
    def getDesktops(self):
        try:
            vdm = self.bus.get_object("org.kde.KWin", "/VirtualDesktopManager")
            props = dbus.Interface(vdm, "org.freedesktop.DBus.Properties")
            raw = props.Get("org.kde.KWin.VirtualDesktopManager", "desktops")
            out = []
            for item in raw:
                pos = int(item[0])
                uid = str(item[1])
                name = str(item[2] or "").strip() or f"Desktop {pos + 1}"
                out.append({"number": pos + 1, "id": uid, "name": name})
            return json.dumps(out, ensure_ascii=False)
        except Exception as e:
            _log(f"getDesktops error: {e}")
            return "[]"

    @dbus.service.method(INTERFACE_NAME, in_signature="s", out_signature="s")
    def getRecentFiles(self, app_keys_csv):
        keys = self._parse_app_keys(app_keys_csv)
        db_path = self._recent_files_db_path()
        if not keys or not os.path.isfile(db_path):
            return "[]"
        try:
            conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True, timeout=1.0)
            try:
                placeholders = ",".join("?" for _ in keys)
                rows = conn.execute(
                    f"""
                    SELECT targettedResource, MAX(lastUpdate) AS ts
                    FROM ResourceScoreCache
                    WHERE lower(initiatingAgent) IN ({placeholders})
                    GROUP BY targettedResource
                    ORDER BY ts DESC
                    LIMIT 5
                    """,
                    keys,
                ).fetchall()
            finally:
                conn.close()
            out = []
            for row in rows:
                res = str(row[0] or "").strip()
                if not res:
                    continue
                is_url = res.startswith(("http://", "https://"))
                if is_url:
                    label = res
                elif res.startswith("file://"):
                    path_part = res[7:]
                    label = os.path.basename(path_part.rstrip("/")) or path_part or res
                elif res.startswith("/"):
                    label = os.path.basename(res.rstrip("/")) or res
                else:
                    label = res
                out.append({"url": res, "label": label, "isUrl": is_url})
            return json.dumps(out, ensure_ascii=False)
        except Exception as e:
            _log(f"getRecentFiles error: {e}")
            return "[]"

    @dbus.service.method(INTERFACE_NAME, in_signature="s", out_signature="")
    def forgetRecentFiles(self, app_keys_csv):
        keys = self._parse_app_keys(app_keys_csv)
        db_path = self._recent_files_db_path()
        if not keys or not os.path.isfile(db_path):
            return
        try:
            conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True, timeout=1.0)
            try:
                placeholders = ",".join("?" for _ in keys)
                rows = conn.execute(
                    f"""
                    SELECT DISTINCT initiatingAgent, targettedResource
                    FROM ResourceScoreCache
                    WHERE lower(initiatingAgent) IN ({placeholders})
                    """,
                    keys,
                ).fetchall()
            finally:
                conn.close()
            if not rows:
                return
            obj = self.bus.get_object(
                "org.kde.ActivityManager", "/ActivityManager/Resources/Scoring"
            )
            scoring = dbus.Interface(obj, "org.kde.ActivityManager.ResourcesScoring")
            for agent, res in rows:
                scoring.DeleteStatsForResource(":any", str(agent), str(res))
        except Exception as e:
            _log(f"forgetRecentFiles error: {e}")

    @dbus.service.method(INTERFACE_NAME, in_signature="si", out_signature="")
    def moveToDesktop(self, win_id, desktop_number):
        win_id_str = str(win_id)
        num = int(desktop_number)
        _log(f"moveToDesktop: {win_id_str} -> {num}")
        if num <= 0:
            self._exec_window_action(win_id_str, "w.onAllDesktops = !w.onAllDesktops;")
        else:
            self._exec_window_action(
                win_id_str,
                (
                    "w.onAllDesktops = false;\n"
                    "    var ds = workspace.desktops;\n"
                    f"    if (ds && {num} >= 1 && {num} <= ds.length) {{\n"
                    f"        w.desktops = [ds[{num - 1}]];\n"
                    "    }"
                ),
            )
        self._schedule_refresh()

    @dbus.service.method(INTERFACE_NAME, in_signature="s", out_signature="")
    def toggleMaximizeWindow(self, win_id):
        win_id_str = str(win_id)
        _log(f"toggleMaximizeWindow: {win_id_str}")
        self._exec_window_action(
            win_id_str,
            (
                "var isMax = false;\n"
                "    try {\n"
                "        var mm = (typeof w.maximizeMode === 'function') ? w.maximizeMode() : w.maximizeMode;\n"
                "        if (mm !== undefined && mm !== null && Number(mm) === 3) isMax = true;\n"
                "    } catch (e) {}\n"
                "    if (!isMax) {\n"
                "        try {\n"
                "            var areaOpt = (typeof KWin !== 'undefined' && KWin.MaximizeArea !== undefined) ? KWin.MaximizeArea : 2;\n"
                "            var a = workspace.clientArea(areaOpt, w);\n"
                "            var fg = w.frameGeometry;\n"
                "            if (a && fg && Math.abs(fg.width - a.width) <= 6 && Math.abs(fg.height - a.height) <= 6) isMax = true;\n"
                "        } catch (e) {}\n"
                "    }\n"
                "    w.setMaximize(!isMax, !isMax);"
            ),
        )
        self._schedule_refresh()

    @dbus.service.method(INTERFACE_NAME, in_signature="s", out_signature="")
    def toggleKeepAbove(self, win_id):
        win_id_str = str(win_id)
        _log(f"toggleKeepAbove: {win_id_str}")
        self._exec_window_action(win_id_str, "w.keepAbove = !w.keepAbove;")
        self._schedule_refresh()

    @dbus.service.method(INTERFACE_NAME, in_signature="s", out_signature="")
    def toggleKeepBelow(self, win_id):
        win_id_str = str(win_id)
        _log(f"toggleKeepBelow: {win_id_str}")
        self._exec_window_action(win_id_str, "w.keepBelow = !w.keepBelow;")
        self._schedule_refresh()

    @dbus.service.method(INTERFACE_NAME, in_signature="s", out_signature="")
    def toggleFullscreen(self, win_id):
        win_id_str = str(win_id)
        _log(f"toggleFullscreen: {win_id_str}")
        self._exec_window_action(win_id_str, "w.fullScreen = !w.fullScreen;")
        self._schedule_refresh()

    @dbus.service.method(INTERFACE_NAME, in_signature="sii", out_signature="s")
    def captureWindowThumbnail(self, win_id, max_width, max_height):
        win_id_str = str(win_id or "")
        if not win_id_str:
            return ""
        r_fd = None
        w_fd = None
        try:
            from PIL import Image

            obj = self.bus.get_object("org.kde.KWin", "/org/kde/KWin/ScreenShot2")
            iface = dbus.Interface(obj, "org.kde.KWin.ScreenShot2")
            r_fd, w_fd = os.pipe()
            res = iface.CaptureWindow(
                win_id_str,
                dbus.Dictionary({"include-decoration": dbus.Boolean(True)}, signature="sv"),
                dbus.types.UnixFd(w_fd),
            )
            os.close(w_fd)
            w_fd = None

            chunks = []
            while True:
                chunk = os.read(r_fd, 65536)
                if not chunk:
                    break
                chunks.append(chunk)
            os.close(r_fd)
            r_fd = None

            data = b"".join(chunks)
            w = int(res.get("width", 0))
            h = int(res.get("height", 0))
            stride = int(res.get("stride", w * 4))
            fmt = int(res.get("format", 18))
            if w <= 0 or h <= 0 or len(data) < stride * h:
                return ""

            if fmt in (16, 17, 18):
                raw_mode = "RGBX"
            elif fmt in (4, 5, 6):
                raw_mode = "BGRX"
            else:
                raw_mode = "RGBX"

            buf_mode = "RGBX" if raw_mode == "RGBX" else "RGB"
            img = Image.frombuffer(buf_mode, (w, h), data, "raw", raw_mode, stride, 1).convert("RGB")

            max_px_w = max(64, int(max_width))
            max_px_h = max(64, int(max_height))
            max_display_w = max(64, max_px_w // 2)
            max_display_h = max(64, max_px_h // 2)
            scale = min(max_display_w / w, max_display_h / h, 1.0)
            disp_w = max(1, round(w * scale))
            disp_h = max(1, round(h * scale))

            img.thumbnail((max_px_w, max_px_h), Image.Resampling.BILINEAR)

            os.makedirs(THUMBS_DIR, exist_ok=True)
            norm_id = _norm_id(win_id_str) or "win"
            self._thumb_seq += 1
            out_path = os.path.join(THUMBS_DIR, f"{norm_id}_{self._thumb_seq}.png")

            fd, tmp_path = tempfile.mkstemp(prefix=f".{norm_id}_", suffix=".png", dir=THUMBS_DIR)
            try:
                with os.fdopen(fd, "wb") as f:
                    img.save(f, format="PNG")
                os.chmod(tmp_path, 0o644)
                os.replace(tmp_path, out_path)
            except Exception:
                try:
                    os.unlink(tmp_path)
                except OSError:
                    pass
                raise

            prev_path = self._thumb_files.get(norm_id)
            if prev_path and prev_path != out_path:
                try:
                    os.unlink(prev_path)
                except OSError:
                    pass
            self._thumb_files[norm_id] = out_path

            return json.dumps(
                {"url": f"file://{out_path}", "width": disp_w, "height": disp_h},
                ensure_ascii=False,
            )
        except Exception as e:
            _log(f"captureWindowThumbnail({win_id_str}) error: {e}")
            return ""
        finally:
            if w_fd is not None:
                try:
                    os.close(w_fd)
                except OSError:
                    pass
            if r_fd is not None:
                try:
                    os.close(r_fd)
                except OSError:
                    pass


def main() -> int:
    dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
    session_bus = dbus.SessionBus()
    _bus_name = dbus.service.BusName(
        BUS_NAME,
        session_bus,
        replace_existing=True,
        allow_replacement=True,
        do_not_queue=True,
    )
    bridge = QSKWinBridge(session_bus, OBJECT_PATH)

    GLib.timeout_add(300, bridge.load_kwin_listener)
    GLib.timeout_add(450, bridge.ensure_minimize_effect)
    GLib.timeout_add_seconds(WATCHDOG_INTERVAL_SEC, bridge.watchdog_tick)

    loop = GLib.MainLoop()

    def _handle_signal(_signum, _frame):
        loop.quit()

    signal.signal(signal.SIGINT, _handle_signal)
    signal.signal(signal.SIGTERM, _handle_signal)

    try:
        loop.run()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())