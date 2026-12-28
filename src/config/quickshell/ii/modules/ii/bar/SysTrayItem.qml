pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Services.SystemTray
import Quickshell.Widgets
import Qt5Compat.GraphicalEffects
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions

MouseArea {
    id: root
    required property SystemTrayItem item
    property bool targetMenuOpen: false
    property real contentScale: 1

    signal menuOpened(qsWindow: var)
    signal menuClosed(qsWindow: var)

    function toggleMenu() {
        if (menu.active && menu.item && typeof menu.item.close === "function") {
            menu.item.close();
            return;
        }
        if (root.item.hasMenu && !root.item.menu) {
            const win = root.QsWindow?.window;
            if (win) {
                const pos = root.QsWindow.mapFromItem(root, Math.round(root.width / 2), Math.round(root.height));
                root.item.display(win, Math.round(pos.x), Math.round(pos.y));
            }
            return;
        }
        menu.open();
    }

    hoverEnabled: true
    acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
    implicitWidth: 20 * contentScale
    implicitHeight: 20 * contentScale
    onPressed: (event) => {
        switch (event.button) {
        case Qt.LeftButton:
            if (root.item.onlyMenu) {
                root.toggleMenu();
            } else {
                root.item.activate();
            }
            break;
        case Qt.RightButton:
            root.toggleMenu();
            break;
        case Qt.MiddleButton:
            root.item.secondaryActivate();
            break;
        }
        event.accepted = true;
    }
    onEntered: {
        tooltip.text = TrayService.getTooltipForItem(root.item);
    }

    Loader {
        id: menu
        function open() {
            menu.active = true;
        }
        active: false
        sourceComponent: SysTrayMenu {
            id: trayMenu
            trayItemMenuHandle: root.item.menu ?? null
            trayItemId: root.item.id
            anchorScreen: root.QsWindow?.window?.screen ?? null

            function updatePopupPosition() {
                const win = root.QsWindow?.window;
                if (!win)
                    return;
                const scr = win.screen;
                const scrW = scr?.width ?? 1920;
                const scrH = scr?.height ?? 1080;
                const winW = win.width || win.implicitWidth || 0;
                const winH = win.height || win.implicitHeight || 0;
                const winX = win.anchors?.left
                    ? (win.margins?.left ?? 0)
                    : (win.anchors?.right ? (scrW - winW - (win.margins?.right ?? 0)) : 0);
                const winY = win.anchors?.top
                    ? (win.margins?.top ?? 0)
                    : (win.anchors?.bottom ? (scrH - winH - (win.margins?.bottom ?? 0)) : 0);
                const pos = root.QsWindow.mapFromItem(root, 0, 0);
                const itemX = winX + pos.x;
                const itemY = winY + pos.y;
                const menuW = trayMenu.implicitWidth;
                const menuH = trayMenu.implicitHeight;
                const margin = 4;

                let targetX, targetY;
                if (Config.options.bar.vertical) {
                    targetX = Config.barAtBottom(scr) ? (itemX - menuW) : (itemX + root.width);
                    targetY = itemY + (root.height - menuH) / 2;
                } else {
                    targetX = itemX + (root.width - menuW) / 2;
                    targetY = Config.barAtBottom(scr) ? (itemY - menuH) : (itemY + root.height);
                }

                trayMenu.menuX = Math.max(margin, Math.min(scrW - menuW - margin, targetX));
                trayMenu.menuY = Math.max(margin, Math.min(scrH - menuH - margin, targetY));
            }

            Component.onCompleted: {
                trayMenu.updatePopupPosition();
                trayMenu.open();
            }
            onImplicitWidthChanged: {
                if (visible) trayMenu.updatePopupPosition();
            }
            onImplicitHeightChanged: {
                if (visible) trayMenu.updatePopupPosition();
            }
            onMenuOpened: (window) => root.menuOpened(window);
            onMenuClosed: {
                root.menuClosed(trayMenu);
                menu.active = false;
            }
        }
    }

    IconImage {
        id: trayIcon
        visible: !Config.options.tray.monochromeIcons
        source: root.item.icon
        anchors.centerIn: parent
        width: parent.width
        height: parent.height
    }

    Loader {
        active: Config.options.tray.monochromeIcons
        anchors.fill: trayIcon
        sourceComponent: Item {
            Desaturate {
                id: desaturatedIcon
                visible: false // There's already color overlay
                anchors.fill: parent
                source: trayIcon
                desaturation: 0.8 // 1.0 means fully grayscale
            }
            ColorOverlay {
                anchors.fill: desaturatedIcon
                source: desaturatedIcon
                color: ColorUtils.transparentize(Appearance.colors.colOnLayer0, 0.9)
            }
        }
    }

    PopupToolTip {
        id: tooltip
        extraVisibleCondition: root.containsMouse && !menu.active
        alternativeVisibleCondition: extraVisibleCondition
        anchorEdges: (!Config.barAtBottom(root.QsWindow?.window?.screen) && !Config.options.bar.vertical) ? Edges.Bottom : Edges.Top
    }
}