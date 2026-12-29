import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import QtQuick
import QtQuick.Controls
import QtQuick.Effects
import QtQuick.Layouts
import Quickshell.Io
import Quickshell
import Quickshell.Widgets
import Quickshell.Wayland
import Quickshell.Hyprland

Scope { // Scope
    id: root
    property bool pinned: Config.options?.dock.pinnedOnStartup ?? false

    // There is one app menu per screen. When toggled from the keyboard, close
    // whichever is open, or else open the one on the screen in use.
    property int openAppMenus: 0
    property bool openOnActiveOutputPending: false
    signal closeAppMenus()
    signal openAppMenuOn(string screenName)

    function hideAppMenus() {
        root.openOnActiveOutputPending = false;
        root.closeAppMenus();
    }

    function showAppMenuOn(screenName) {
        if (!screenName || GlobalStates.screenLocked)
            return;
        // Only one search surface should own input, including on other screens.
        root.hideAppMenus();
        GlobalStates.overviewOpen = false;
        root.openAppMenuOn(screenName);
    }

    function toggleAppMenu() {
        if (root.openAppMenus > 0 || root.openOnActiveOutputPending) {
            root.hideAppMenus();
        } else if (GlobalStates.screenLocked) {
            return;
        } else if (HyprlandData.isHyprland) {
            root.showAppMenuOn(Hyprland.focusedMonitor?.name ?? "");
        } else {
            root.openOnActiveOutputPending = true;
            if (!activeOutputProc.running)
                activeOutputProc.running = true;
        }
    }

    Process {
        id: activeOutputProc
        command: ["qdbus6", "org.kde.KWin", "/KWin", "org.kde.KWin.activeOutputName"]
        stdout: StdioCollector {
            onStreamFinished: {
                if (!root.openOnActiveOutputPending)
                    return;
                root.openOnActiveOutputPending = false;
                const name = this.text.trim();
                const known = Quickshell.screens.some(s => s.name === name);
                root.showAppMenuOn(known ? name : (Quickshell.screens[0]?.name ?? ""));
            }
        }
    }

    Connections {
        target: GlobalStates
        function onAppMenuToggleRequested() {
            root.toggleAppMenu();
        }
        function onOverviewOpenChanged() {
            if (GlobalStates.overviewOpen)
                root.hideAppMenus();
        }
        function onScreenLockedChanged() {
            if (GlobalStates.screenLocked)
                root.hideAppMenus();
        }
    }

    IpcHandler {
        target: "appMenu"

        function toggle(): void {
            root.toggleAppMenu();
        }
        function close(): void {
            root.hideAppMenus();
        }
    }

    Variants {
        // For each monitor
        model: Quickshell.screens

        Scope {
            id: monitorScope
            required property var modelData

            DockAppMenu {
                id: appMenu
                screen: monitorScope.modelData
                dockHeight: dockRoot.implicitHeight
                onOpenChanged: root.openAppMenus += open ? 1 : -1
                Component.onDestruction: {
                    if (open)
                        root.openAppMenus--;
                }
            }

            Connections {
                target: root
                function onCloseAppMenus() {
                    appMenu.close();
                }
                function onOpenAppMenuOn(screenName) {
                    if (screenName === monitorScope.modelData.name && !GlobalStates.screenLocked) {
                        dockApps.dismissPreview();
                        appMenu.show();
                    }
                }
            }

            PanelWindow {
                id: dockRoot
                screen: monitorScope.modelData
                visible: !GlobalStates.screenLocked

                property bool minimizePeeking: false

                Timer {
                    id: minimizePeekTimer
                    interval: 750
                    repeat: false
                    onTriggered: dockRoot.minimizePeeking = false
                }

                function triggerMinimizePeek() {
                    dockRoot.minimizePeeking = true;
                    minimizePeekTimer.restart();
                }

                property bool hasActiveWindow: {
                    if (TaskbarApps.kwinBridgeActive)
                        return Boolean(TaskbarApps.hasActiveWindow);
                    return Boolean(TaskbarApps.hasActiveWindow || ToplevelManager.activeToplevel?.activated);
                }

                property bool reveal: root.pinned
                    || appMenu.open
                    || GlobalStates.overviewOpen
                    || dockRoot.minimizePeeking
                    || (Config.options?.dock.hoverToReveal && dockMouseArea.containsMouse)
                    || dockApps.requestDockShow
                    || !dockRoot.hasActiveWindow

                anchors {
                    bottom: true
                    left: true
                    right: true
                }

                // Stay at the very edge, where the cursor triggers the dock
                margins.bottom: root.pinned ? 0 : -GlobalStates.windowGapOn(dockRoot.screen)
                exclusiveZone: root.pinned ? implicitHeight - (Appearance.sizes.hyprlandGapsOut) - (Appearance.sizes.elevationMargin - Appearance.sizes.hyprlandGapsOut) : 0

                implicitWidth: dockBackground.implicitWidth
                WlrLayershell.namespace: "quickshell:dock"
                color: "transparent"

                implicitHeight: (Config.options?.dock.height ?? 70) + Appearance.sizes.elevationMargin + Appearance.sizes.hyprlandGapsOut

                mask: Region {
                    item: dockMouseArea
                }

                BackgroundEffect.blurRegion: Region {
                    item: (Config.options.appearance.transparency.enable && dockRoot.reveal) ? dockVisualBackground : null
                    radius: dockVisualBackground.radius
                }

                MouseArea {
                    id: dockMouseArea
                    height: parent.height
                    anchors {
                        top: parent.top
                        topMargin: dockRoot.reveal ? 0 : Config.options?.dock.hoverToReveal ? (dockRoot.implicitHeight - Config.options.dock.hoverRegionHeight) : (dockRoot.implicitHeight + 1)
                        horizontalCenter: parent.horizontalCenter
                    }
                    implicitWidth: dockHoverRegion.implicitWidth + Appearance.sizes.elevationMargin * 2
                    hoverEnabled: true

                    Behavior on anchors.topMargin {
                        NumberAnimation {
                            duration: dockRoot.reveal ? 280 : 220
                            easing.type: Easing.BezierSpline
                            easing.bezierCurve: dockRoot.reveal
                                ? Appearance.animationCurves.emphasizedDecel
                                : Appearance.animationCurves.emphasizedAccel
                        }
                    }

                    Item {
                        id: dockHoverRegion
                        anchors.fill: parent
                        implicitWidth: dockBackground.implicitWidth

                        Item { // Wrapper for the dock background
                            id: dockBackground
                            anchors {
                                top: parent.top
                                bottom: parent.bottom
                                horizontalCenter: parent.horizontalCenter
                            }

                            implicitWidth: dockRow.implicitWidth + 5 * 2
                            height: parent.height - Appearance.sizes.elevationMargin - Appearance.sizes.hyprlandGapsOut
                            scale: dockRoot.reveal ? 1.0 : 0.985
                            opacity: dockRoot.reveal ? 1.0 : 0.92
                            transformOrigin: Item.Bottom

                            Behavior on scale {
                                NumberAnimation {
                                    duration: 240
                                    easing.type: Easing.OutCubic
                                }
                            }
                            Behavior on opacity {
                                NumberAnimation {
                                    duration: 200
                                    easing.type: Easing.OutCubic
                                }
                            }

                            StyledRectangularShadow {
                                target: dockVisualBackground
                            }
                            Rectangle { // The real rectangle that is visible
                                id: dockVisualBackground
                                property real margin: Appearance.sizes.elevationMargin
                                anchors.fill: parent
                                anchors.topMargin: Appearance.sizes.elevationMargin
                                anchors.bottomMargin: Appearance.sizes.hyprlandGapsOut
                                color: Appearance.colors.colLayer0
                                border.width: 1
                                border.color: Appearance.colors.colLayer0Border
                                radius: Appearance.rounding.large
                            }

                            RowLayout {
                                id: dockRow
                                anchors.top: parent.top
                                anchors.bottom: parent.bottom
                                anchors.horizontalCenter: parent.horizontalCenter
                                spacing: 3
                                property real padding: 5

                                DockApps {
                                    id: dockApps
                                    dockWindow: dockRoot
                                    dockSlideContainer: dockMouseArea
                                    buttonPadding: dockRow.padding
                                    onWindowMinimized: dockRoot.triggerMinimizePeek()
                                }
                                DockSeparator {}
                                DockButton {
                                    id: appMenuButton
                                    Layout.fillHeight: true
                                    toggled: appMenu.open
                                    onClicked: {
                                        if (appMenu.open)
                                            root.hideAppMenus();
                                        else
                                            root.showAppMenuOn(monitorScope.modelData.name);
                                    }
                                    topInset: Appearance.sizes.hyprlandGapsOut + dockRow.padding
                                    bottomInset: Appearance.sizes.hyprlandGapsOut + dockRow.padding
                                    contentItem: MaterialSymbol {
                                        anchors.fill: parent
                                        horizontalAlignment: Text.AlignHCenter
                                        font.pixelSize: parent.width / 2
                                        text: appMenu.open ? "close" : "apps"
                                        color: appMenu.open
                                            ? Appearance.colors.colOnPrimaryContainer
                                            : Appearance.colors.colOnLayer0
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}