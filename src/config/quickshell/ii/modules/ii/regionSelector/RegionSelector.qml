pragma ComponentBehavior: Bound
import qs
import qs.modules.common
import qs.modules.common.utils
import qs.services
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland

Scope {
    id: root

    property var action: RegionSelection.SnipAction.Copy
    property var selectionMode: RegionSelection.SelectionMode.RectCorners

    // Shared single full-desktop capture on KDE (avoids per-monitor spectacle -f race)
    property string sharedScreenshotPath: ""
    property bool sharedCaptureReady: false
    property bool sharedCaptureConsumed: false

    function _cleanupUnusedSharedCapture() {
        if (!root.sharedCaptureConsumed && root.sharedScreenshotPath !== "") {
            Quickshell.execDetached(["rm", "-f", root.sharedScreenshotPath]);
        }
        root.sharedScreenshotPath = "";
        root.sharedCaptureReady = false;
        root.sharedCaptureConsumed = false;
    }

    function dismiss() {
        GlobalStates.regionSelectorOpen = false;
    }

    Connections {
        target: GlobalStates
        function onRegionSelectorOpenChanged() {
            if (HyprlandData.isHyprland)
                return;
            if (GlobalStates.regionSelectorOpen) {
                HyprlandData.updateMonitors();
                // Pull current window positions and stacking for the window outlines
                Quickshell.execDetached(["qdbus6", "org.kde.qs", "/bridge", "org.kde.qs.bridge.refreshWindows"]);
                root.sharedCaptureReady = false;
                root.sharedCaptureConsumed = false;
                root.sharedScreenshotPath = `${Directories.screenshotTemp}/desktop-${Date.now()}.png`;
                sharedScreenshotProc.running = false;
                sharedScreenshotProc.running = true;
            } else {
                sharedScreenshotProc.running = false;
                root._cleanupUnusedSharedCapture();
            }
        }
    }

    TempScreenshotProcess {
        id: sharedScreenshotProc
        running: false
        screen: null
        screenshotDir: Directories.screenshotTemp
        screenshotPath: root.sharedScreenshotPath
        onExited: (exitCode, exitStatus) => {
            if (!GlobalStates.regionSelectorOpen) {
                root._cleanupUnusedSharedCapture();
                return;
            }
            if (exitCode !== 0) {
                console.warn("[RegionSelector] spectacle full-desktop capture failed with exit code:", exitCode);
                root.dismiss();
                return;
            }
            root.sharedCaptureReady = true;
        }
    }

    Variants {
        model: Quickshell.screens
        delegate: Loader {
            id: regionSelectorLoader
            required property var modelData
            active: GlobalStates.regionSelectorOpen && (HyprlandData.isHyprland || root.sharedCaptureReady)

            sourceComponent: RegionSelection {
                screen: regionSelectorLoader.modelData
                useSharedScreenshot: !HyprlandData.isHyprland
                sharedScreenshotPath: root.sharedScreenshotPath
                onSnipStarted: root.sharedCaptureConsumed = true
                onDismiss: root.dismiss()
                action: root.action
                selectionMode: root.selectionMode
            }
        }
    }

    function screenshot() {
        root.action = RegionSelection.SnipAction.Copy;
        root.selectionMode = RegionSelection.SelectionMode.RectCorners;
        GlobalStates.regionSelectorOpen = true;
    }

    function search() {
        root.action = RegionSelection.SnipAction.Search;
        if (Config.options.search.imageSearch.useCircleSelection) {
            root.selectionMode = RegionSelection.SelectionMode.Circle;
        } else {
            root.selectionMode = RegionSelection.SelectionMode.RectCorners;
        }
        GlobalStates.regionSelectorOpen = true;
    }

    function ocr() {
        root.action = RegionSelection.SnipAction.CharRecognition;
        root.selectionMode = RegionSelection.SelectionMode.RectCorners;
        GlobalStates.regionSelectorOpen = true;
    }

    function record() {
        if (!HyprlandData.isHyprland) {
            // KDE Spectacle -R r does not accept CLI region coordinates; open it directly
            GlobalStates.regionSelectorOpen = false;
            Quickshell.execDetached([Directories.recordScriptPath]);
            return;
        }
        root.action = RegionSelection.SnipAction.Record;
        root.selectionMode = RegionSelection.SelectionMode.RectCorners;
        // If already open then re-trigger to stop recording
        if (GlobalStates.regionSelectorOpen) GlobalStates.regionSelectorOpen = false;
        GlobalStates.regionSelectorOpen = true;
    }

    function recordWithSound() {
        if (!HyprlandData.isHyprland) {
            // KDE Spectacle -R r does not accept CLI region coordinates; open it directly
            GlobalStates.regionSelectorOpen = false;
            Quickshell.execDetached([Directories.recordScriptPath, "--sound"]);
            return;
        }
        root.action = RegionSelection.SnipAction.RecordWithSound;
        root.selectionMode = RegionSelection.SelectionMode.RectCorners;
        // If already open then re-trigger to stop recording
        if (GlobalStates.regionSelectorOpen) GlobalStates.regionSelectorOpen = false;
        GlobalStates.regionSelectorOpen = true;
    }

    IpcHandler {
        target: "region"

        function screenshot() {
            root.screenshot();
        }
        function search() {
            root.search();
        }
        function ocr() {
            root.ocr();
        }
        function record() {
            root.record();
        }
        function recordWithSound() {
            root.recordWithSound();
        }
    }

    GlobalShortcut {
        name: "regionScreenshot"
        description: "Takes a screenshot of the selected region"
        onPressed: root.screenshot()
    }
    GlobalShortcut {
        name: "regionSearch"
        description: "Searches the selected region"
        onPressed: root.search()
    }
    GlobalShortcut {
        name: "regionOcr"
        description: "Recognizes text in the selected region"
        onPressed: root.ocr()
    }
    GlobalShortcut {
        name: "regionRecord"
        description: "Records the selected region"
        onPressed: root.record()
    }
    GlobalShortcut {
        name: "regionRecordWithSound"
        description: "Records the selected region with sound"
        onPressed: root.recordWithSound()
    }
}
