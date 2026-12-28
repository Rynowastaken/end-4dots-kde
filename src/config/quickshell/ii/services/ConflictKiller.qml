pragma Singleton

import qs.modules.common
import qs.modules.common.functions
import QtQuick
import Quickshell
import Quickshell.Io

Singleton {
    id: root

    property string killDialogQmlPath: FileUtils.trimFileProtocol(Quickshell.shellPath("killDialog.qml"))
    readonly property bool isKdePlasma: {
        const desktop = (Quickshell.env("XDG_CURRENT_DESKTOP") || "").toUpperCase();
        const session = (Quickshell.env("KDE_FULL_SESSION") || "").toLowerCase();
        return desktop.includes("KDE") || session === "true" || session === "1";
    }

    function load() {
        // dummy to force init
    }

    Connections {
        target: Config
        function onReadyChanged() {
            if (Config.ready) checkConflictsProc.running = true
        }
    }

    Process {
        id: checkConflictsProc
        // On KDE Plasma hybrid sessions, kded6 is required by Plasma/KWin/StatusNotifierWatcher.
        command: ["bash", "-c", root.isKdePlasma
            ? `echo ";$(pidof mako dunst)"`
            : `echo "$(pidof kded6);$(pidof mako dunst)"`]
        stdout: StdioCollector {
            onStreamFinished: {
                const output = this.text;
                const conflictingTrays = !root.isKdePlasma && output.split(";")[0].trim().length > 0;
                const conflictingNotifications = (output.split(";")[1] || "").trim().length > 0;
                var openDialog = false;
                if (conflictingTrays) {
                    if (!Config.options.conflictKiller.autoKillTrays) openDialog = true;
                    else Quickshell.execDetached(["killall", "kded6"])
                }
                if (conflictingNotifications) {
                    if (!Config.options.conflictKiller.autoKillNotificationDaemons) openDialog = true;
                    else Quickshell.execDetached(["killall", "mako", "dunst"])
                }
                if (openDialog) {
                    Quickshell.execDetached(["qs", "-p", root.killDialogQmlPath])
                }
            }
        }
    }
}