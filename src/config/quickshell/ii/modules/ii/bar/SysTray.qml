import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Wayland
import Quickshell.Services.SystemTray
import qs.services
import qs.modules.common
import qs.modules.common.widgets

Item {
    id: root
    implicitWidth: gridLayout.implicitWidth
    implicitHeight: gridLayout.implicitHeight
    property bool vertical: false
    property real contentScale: 1
    property bool invertSide: false
    property bool trayOverflowOpen: false
    property bool showSeparator: true
    property bool showOverflowMenu: true
    property var activeMenu: null
    readonly property bool isHyprland: Boolean(Quickshell.env("HYPRLAND_INSTANCE_SIGNATURE"))

    property list<var> pinnedItems: TrayService.pinnedItems
    property list<var> unpinnedItems: TrayService.unpinnedItems
    onUnpinnedItemsChanged: {
        if (unpinnedItems.length == 0) root.closeOverflowMenu();
    }

    function grabFocus() {
        if (root.isHyprland) {
            focusGrab.active = true;
        }
    }

    function setExtraWindowAndGrabFocus(window) {
        if (root.activeMenu && root.activeMenu !== window) {
            if (typeof root.activeMenu.close === "function")
                root.activeMenu.close();
            root.activeMenu = null;
        }
        root.activeMenu = window;
        root.grabFocus();
    }

    function releaseFocus(closedWindow) {
        if (!closedWindow || root.activeMenu === closedWindow) {
            root.activeMenu = null;
        }
        if (root.isHyprland && !root.trayOverflowOpen && !root.activeMenu) {
            focusGrab.active = false;
        }
    }

    function closeOverflowMenu() {
        root.trayOverflowOpen = false;
        if (root.isHyprland && !root.activeMenu) {
            focusGrab.active = false;
        }
    }

    function dismissAll() {
        root.trayOverflowOpen = false;
        if (root.activeMenu) {
            const m = root.activeMenu;
            root.activeMenu = null;
            if (typeof m.close === "function")
                m.close();
        }
        if (root.isHyprland) {
            focusGrab.active = false;
        }
    }

    onTrayOverflowOpenChanged: {
        if (root.trayOverflowOpen) {
            root.grabFocus();
        } else if (root.isHyprland && !root.activeMenu) {
            focusGrab.active = false;
        }
    }

    HyprlandFocusGrab {
        id: focusGrab
        active: false
        windows: {
            const list = [];
            if (overflowPopup.item) list.push(overflowPopup.item);
            if (root.activeMenu) list.push(root.activeMenu);
            return list;
        }
        onCleared: {
            if (!root.isHyprland) return;
            root.dismissAll();
        }
    }

    // KWin / non-Hyprland click-outside & Escape dismiss backdrop.
    // WlrLayer.Top keeps it below StyledPopup (WlrLayer.Overlay) and PopupWindow menus.
    LazyLoader {
        id: dismissBackdrop
        active: !root.isHyprland && (root.trayOverflowOpen || root.activeMenu !== null)
        component: PanelWindow {
            screen: root.QsWindow?.window?.screen ?? null
            color: "transparent"
            exclusionMode: ExclusionMode.Ignore
            exclusiveZone: 0
            WlrLayershell.namespace: "quickshell:tray-dismiss"
            WlrLayershell.layer: WlrLayer.Top
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.OnDemand
            anchors {
                top: true
                bottom: true
                left: true
                right: true
            }

            Item {
                anchors.fill: parent
                focus: true
                Keys.onEscapePressed: root.dismissAll()

                MouseArea {
                    anchors.fill: parent
                    acceptedButtons: Qt.AllButtons
                    onPressed: root.dismissAll()
                }
            }
        }
    }

    GridLayout {
        id: gridLayout
        columns: root.vertical ? 1 : -1
        anchors.fill: parent
        rowSpacing: 8 * root.contentScale
        columnSpacing: 15

        RippleButton {
            id: trayOverflowButton
            visible: root.showOverflowMenu && root.unpinnedItems.length > 0
            toggled: root.trayOverflowOpen
            property bool containsMouse: hovered

            downAction: () => root.trayOverflowOpen = !root.trayOverflowOpen

            Layout.fillHeight: !root.vertical
            Layout.fillWidth: root.vertical
            background.implicitWidth: 24 * root.contentScale
            background.implicitHeight: 24 * root.contentScale
            background.anchors.centerIn: this
            colBackgroundToggled: Appearance.colors.colSecondaryContainer
            colBackgroundToggledHover: Appearance.colors.colSecondaryContainerHover
            colRippleToggled: Appearance.colors.colSecondaryContainerActive

            contentItem: MaterialSymbol {
                anchors.centerIn: parent
                iconSize: Math.round(Appearance.font.pixelSize.larger * root.contentScale)
                text: "expand_more"
                horizontalAlignment: Text.AlignHCenter
                color: root.trayOverflowOpen ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnLayer2
                rotation: (root.trayOverflowOpen ? 180 : 0) - (90 * root.vertical) + (180 * root.invertSide)
                Behavior on rotation {
                    animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
                }
            }

            StyledPopup {
                id: overflowPopup
                hoverTarget: trayOverflowButton
                active: root.trayOverflowOpen && root.unpinnedItems.length > 0

                GridLayout {
                    id: trayOverflowLayout
                    anchors.centerIn: parent
                    columns: Math.ceil(Math.sqrt(root.unpinnedItems.length))
                    columnSpacing: 10
                    rowSpacing: 10

                    Repeater {
                        model: root.unpinnedItems

                        delegate: SysTrayItem {
                            required property SystemTrayItem modelData
                            item: modelData
                            Layout.fillHeight: !root.vertical
                            Layout.fillWidth: root.vertical
                            onMenuClosed: (qsWindow) => root.releaseFocus(qsWindow);
                            onMenuOpened: (qsWindow) => root.setExtraWindowAndGrabFocus(qsWindow);
                        }
                    }
                }
            }
        }

        Repeater {
            model: ScriptModel {
                values: root.pinnedItems
            }

            delegate: SysTrayItem {
                required property SystemTrayItem modelData
                item: modelData
                contentScale: root.contentScale
                Layout.fillHeight: !root.vertical
                Layout.fillWidth: root.vertical
                onMenuClosed: (qsWindow) => root.releaseFocus(qsWindow);
                onMenuOpened: (qsWindow) => root.setExtraWindowAndGrabFocus(qsWindow);
            }
        }

        StyledText {
            Layout.alignment: Qt.AlignVCenter | Qt.AlignHCenter
            font.pixelSize: Math.round(Appearance.font.pixelSize.larger * root.contentScale)
            color: Appearance.colors.colSubtext
            text: "•"
            visible: root.showSeparator && SystemTray.items.values.length > 0
        }
    }
}