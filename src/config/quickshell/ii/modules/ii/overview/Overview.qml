import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import Qt.labs.synchronizer
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland

Scope {
    id: overviewScope
    property bool dontAutoCancelSearch: false
    property double _lastToggleMs: 0
    readonly property int toggleDebounceMs: 300

    function openOverview() {
        overviewScope._lastToggleMs = Date.now();
        GlobalStates.overviewOpen = true;
    }

    function closeOverviewDebounced() {
        overviewScope._lastToggleMs = Date.now();
        GlobalStates.overviewOpen = false;
    }

    function toggleOverview() {
        const now = Date.now();
        if (now - overviewScope._lastToggleMs < overviewScope.toggleDebounceMs)
            return;
        overviewScope._lastToggleMs = now;
        GlobalStates.overviewOpen = !GlobalStates.overviewOpen;
    }

    PanelWindow {
        id: panelWindow
        property string searchingText: ""
        property bool _superPressedInOverview: false
        property bool _superInterruptedInOverview: false
        readonly property HyprlandMonitor monitor: Hyprland.monitorFor(panelWindow.screen)
        property bool monitorIsFocused: HyprlandData.isHyprland ? (Hyprland.focusedMonitor?.id == monitor?.id) : true
        visible: GlobalStates.overviewOpen

        WlrLayershell.namespace: "quickshell:overview"
        WlrLayershell.layer: WlrLayer.Overlay
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.keyboardFocus: !GlobalStates.overviewOpen
            ? WlrKeyboardFocus.None
            : (HyprlandData.isHyprland ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.Exclusive)
        color: "transparent"

        mask: Region {
            item: !GlobalStates.overviewOpen
                ? null
                : (HyprlandData.isHyprland ? columnLayout : backdropItem)
        }

        BackgroundEffect.blurRegion: Region {
            id: overviewBlurRegion
            regions: [
                Region {
                    item: (Config.options.appearance.transparency.enable && GlobalStates.overviewOpen) ? searchWidget.backgroundItem : null
                    radius: Math.round(searchWidget.backgroundItem?.radius ?? 0)
                },
                Region {
                    item: (Config.options.appearance.transparency.enable && GlobalStates.overviewOpen && overviewLoader.visible && overviewLoader.item) ? overviewLoader.item.backgroundItem : null
                    radius: Math.round(overviewLoader.item?.backgroundItem?.radius ?? 0)
                }
            ]
        }

        onSearchingTextChanged: {
            Qt.callLater(() => overviewBlurRegion.changed());
        }

        anchors {
            top: true
            bottom: true
            left: true
            right: true
        }
        margins {
            top: (!Config.options.bar.vertical && !Config.barAtBottom(panelWindow.screen)) ? Appearance.sizes.barHeight : 0
            bottom: (!Config.options.bar.vertical && Config.barAtBottom(panelWindow.screen)) ? Appearance.sizes.barHeight : 0
            left: (Config.options.bar.vertical && !Config.barAtBottom(panelWindow.screen)) ? Appearance.sizes.verticalBarWidth : 0
            right: (Config.options.bar.vertical && Config.barAtBottom(panelWindow.screen)) ? Appearance.sizes.verticalBarWidth : 0
        }

        Connections {
            target: GlobalStates
            function onOverviewOpenChanged() {
                if (!GlobalStates.overviewOpen) {
                    panelWindow._superPressedInOverview = false;
                    panelWindow._superInterruptedInOverview = false;
                    searchWidget.disableExpandAnimation();
                    overviewScope.dontAutoCancelSearch = false;
                    if (HyprlandData.isHyprland) {
                        GlobalFocusGrab.removeDismissable(panelWindow);
                    }
                } else {
                    panelWindow._superPressedInOverview = false;
                    panelWindow._superInterruptedInOverview = false;
                    if (!overviewScope.dontAutoCancelSearch) {
                        searchWidget.cancelSearch();
                    }
                    if (HyprlandData.isHyprland) {
                        GlobalFocusGrab.addDismissable(panelWindow);
                    }
                    Qt.callLater(() => {
                        searchWidget.focusSearchInput();
                        overviewBlurRegion.changed();
                    });
                }
            }
        }

        Connections {
            target: GlobalFocusGrab
            function onDismissed() {
                if (HyprlandData.isHyprland) {
                    GlobalStates.overviewOpen = false;
                }
            }
        }

        implicitWidth: columnLayout.implicitWidth
        implicitHeight: columnLayout.implicitHeight

        function setSearchingText(text) {
            searchWidget.setSearchingText(text);
            searchWidget.focusFirstItem();
        }

        Item {
            id: backdropItem
            anchors.fill: parent

            MouseArea {
                anchors.fill: parent
                enabled: GlobalStates.overviewOpen && !HyprlandData.isHyprland
                onPressed: overviewScope.closeOverviewDebounced()
            }

            Column {
                id: columnLayout
                visible: GlobalStates.overviewOpen
                anchors {
                    horizontalCenter: parent.horizontalCenter
                    top: parent.top
                }
                spacing: -8
                property real _superWheelAccum: 0

                WheelHandler {
                    acceptedModifiers: Qt.MetaModifier
                    acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                    onWheel: event => {
                        if (event.angleDelta.y === 0)
                            return;
                        if (panelWindow._superPressedInOverview) {
                            panelWindow._superInterruptedInOverview = true;
                        }
                        columnLayout._superWheelAccum += event.angleDelta.y;
                        if (columnLayout._superWheelAccum <= -120) {
                            columnLayout._superWheelAccum = 0;
                            HyprlandData.switchDesktopRelative(1);
                        } else if (columnLayout._superWheelAccum >= 120) {
                            columnLayout._superWheelAccum = 0;
                            HyprlandData.switchDesktopRelative(-1);
                        }
                        event.accepted = true;
                    }
                }

                Keys.onPressed: event => {
                    if (event.key === Qt.Key_Escape) {
                        overviewScope.closeOverviewDebounced();
                        event.accepted = true;
                        return;
                    }
                    if (event.key === Qt.Key_Super_L || event.key === Qt.Key_Super_R || event.key === Qt.Key_Meta) {
                        if (!event.isAutoRepeat) {
                            panelWindow._superPressedInOverview = true;
                            panelWindow._superInterruptedInOverview = false;
                        }
                        return;
                    }
                    if (panelWindow._superPressedInOverview) {
                        panelWindow._superInterruptedInOverview = true;
                    }
                }

                Keys.onReleased: event => {
                    if (event.key === Qt.Key_Super_L || event.key === Qt.Key_Super_R || event.key === Qt.Key_Meta) {
                        if (!event.isAutoRepeat && panelWindow._superPressedInOverview) {
                            const wasInterrupted = panelWindow._superInterruptedInOverview;
                            panelWindow._superPressedInOverview = false;
                            panelWindow._superInterruptedInOverview = false;
                            if (!wasInterrupted && !HyprlandData.isHyprland) {
                                overviewScope.closeOverviewDebounced();
                                event.accepted = true;
                            }
                        }
                    }
                }

                SearchWidget {
                    id: searchWidget
                    anchors.horizontalCenter: parent.horizontalCenter
                    Synchronizer on searchingText {
                        property alias source: panelWindow.searchingText
                    }
                }

                Loader {
                    id: overviewLoader
                    anchors.horizontalCenter: parent.horizontalCenter
                    active: GlobalStates.overviewOpen && (Config?.options.overview.enable ?? true)
                    visible: (panelWindow.searchingText == "")
                    onLoaded: Qt.callLater(() => overviewBlurRegion.changed())
                    sourceComponent: OverviewWidget {
                        screen: panelWindow.screen
                    }
                }
            }
        }
    }

    function toggleClipboard() {
        if (GlobalStates.overviewOpen && overviewScope.dontAutoCancelSearch) {
            overviewScope.closeOverviewDebounced();
            return;
        }
        overviewScope.dontAutoCancelSearch = true;
        panelWindow.setSearchingText(Config.options.search.prefix.clipboard);
        openOverview();
    }

    function toggleEmojis() {
        if (GlobalStates.overviewOpen && overviewScope.dontAutoCancelSearch) {
            overviewScope.closeOverviewDebounced();
            return;
        }
        overviewScope.dontAutoCancelSearch = true;
        panelWindow.setSearchingText(Config.options.search.prefix.emojis);
        openOverview();
    }

    IpcHandler {
        target: "overview"

        function toggle(): void {
            toggleOverview();
        }
        function close(): void {
            closeOverviewDebounced();
        }
        function open(): void {
            openOverview();
        }
    }

    IpcHandler {
        target: "overviewWorkspaces"

        function toggle(): void {
            toggleOverview();
        }
        function close(): void {
            closeOverviewDebounced();
        }
        function open(): void {
            openOverview();
        }
    }

    IpcHandler {
        target: "search"

        // Called when Super is tapped
        function toggle(): void {
            if (Config.options.launcher.superOpensAppMenu && Config.options.dock.enable && !GlobalStates.overviewOpen)
                GlobalStates.appMenuToggleRequested();
            else
                toggleOverview();
        }
        function workspacesToggle(): void {
            toggleOverview();
        }
        function close(): void {
            closeOverviewDebounced();
        }
        function open(): void {
            openOverview();
        }
        function toggleReleaseInterrupt(): void {
            GlobalStates.superReleaseMightTrigger = false;
        }
        function clipboardToggle(): void {
            overviewScope.toggleClipboard();
        }
        function emojiToggle(): void {
            overviewScope.toggleEmojis();
        }
    }

    GlobalShortcut {
        name: "searchToggle"
        description: "Toggles search on press"

        onPressed: {
            toggleOverview();
        }
    }
    GlobalShortcut {
        name: "overviewWorkspacesClose"
        description: "Closes overview on press"

        onPressed: {
            closeOverviewDebounced();
        }
    }
    GlobalShortcut {
        name: "overviewWorkspacesToggle"
        description: "Toggles overview on press"

        onPressed: {
            toggleOverview();
        }
    }
    GlobalShortcut {
        name: "searchToggleRelease"
        description: "Toggles search on release"

        onPressed: {
            GlobalStates.superReleaseMightTrigger = true;
        }

        onReleased: {
            if (!GlobalStates.superReleaseMightTrigger) {
                GlobalStates.superReleaseMightTrigger = true;
                return;
            }
            toggleOverview();
        }
    }
    GlobalShortcut {
        name: "searchToggleReleaseInterrupt"
        description: "Interrupts possibility of search being toggled on release. " + "This is necessary because GlobalShortcut.onReleased in quickshell triggers whether or not you press something else while holding the key. " + "To make sure this works consistently, use binditn = MODKEYS, catchall in an automatically triggered submap that includes everything."

        onPressed: {
            GlobalStates.superReleaseMightTrigger = false;
        }
    }
    GlobalShortcut {
        name: "overviewClipboardToggle"
        description: "Toggle clipboard query on overview widget"

        onPressed: {
            overviewScope.toggleClipboard();
        }
    }

    GlobalShortcut {
        name: "overviewEmojiToggle"
        description: "Toggle emoji query on overview widget"

        onPressed: {
            overviewScope.toggleEmojis();
        }
    }
}