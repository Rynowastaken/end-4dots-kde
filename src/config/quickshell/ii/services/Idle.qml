pragma Singleton
import qs.modules.common
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland

/**
 * KDE Plasma 6 Wayland idle & sleep inhibitor.
 *
 * Uses two complementary mechanisms:
 * 1. Persistent `systemd-inhibit --what=idle:sleep --mode=block cat` process
 *    with `stdinEnabled: true` so the lock is visible in `systemd-inhibit --list`
 *    and respected by systemd-logind + KDE PowerDevil. Closing stdin on toggle
 *    off, reload, or Quickshell exit sends EOF to `cat`, tearing down both `cat`
 *    and `systemd-inhibit` cleanly with no orphan processes.
 * 2. Wayland `IdleInhibitor` (zwp_idle_inhibit_manager_v1) attached to a mapped
 *    1x1 transparent, click-through `PanelWindow` so KWin inhibits Wayland idle
 *    (screen dimming, DPMS, and kscreenlocker).
 */
Singleton {
    id: root

    property bool inhibit: false
    property bool _restoredFromPersistent: false

    function _restoreFromPersistent() {
        if (root._restoredFromPersistent || !Persistent.ready)
            return;
        root._restoredFromPersistent = true;
        root.inhibit = Persistent.states.idle.inhibit ?? false;
    }

    function _syncInhibitProcess() {
        if (root.inhibit) {
            if (!inhibitProc.running) {
                inhibitProc.stdinEnabled = true;
                inhibitProc.running = true;
            }
        } else {
            inhibitProc.stdinEnabled = false;
            if (inhibitProc.running) {
                inhibitProc.running = false;
            }
        }
    }

    Component.onCompleted: {
        _restoreFromPersistent();
        _syncInhibitProcess();
    }

    Component.onDestruction: {
        inhibitProc.stdinEnabled = false;
        inhibitProc.running = false;
    }

    onInhibitChanged: {
        _syncInhibitProcess();
    }

    Connections {
        target: Persistent
        function onReadyChanged() {
            root._restoreFromPersistent();
        }
    }

    function toggleInhibit(active = null) {
        root._restoredFromPersistent = true;
        if (active !== null) {
            root.inhibit = active;
        } else {
            root.inhibit = !root.inhibit;
        }
        Persistent.states.idle.inhibit = root.inhibit;
    }

    Process {
        id: inhibitProc
        command: [
            "systemd-inhibit",
            "--what=idle:sleep",
            "--who=Quickshell",
            "--why=Keep awake",
            "--mode=block",
            "cat"
        ]
        onExited: (exitCode, exitStatus) => {
            if (root.inhibit && exitCode !== 0) {
                console.warn("[Idle] systemd-inhibit exited unexpectedly with code", exitCode);
            }
        }
    }

    // Wayland idle inhibitor (zwp_idle_inhibit_manager_v1)
    // KWin requires a mapped, non-zero-sized surface for the inhibitor to take effect.
    IdleInhibitor {
        id: idleInhibitor
        enabled: root.inhibit
        window: PanelWindow {
            id: inhibitorWindow
            visible: root.inhibit
            implicitWidth: 1
            implicitHeight: 1
            exclusionMode: ExclusionMode.Ignore
            color: "transparent"
            anchors {
                right: true
                bottom: true
            }
            mask: Region {
                item: null
            }
        }
    }
}