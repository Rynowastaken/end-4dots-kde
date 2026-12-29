#!/usr/bin/env python3
"""Run the real LauncherSearch singleton against isolated Qt Quick Test doubles.

No Quickshell session, user clipboard, desktop files, command execution, or
network is involved. Dependencies: Python 3, Qt 6 Declarative and Qt Quick Test.
"""
from pathlib import Path
import os
import shutil
import subprocess
import tempfile

BASE = Path(__file__).resolve().parent
SHELL = BASE.parent / "src/config/quickshell/ii"


def module(root, name, types):
    folder = root.joinpath(*name.split("."))
    folder.mkdir(parents=True, exist_ok=True)
    entries = ["module " + name]
    for decl, source in types.items():
        typename = decl.split()[-1]
        target = folder / (typename + ".qml")
        if isinstance(source, Path):
            shutil.copyfile(source, target)
        else:
            qualifier = "pragma Singleton\n" if decl.startswith("singleton ") else ""
            target.write_text(qualifier + "import QtQuick\n" + source + "\n")
        entries.append(f"{decl} 1.0 {target.name}")
    (folder / "qmldir").write_text("\n".join(entries) + "\n")


def main():
    runner = (os.environ.get("QMLTESTRUNNER") or shutil.which("qmltestrunner6")
              or shutil.which("qmltestrunner") or "/usr/lib/qt6/bin/qmltestrunner")
    with tempfile.TemporaryDirectory(prefix="launcher-test-") as tmp:
        root = Path(tmp)
        imports = root / "imports"
        module(imports, "Quickshell", {
            "Singleton": "Item {}",
            "singleton Quickshell": """QtObject {
                property string clipboardText: ""
                property var lastCommand: []
                function execDetached(args) { lastCommand = args }
                function shellPath(str) { return str }
                function iconPath(name, fallback) { return "" }
            }""",
            "singleton DesktopEntries": "QtObject { property var applications: ({values: []}) }",
        })
        module(imports, "Quickshell.Io", {
            "Process": """Item {
                property var command: []
                property bool running: false
                property QtObject stdout
                signal exited(int exitCode, int exitStatus)
            }""",
            "SplitParser": "QtObject { signal read(string data) }",
            "StdioCollector": 'QtObject { property string text: ""; signal streamFinished() }',
        })
        module(imports, "Quickshell.Hyprland", {
            "singleton Hyprland": "QtObject { function dispatch(cmd) {} }",
        })
        module(imports, "qs", {
            "singleton GlobalStates": "QtObject { property bool overviewOpen: false }",
        })
        module(imports, "Quickshell.Widgets", {
            "IconImage": 'Item { property url source; property int implicitSize: 20 }',
        })
        module(imports, "qs.modules.common.widgets", {
            "RippleButton": """import QtQuick.Controls
                Button { property real buttonRadius: 4; property color colBackground: "white"
                    property color colBackgroundHover: "gray"; property color colRipple: "gray"
                    property color colBackgroundToggled: "gray"; property color colBackgroundToggledHover: "gray"
                    property color colRippleToggled: "gray"; property bool toggled: false
                    background: Rectangle { implicitHeight: 30 }
                    property var altAction: () => {} }""",
            "MaterialSymbol": """Text { property int iconSize:16; property real fill:0; property bool animateChange:false
                font.pixelSize: iconSize; font.family: "Material Symbols Rounded" }""",
            "ToolbarButton": SHELL / "modules/common/widgets/ToolbarButton.qml",
            "IconToolbarButton": SHELL / "modules/common/widgets/IconToolbarButton.qml",
            "MaterialShape": """Rectangle {
                enum Shape { Circle, Square, SoftBurst }
                property var shape }""",
            "StyledText": "Text {}",
            "StyledScrollBar": "import QtQuick.Controls\nScrollBar {}",
            "StyledRectangularShadow": "Item {property var target}",
            "PointingHandInteraction": "Item {}",
            "StyledToolTip": 'Item { property string text: "" }',
            "Favicon": 'Item { objectName: "favicon"; property int size; property url url }',
            "CliphistImage": """Item { objectName: "preview"; property string entry
                property int maxWidth; property int maxHeight; property bool blur }""",
        })
        module(imports, "org.kde.kirigami", {
            "Icon": 'Item { property var source; property string fallback; property bool roundToIconSize; property bool isMask }',
        })
        module(imports, "qs.modules.ii.overview", {
            "SearchTools": SHELL / "modules/ii/overview/SearchTools.qml",
            "SearchItem": SHELL / "modules/ii/overview/SearchItem.qml",
        })
        # Make the real dock card a child in QtTest's offscreen window instead
        # of a desktop layer-shell surface. Do not replace input, selection,
        # result delegates, close/show, focus or shortcut logic.
        dock = (SHELL / "modules/ii/dock/DockAppMenu.qml").read_text()
        dock = dock.replace("import Quickshell.Wayland", "").replace("PanelWindow {", "Rectangle {", 1)
        native_start = dock.index("    BackgroundEffect.blurRegion:")
        native_end = dock.index("    Timer {\n        id: initialFocusTimer", native_start)
        dock = dock[:native_start] + "    Timer { id: menuBlurTimer }\n" + dock[native_end:]
        staged = root / "DockAppMenu.qml"
        staged.write_text(dock)
        module(imports, "dockfixture", {"DockAppMenu": staged})
        module(imports, "qs.modules.common", {
            "singleton Appearance": """QtObject {
                property var animationCurves: ({emphasizedDecel:[0,0,1,1,1,1], emphasizedAccel:[0,0,1,1,1,1]})
                property var rounding: ({normal: 4, full: 8, verylarge:12})
                property Component colorAnimation: Component { ColorAnimation { duration: 0 } }
                property var animation: ({elementMoveFast: {colorAnimation: colorAnimation}})
                property var font: ({family: {main:"sans", monospace:"monospace"},
                    pixelSize: {normal:14, small:12, smallie:11, smaller:10, larger:16, hugeass:18}})
                property var m3colors: ({m3onSurface:"#222", m3onPrimary:"#fff"})
                property var colors: ({colPrimary:"#333", colPrimaryContainer:"#777",
                    colPrimaryContainerActive:"#555", colOnPrimaryContainer:"#fff",
                    colLayer0:"#222", colLayer0Border:"#111", colLayer1:"#333", colLayer1Hover:"#444",
                    colOnLayer0:"#fff", colOnLayer1:"#fff", colSecondaryContainer:"#333",
                    colOnSecondaryContainer:"#fff", colLayer2Hover:"#444",
                    colOnPrimary:"#fff", colOnSurfaceVariant:"#aaa", colPrimaryHover:"#444", colSurfaceContainerHigh:"#555",
                    colSubtext:"#aaa", colSecondaryContainerHover:"#ccc", colSecondaryContainerActive:"#ddd"})
            }""",
            "singleton Config": """QtObject {
                property var options: ({apps: {terminal: "terminal"}, search: {
                    nonAppResultDelay: 10, engineBaseUrl: "https://example.invalid/?q=",
                    excludedSites: [], prefix: {app: ">", clipboard: ";", emojis: ":",
                        math: "=", action: "/", shellCommand: "$", webSearch: "?",
                        showDefaultActionsWithoutPrefix: true}},
                    workSafety: {enable: {clipboard: true},
                        triggerCondition: {networkNameKeywords: ["campus"], linkKeywords: ["private.invalid"]}}})
            }""",
            "singleton Directories": """QtObject {
                property url userActions: Qt.resolvedUrl("nonexistent-actions")
                property string wallpaperSwitchScriptPath: "/nonexistent/wallpaper-switch"
            }""",
        })
        module(imports, "qs.modules.common.models", {
            "LauncherSearchResult": SHELL / "modules/common/models/LauncherSearchResult.qml",
        })
        module(imports, "qs.modules.common.functions", {
            "singleton ColorUtils": "QtObject { function transparentize(color, opacity) { return color } }",
            "singleton StringUtils": SHELL / "modules/common/functions/StringUtils.qml",
            "singleton FileUtils": SHELL / "modules/common/functions/FileUtils.qml",
        })
        module(imports, "qs.services", {
            "singleton LauncherSearch": SHELL / "services/LauncherSearch.qml",
            "singleton Translation": "QtObject { function tr(str) { return str } }",
            "singleton Network": 'QtObject { property string networkName: "campus Wi-Fi" }',
            "singleton SongRec": """QtObject {property bool running: false; property int calls:0
                function toggleRunning() { running = !running; calls++; } }""",
            "singleton Todo": """QtObject {
                property string added: ""
                function addTask(task) { added = task }
            }""",
            "singleton Emojis": 'QtObject { function fuzzyQuery(q) { return q === "star" ? ["★ star"] : [] } }',
            "singleton Cliphist": """QtObject {
                property string copied: ""; property string deleted: ""
                function fuzzyQuery(q) { return q === "none" ? [] : ["11\\thttps://private.invalid", "12\\tPNG image"] }
                function entryIsImage(e) { return e.includes("PNG") }
                function copy(e) { copied = e }
                function deleteEntry(e) { deleted = e }
            }""",
            "singleton TaskbarApps": "QtObject { property var apps: [] }",
            "singleton HyprlandData": "QtObject { property bool isHyprland: true }",
            "singleton GlobalFocusGrab": """QtObject { signal dismissed()
                function addDismissable(obj) {} function removeDismissable(obj) {} }""",
            "singleton AppSearch": """QtObject {
                property var list: []
                function normalizeAppId(s) { return s }
                property int launches: 0; property int secondary: 0
                function fuzzyQuery(q) {
                    if (q.toLowerCase() !== "demo") return []
                    return [{name:"Demo", id:"demo.desktop", icon:"demo", keywords:[], comment:"",
                        genericName:"", runInTerminal:false, execute:() => launches++, actions:[
                            {name:"New window", icon:"window", runInTerminal:false, execute:() => secondary++}]}]
                }
            }""",
        })
        home = root / "home"
        home.mkdir()
        runtime = root / "runtime"
        runtime.mkdir(mode=0o700)
        env = dict(os.environ, QT_QPA_PLATFORM="offscreen", QT_QUICK_BACKEND="software", QT_QUICK_CONTROLS_STYLE="Basic",
                   QML_DISABLE_DISK_CACHE="1", HOME=str(home), XDG_CONFIG_HOME=str(home / ".config"),
                   XDG_RUNTIME_DIR=str(runtime), DBUS_SESSION_BUS_ADDRESS="unix:path=/nonexistent")
        env.pop("QML2_IMPORT_PATH", None)
        env.pop("QML_IMPORT_PATH", None)
        subprocess.run([runner, "-input", str(BASE / "launcher-search"), "-import", str(imports)],
                       env=env, check=True, timeout=30)


if __name__ == "__main__":
    main()
