import qs.modules.common
import qs.services
import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
pragma Singleton
pragma ComponentBehavior: Bound

Singleton {
    id: root
    property bool barOpen: true
    property bool crosshairOpen: false
    property bool sidebarLeftOpen: false
    property bool sidebarRightOpen: false
    property bool mediaControlsOpen: false
    property bool osdBrightnessOpen: false
    property bool osdVolumeOpen: false
    property bool oskOpen: false
    property bool overlayOpen: false
    property bool overviewOpen: false
    property bool regionSelectorOpen: false
    property bool searchOpen: false
    property bool screenLocked: false
    property bool screenLockContainsCharacters: false
    property bool screenUnlockFailed: false
    property bool screenTranslatorOpen: false
    property bool sessionOpen: false
    property bool superDown: false
    property bool superReleaseMightTrigger: true
    property bool wallpaperSelectorOpen: false
    property bool workspaceShowNumbers: false

    signal appMenuToggleRequested() // Handled by the dock, which owns the app menus

    // Space kept free around maximized windows on a screen, so that they float like the bar does.
    // The shell's own panels that respect reserved space should cancel it with a negative margin.
    readonly property bool windowGapEnabled: Config.options.bar.vertical && Config.options.bar.cornerStyle == 1 && Config.options.bar.floatWindowGap
    function windowGapOn(screen): real {
        const list = Config.options.bar.screenList;
        const hasBar = root.barOpen && (list.length === 0 || list.includes(screen?.name ?? ""));
        return root.windowGapEnabled && hasBar ? Appearance.sizes.hyprlandGapsOut : 0;
    }

    onSidebarRightOpenChanged: {
        if (GlobalStates.sidebarRightOpen) {
            Notifications.timeoutAll();
            Notifications.markAllRead();
        }
    }

    IpcHandler {
        target: "super"

        function press(): void {
            root.superReleaseMightTrigger = true;
            root.superDown = true;
        }

        function release(): void {
            root.superDown = false;
        }

        function interrupt(): void {
            root.superReleaseMightTrigger = false;
        }
    }

    GlobalShortcut {
        name: "workspaceNumber"
        description: "Hold to show workspace numbers, release to show icons"

        onPressed: {
            root.superDown = true
        }
        onReleased: {
            root.superDown = false
        }
    }
}