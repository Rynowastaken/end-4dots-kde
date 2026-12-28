pragma ComponentBehavior: Bound
import qs
import qs.services
import qs.modules.common
import qs.modules.common.functions
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland

Scope {
    id: root

    required property Component lockSurface
    property alias context: lockContext

    // KWin does not implement ext-session-lock-v1. Detect KDE Plasma up front so we
    // avoid failed WlSessionLock activation and use a WlrLayershell overlay directly.
    // On other compositors, try WlSessionLock first and fall back dynamically if it
    // never becomes secure.
    readonly property bool isKdePlasma: {
        const desktop = (Quickshell.env("XDG_CURRENT_DESKTOP") || "").toLowerCase();
        const kdeSession = (Quickshell.env("KDE_FULL_SESSION") || "").toLowerCase();
        return desktop.includes("kde") || kdeSession === "true" || kdeSession === "1";
    }
    property bool useLayerShellFallback: isKdePlasma
    property bool fallbackSurfaceReady: false

    property Component sessionLockSurface: WlSessionLockSurface {
        id: sessionLockSurface
        color: "transparent"
        Loader {
            active: GlobalStates.screenLocked
            anchors.fill: parent
            opacity: active ? 1 : 0
            Behavior on opacity {
                animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
            }
            sourceComponent: root.lockSurface
        }
    }

    Process {
        id: unlockKeyringProc
        onExited: (exitCode, exitStatus) => {
            KeyringStorage.fetchKeyringData();
        }
    }
    function unlockKeyring() {
        unlockKeyringProc.exec({
            environment: ({
                "UNLOCK_PASSWORD": lockContext.currentText
            }),
            command: ["bash", "-c", Quickshell.shellPath("scripts/keyring/unlock.sh")]
        })
    }

    // Brief delay so Background.qml promotes to WlrLayer.Overlay first, guaranteeing
    // our lock overlay PanelWindow maps on top of the blurred background + clock.
    Timer {
        id: fallbackShowTimer
        interval: 60
        repeat: false
        onTriggered: {
            if (GlobalStates.screenLocked && root.useLayerShellFallback) {
                root.fallbackSurfaceReady = true;
            }
        }
    }

    // Dynamic fallback for non-KDE compositors that also lack ext-session-lock-v1.
    Timer {
        id: sessionLockFallbackTimer
        interval: 250
        repeat: false
        onTriggered: {
            if (GlobalStates.screenLocked && !lock.secure) {
                console.warn("[LockScreen] ext-session-lock-v1 unavailable; falling back to WlrLayershell overlay.");
                root.useLayerShellFallback = true;
                root.fallbackSurfaceReady = true;
            }
        }
    }

    // This stores all the information shared between the lock surfaces on each screen.
    // https://github.com/quickshell-mirror/quickshell-examples/tree/master/lockscreen
    LockContext {
        id: lockContext

        Connections {
            target: GlobalStates
            function onScreenLockedChanged() {
                if (GlobalStates.screenLocked) {
                    GlobalStates.sessionOpen = false;
                    lockContext.reset();
                    lockContext.pollCapsLock();
                    lockContext.tryFingerUnlock();
                    if (root.useLayerShellFallback) {
                        root.fallbackSurfaceReady = false;
                        fallbackShowTimer.restart();
                    } else {
                        sessionLockFallbackTimer.restart();
                    }
                } else {
                    fallbackShowTimer.stop();
                    sessionLockFallbackTimer.stop();
                    root.fallbackSurfaceReady = false;
                    lockContext.reset();
                }
            }
        }

        onUnlocked: (targetAction) => {
            // Perform the target action if it's not just unlocking
            if (targetAction == LockContext.ActionEnum.Poweroff) {
                lockContext.reset();
                Session.poweroff();
                return;
            } else if (targetAction == LockContext.ActionEnum.Reboot) {
                lockContext.reset();
                Session.reboot();
                return;
            } else if (targetAction == LockContext.ActionEnum.Logout) {
                GlobalStates.screenLocked = false;
                lockContext.reset();
                Session.logout();
                return;
            }

            // Unlock the keyring if configured to do so (before reset clears currentText)
            if (Config.options.lock.security.unlockKeyring) root.unlockKeyring(); // Async

            // Unlock the screen before exiting, or the compositor will display a
            // fallback lock you can't interact with.
            GlobalStates.screenLocked = false;

            // Reset
            lockContext.reset();

            // Post-unlock actions
            if (lockContext.alsoInhibitIdle) {
                lockContext.alsoInhibitIdle = false;
                Idle.toggleInhibit(true);
            }
        }
    }

    WlSessionLock {
        id: lock
        locked: GlobalStates.screenLocked && !root.useLayerShellFallback
        surface: root.sessionLockSurface
    }

    // Layer-shell fallback overlay for compositors without ext-session-lock-v1 (e.g. KDE KWin)
    Variants {
        id: fallbackLockVariants
        model: (root.useLayerShellFallback && root.fallbackSurfaceReady && GlobalStates.screenLocked)
            ? Quickshell.screens
            : []

        PanelWindow {
            id: fallbackLockWindow
            required property ShellScreen modelData

            screen: modelData
            color: "transparent"
            exclusionMode: ExclusionMode.Ignore
            WlrLayershell.namespace: "quickshell:lock"
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

            anchors {
                top: true
                bottom: true
                left: true
                right: true
            }

            Loader {
                active: GlobalStates.screenLocked
                anchors.fill: parent
                opacity: active ? 1 : 0
                Behavior on opacity {
                    animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
                }
                sourceComponent: root.lockSurface
            }
        }
    }

    function lock() {
        if (Config.options.lock.useHyprlock) {
            Quickshell.execDetached(["bash", "-c", "pidof hyprlock || hyprlock"]);
            return;
        }
        GlobalStates.screenLocked = true;
    }

    // Emergency / IPC failsafe dismiss so the user can never be trapped on the overlay.
    function forceUnlock() {
        fallbackShowTimer.stop();
        sessionLockFallbackTimer.stop();
        root.fallbackSurfaceReady = false;
        lockContext.reset();
        GlobalStates.screenLocked = false;
    }

    IpcHandler {
        target: "lock"

        function activate(): void {
            root.lock();
        }
        function focus(): void {
            lockContext.shouldReFocus();
        }
        function unlock(): void {
            root.forceUnlock();
        }
        function deactivate(): void {
            root.forceUnlock();
        }
        function forceUnlock(): void {
            root.forceUnlock();
        }
    }

    GlobalShortcut {
        name: "lock"
        description: "Locks the screen"

        onPressed: {
            root.lock()
        }
    }

    GlobalShortcut {
        name: "lockFocus"
        description: "Re-focuses the lock screen. This is because Hyprland after waking up for whatever reason"
            + "decides to keyboard-unfocus the lock screen"

        onPressed: {
            lockContext.shouldReFocus();
        }
    }

    function initIfReady() {
        if (!Config.ready || !Persistent.ready) return;
        if (Config.options.lock.launchOnStartup && Persistent.isNewHyprlandInstance) {
            root.lock();
        } else {
            KeyringStorage.fetchKeyringData();
        }
    }
    Connections {
        target: Config
        function onReadyChanged() {
            root.initIfReady();
        }
    }
    Connections {
        target: Persistent
        function onReadyChanged() {
            root.initIfReady();
        }
    }
}