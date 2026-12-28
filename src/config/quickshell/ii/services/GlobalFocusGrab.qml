pragma Singleton
pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Hyprland

/**
 * Manages a HyprlandFocusGrab that's to be shared by all windows.
 * "Persistent" is for windows that should always be included but not closed on dismiss, like bar and onscreen keyboard.
 * "Dismissable" is for stuff like sidebars
 */
Singleton {
    id: root

    signal dismissed()

    readonly property bool isHyprland: Boolean(Quickshell.env("HYPRLAND_INSTANCE_SIGNATURE"))
    property list<var> persistent: []
    property list<var> dismissable: []

    property bool _wasActive: false
    property int _inactiveTicks: 0
    property double _openedAtMs: 0
    readonly property int kdeGracePeriodMs: 400

    function dismiss() {
        root._wasActive = false;
        root._inactiveTicks = 0;
        root.dismissable = [];
        root.dismissed();
    }

    Component.onCompleted: {
        console.log("[GlobalFocusGrab] Initialized");
    }

    function addPersistent(window) {
        if (root.persistent.indexOf(window) === -1) {
            root.persistent = [...root.persistent, window];
        }
    }

    function removePersistent(window) {
        if (root.persistent.indexOf(window) !== -1) {
            root.persistent = root.persistent.filter(w => w !== window);
        }
    }

    function addDismissable(window) {
        root._wasActive = false;
        root._inactiveTicks = 0;
        root._openedAtMs = Date.now();
        if (root.dismissable.indexOf(window) === -1) {
            root.dismissable = [...root.dismissable, window];
        }
    }

    function removeDismissable(window) {
        if (root.dismissable.indexOf(window) !== -1) {
            root.dismissable = root.dismissable.filter(w => w !== window);
        }
        if (root.dismissable.length === 0) {
            root._wasActive = false;
            root._inactiveTicks = 0;
        }
    }

    function hasActive(element) {
        if (!element) return false;
        return Boolean(element.activeFocus) || Array.from(
            element.children ?? []
        ).some(
            (child) => hasActive(child)
        );
    }

    Timer {
        id: kdeFocusGrab
        interval: 100
        repeat: true
        running: !root.isHyprland && root.dismissable.length > 0
        onRunningChanged: {
            if (!running) {
                root._wasActive = false;
                root._inactiveTicks = 0;
            }
        }
        onTriggered: {
            let anyActive = false;
            for (let i = 0; i < root.dismissable.length; i++) {
                let w = root.dismissable[i];
                if (w && (Boolean(w.active) || Boolean(w.activeFocusItem) || root.hasActive(w?.contentItem))) {
                    anyActive = true;
                    break;
                }
            }

            if (anyActive) {
                root._wasActive = true;
                root._inactiveTicks = 0;
            } else if (root._wasActive && (Date.now() - root._openedAtMs) >= root.kdeGracePeriodMs) {
                root._inactiveTicks += 1;
                if (root._inactiveTicks >= 3) {
                    root._wasActive = false;
                    root._inactiveTicks = 0;
                    root.dismiss();
                }
            }
        }
    }

    HyprlandFocusGrab {
        id: grab
        windows: root.dismissable.every(w => !w?.focusable) || root.dismissable.some(w => hasActive(w?.contentItem)) ? [...root.dismissable, ...root.persistent] : [...root.dismissable]
        active: root.isHyprland && root.dismissable.length > 0
        onCleared: () => {
            if (root.isHyprland) {
                root.dismiss();
            }
        }
    }
}