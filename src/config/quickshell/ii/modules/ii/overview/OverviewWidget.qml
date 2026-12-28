pragma ComponentBehavior: Bound
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions
import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland

Item {
    id: root
    readonly property alias backgroundItem: overviewBackground
    required property var screen
    readonly property HyprlandMonitor monitor: Hyprland.monitorFor(screen)
    readonly property var toplevels: ToplevelManager.toplevels
    readonly property int effectiveActiveWorkspaceId: HyprlandData.isHyprland
        ? (monitor?.activeWorkspace?.id ?? 1)
        : (HyprlandData.activeWorkspace?.id ?? HyprlandData.kwinCurrentDesktop ?? 1)

    readonly property int workspacesShown: Config.options.overview.rows * Config.options.overview.columns
    readonly property int workspaceGroup: Math.floor((effectiveActiveWorkspaceId - 1) / workspacesShown)
    property var kwinWindows: HyprlandData.windowList ?? []

    property bool monitorIsFocused: true
    property var windows: root.kwinWindows
    property var windowByAddress: HyprlandData.windowByAddress
    property var monitorData: ({ reserved: [0, 0, 0, 0], transform: 0 })
    property real scale: Config.options.overview.scale
    property color activeBorderColor: Appearance.colors.colSecondary

    property real workspaceImplicitWidth: (monitorData?.transform % 2 === 1)
        ? (((screen?.height ?? 1080) - (monitorData?.reserved[0] ?? 0) - (monitorData?.reserved[2] ?? 0)) * root.scale)
        : (((screen?.width ?? 1920) - (monitorData?.reserved[0] ?? 0) - (monitorData?.reserved[2] ?? 0)) * root.scale)
    property real workspaceImplicitHeight: (monitorData?.transform % 2 === 1)
        ? (((screen?.width ?? 1920) - (monitorData?.reserved[1] ?? 0) - (monitorData?.reserved[3] ?? 0)) * root.scale)
        : (((screen?.height ?? 1080) - (monitorData?.reserved[1] ?? 0) - (monitorData?.reserved[3] ?? 0)) * root.scale)
    property real largeWorkspaceRadius: Appearance.rounding.large
    property real smallWorkspaceRadius: Appearance.rounding.verysmall

    property real workspaceNumberMargin: 80
    property real workspaceNumberSize: 250 * (Screen.devicePixelRatio || 1.0)
    property int workspaceZ: 0
    property int windowZ: 1
    property int windowDraggingZ: 99999
    property real workspaceSpacing: 5

    property int draggingFromWorkspace: -1
    property int draggingTargetWorkspace: -1

    implicitWidth: overviewBackground.implicitWidth + Appearance.sizes.elevationMargin * 2
    implicitHeight: overviewBackground.implicitHeight + Appearance.sizes.elevationMargin * 2

    // One entry per window and desktop it's on, as "<address>#<index of the desktop>".
    // Strings rather than objects, so that updates don't recreate (and restart the preview of) every window.
    readonly property var windowKeys: {
        const keys = [];
        for (const win of (HyprlandData.windowList ?? [])) {
            if (!win || !win.address || win.onAllDesktops) continue;
            const count = Math.max(1, win.desktops?.length ?? 1);
            for (let i = 0; i < count; i++)
                keys.push(`${win.address}#${i}`);
        }
        return keys;
    }

    function desktopOf(win, index) {
        return win?.desktops?.[index] ?? win?.workspace?.id ?? -1;
    }
    function isShown(ws) {
        return ws > 0 && Math.floor((ws - 1) / root.workspacesShown) === root.workspaceGroup;
    }
    function workspaceX(ws) {
        return (root.workspaceImplicitWidth + root.workspaceSpacing) * root.getWsColumn(ws);
    }
    function workspaceY(ws) {
        return (root.workspaceImplicitHeight + root.workspaceSpacing) * root.getWsRow(ws);
    }
    function workspaceAt(x, y) {
        const col = Math.floor(x / (root.workspaceImplicitWidth + root.workspaceSpacing));
        const row = Math.floor(y / (root.workspaceImplicitHeight + root.workspaceSpacing));
        if (col < 0 || row < 0 || col >= Config.options.overview.columns || row >= Config.options.overview.rows)
            return -1;
        return root.workspaceGroup * root.workspacesShown + root.getWsInCell(row, col);
    }
    function moveWindow(win, ws) {
        if (HyprlandData.isHyprland)
            Hyprland.dispatch(`movetoworkspacesilent ${ws}, address:${win.address}`);
        else
            Quickshell.execDetached(["qdbus6", "org.kde.qs", "/bridge", "org.kde.qs.bridge.moveToDesktop", String(win.address), String(ws)]);
    }

    Component.onCompleted: { // Get up to date positions and stacking order
        if (!HyprlandData.isHyprland)
            Quickshell.execDetached(["qdbus6", "org.kde.qs", "/bridge", "org.kde.qs.bridge.refreshWindows"]);
    }

    function getWsRow(ws) {
        // 1-indexed workspace, 0-indexed row
        var normalRow = Math.floor((ws - 1) / Config.options.overview.columns) % Config.options.overview.rows;
        return (Config.options.overview.orderBottomUp ? Config.options.overview.rows - normalRow - 1 : normalRow);
    }
    function getWsColumn(ws) {
        // 1-indexed workspace, 0-indexed column
        var normalCol = (ws - 1) % Config.options.overview.columns;
        return (Config.options.overview.orderRightLeft ? Config.options.overview.columns - normalCol - 1 : normalCol);
    }
    function getWsInCell(ri, ci) {
        // 1-indexed workspace, 0-indexed row and column index
        return (Config.options.overview.orderBottomUp ? Config.options.overview.rows - ri - 1 : ri) * Config.options.overview.columns + (Config.options.overview.orderRightLeft ? Config.options.overview.columns - ci - 1 : ci) + 1
    }

    StyledRectangularShadow {
        target: overviewBackground
    }
    Rectangle { // Background
        id: overviewBackground
        property real padding: 10
        property real _wheelAccum: 0
        anchors.fill: parent
        anchors.margins: Appearance.sizes.elevationMargin

        implicitWidth: workspaceColumnLayout.implicitWidth + padding * 2
        implicitHeight: workspaceColumnLayout.implicitHeight + padding * 2
        radius: root.largeWorkspaceRadius + padding
        color: Appearance.colors.colBackgroundSurfaceContainer

        WheelHandler {
            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
            onWheel: event => {
                if (event.angleDelta.y === 0)
                    return;
                overviewBackground._wheelAccum += event.angleDelta.y;
                if (overviewBackground._wheelAccum <= -120) {
                    overviewBackground._wheelAccum = 0;
                    HyprlandData.switchDesktopRelative(1);
                } else if (overviewBackground._wheelAccum >= 120) {
                    overviewBackground._wheelAccum = 0;
                    HyprlandData.switchDesktopRelative(-1);
                }
                event.accepted = true;
            }
        }

        Column { // Workspaces
            id: workspaceColumnLayout

            z: root.workspaceZ
            anchors.centerIn: parent
            spacing: workspaceSpacing

            Repeater {
                model: Config.options.overview.rows
                delegate: Row {
                    id: row
                    required property int index
                    spacing: workspaceSpacing

                    Repeater { // Workspace repeater
                        model: Config.options.overview.columns
                        Rectangle { // Workspace
                            id: workspace
                            required property int index
                            property int colIndex: index
                            property int workspaceValue: root.workspaceGroup * root.workspacesShown + getWsInCell(row.index, colIndex)
                            property color defaultWorkspaceColor: Appearance.colors.colSurfaceContainerLow
                            property color hoveredWorkspaceColor: ColorUtils.mix(defaultWorkspaceColor, Appearance.colors.colLayer1Hover, 0.1)
                            property color hoveredBorderColor: Appearance.colors.colLayer2Hover
                            property bool hoveredWhileDragging: root.draggingTargetWorkspace === workspaceValue && root.draggingFromWorkspace !== workspaceValue

                            implicitWidth: root.workspaceImplicitWidth
                            implicitHeight: root.workspaceImplicitHeight
                            color: hoveredWhileDragging ? hoveredWorkspaceColor : defaultWorkspaceColor
                            property bool workspaceAtLeft: colIndex === 0
                            property bool workspaceAtRight: colIndex === Config.options.overview.columns - 1
                            property bool workspaceAtTop: row.index === 0
                            property bool workspaceAtBottom: row.index === Config.options.overview.rows - 1
                            topLeftRadius: (workspaceAtLeft && workspaceAtTop) ? root.largeWorkspaceRadius : root.smallWorkspaceRadius
                            topRightRadius: (workspaceAtRight && workspaceAtTop) ? root.largeWorkspaceRadius : root.smallWorkspaceRadius
                            bottomLeftRadius: (workspaceAtLeft && workspaceAtBottom) ? root.largeWorkspaceRadius : root.smallWorkspaceRadius
                            bottomRightRadius: (workspaceAtRight && workspaceAtBottom) ? root.largeWorkspaceRadius : root.smallWorkspaceRadius
                            border.width: 2
                            border.color: hoveredWhileDragging ? hoveredBorderColor : "transparent"

                            StyledText {
                                anchors.centerIn: parent
                                text: workspace.workspaceValue
                                font {
                                    pixelSize: root.workspaceNumberSize * root.scale
                                    weight: Font.DemiBold
                                    family: Appearance.font.family.expressive
                                }
                                color: ColorUtils.transparentize(Appearance.colors.colOnLayer1, 0.8)
                                horizontalAlignment: Text.AlignHCenter
                                verticalAlignment: Text.AlignVCenter
                            }

                            MouseArea {
                                id: workspaceArea
                                anchors.fill: parent
                                acceptedButtons: Qt.LeftButton
                                onPressed: {
                                    if (root.draggingTargetWorkspace === -1) {
                                        GlobalStates.overviewOpen = false;
                                        HyprlandData.setDesktop(workspace.workspaceValue);
                                    }
                                }
                            }

                        }
                    }
                }
            }
        }

        Item { // Windows & focused workspace indicator
            id: windowSpace
            anchors.centerIn: parent
            implicitWidth: workspaceColumnLayout.implicitWidth
            implicitHeight: workspaceColumnLayout.implicitHeight

            Repeater {
                model: ScriptModel {
                    values: root.windowKeys
                }
                delegate: OverviewWindow {
                    id: window
                    required property string modelData
                    readonly property string address: modelData.slice(0, modelData.lastIndexOf("#"))
                    readonly property int desktopIndex: Number(modelData.slice(modelData.lastIndexOf("#") + 1))
                    readonly property int realDesktop: root.desktopOf(windowData, desktopIndex)
                    property int droppedOnDesktop: -1 // Where it was just dropped, until the window has really moved
                    readonly property int desktop: droppedOnDesktop > 0 ? droppedOnDesktop : realDesktop

                    // Position on its own screen, scaled to the workspace
                    readonly property var windowScreen: Quickshell.screens.find(s => s.name === windowData?.output) ?? root.screen
                    readonly property real scaleX: root.workspaceImplicitWidth / (windowScreen?.width ?? 1920)
                    readonly property real scaleY: root.workspaceImplicitHeight / (windowScreen?.height ?? 1080)
                    readonly property var pos: windowData?.at ?? [windowScreen?.x ?? 0, windowScreen?.y ?? 0]
                    readonly property var dimensions: windowData?.size ?? [(windowScreen?.width ?? 1920) / 2, (windowScreen?.height ?? 1080) / 2]
                    readonly property int minimizedIndex: !compact ? 0 : root.windowKeys.filter(key => {
                        const other = root.windowByAddress[key.slice(0, key.lastIndexOf("#"))];
                        return other?.minimized && root.desktopOf(other, Number(key.slice(key.lastIndexOf("#") + 1))) === window.realDesktop;
                    }).indexOf(modelData)
                    readonly property real restX: root.workspaceX(desktop) + (compact ? 8 + minimizedIndex * (width + 4)
                        : Math.max(0, Math.min(root.workspaceImplicitWidth - width, (pos[0] - (windowScreen?.x ?? 0)) * scaleX)))
                    readonly property real restY: root.workspaceY(desktop) + (compact ? root.workspaceImplicitHeight - height - 8
                        : Math.max(0, Math.min(root.workspaceImplicitHeight - height, (pos[1] - (windowScreen?.y ?? 0)) * scaleY)))
                    property bool dragging: false
                    property point dragOffset: Qt.point(0, 0)

                    windowData: root.windowByAddress[address]
                    visible: Boolean(windowData) && root.isShown(desktop)
                    compact: windowData?.minimized ?? false // Minimized windows sit at the bottom of their workspace
                    centerIcon: Config.options.overview.centerIcons
                    hovered: dragArea.containsMouse
                    pressed: dragArea.pressed
                    radius: compact ? Appearance.rounding.verysmall : Math.max(5, Appearance.rounding.windowRounding * root.scale * 1.5)
                    // Follow the grid's outer corners when sitting in one
                    readonly property bool atLeft: root.getWsColumn(desktop) === 0
                    readonly property bool atRight: root.getWsColumn(desktop) === Config.options.overview.columns - 1
                    readonly property bool atTop: root.getWsRow(desktop) === 0
                    readonly property bool atBottom: root.getWsRow(desktop) === Config.options.overview.rows - 1
                    readonly property real leftGap: restX - root.workspaceX(desktop)
                    readonly property real topGap: restY - root.workspaceY(desktop)
                    readonly property real rightGap: root.workspaceImplicitWidth - leftGap - width
                    readonly property real bottomGap: root.workspaceImplicitHeight - topGap - height
                    function cornerRadius(inCorner, gapX, gapY) {
                        return inCorner && !compact && !dragging ? Math.max(radius, root.largeWorkspaceRadius - Math.max(gapX, gapY)) : radius;
                    }
                    topLeftRadius: cornerRadius(atLeft && atTop, leftGap, topGap)
                    topRightRadius: cornerRadius(atRight && atTop, rightGap, topGap)
                    bottomLeftRadius: cornerRadius(atLeft && atBottom, leftGap, bottomGap)
                    bottomRightRadius: cornerRadius(atRight && atBottom, rightGap, bottomGap)
                    width: compact ? 32 : Math.min(root.workspaceImplicitWidth, dimensions[0] * scaleX)
                    height: compact ? 32 : Math.min(root.workspaceImplicitHeight, dimensions[1] * scaleY)
                    x: restX + dragOffset.x
                    y: restY + dragOffset.y
                    z: dragging ? root.windowDraggingZ : (compact ? 5000 : root.windowZ + Math.max(0, windowData?.stackIndex ?? 0))
                    opacity: dragging ? 0.85 : 1

                    Behavior on x {
                        enabled: !window.dragging
                        animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
                    }
                    Behavior on y {
                        enabled: !window.dragging
                        animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
                    }

                    onRealDesktopChanged: droppedOnDesktop = -1
                    Timer { // In case the window couldn't be moved
                        running: window.droppedOnDesktop > 0
                        interval: 2000
                        onTriggered: window.droppedOnDesktop = -1
                    }

                    MouseArea {
                        id: dragArea
                        property point pressPoint: Qt.point(0, 0)
                        anchors.fill: parent
                        hoverEnabled: true
                        preventStealing: true
                        acceptedButtons: Qt.LeftButton | Qt.MiddleButton
                        cursorShape: window.dragging ? Qt.ClosedHandCursor : Qt.PointingHandCursor

                        function endDrag() {
                            window.dragging = false;
                            window.dragOffset = Qt.point(0, 0);
                            root.draggingFromWorkspace = -1;
                            root.draggingTargetWorkspace = -1;
                        }

                        onPressed: mouse => pressPoint = mapToItem(windowSpace, mouse.x, mouse.y)
                        onPositionChanged: mouse => {
                            if (!(pressedButtons & Qt.LeftButton)) return;
                            const point = mapToItem(windowSpace, mouse.x, mouse.y);
                            const dx = point.x - pressPoint.x;
                            const dy = point.y - pressPoint.y;
                            if (!window.dragging) {
                                if (Math.hypot(dx, dy) < 8) return;
                                window.dragging = true;
                                root.draggingFromWorkspace = window.realDesktop;
                            }
                            window.dragOffset = Qt.point(dx, dy);
                            root.draggingTargetWorkspace = root.workspaceAt(point.x, point.y);
                        }
                        onCanceled: endDrag()
                        onReleased: mouse => {
                            if (window.dragging) {
                                const target = root.draggingTargetWorkspace;
                                if (target > 0 && target !== window.realDesktop) {
                                    window.droppedOnDesktop = target;
                                    root.moveWindow(window.windowData, target);
                                }
                                endDrag();
                            } else if (!containsMouse) {
                                return;
                            } else if (mouse.button === Qt.MiddleButton) {
                                if (HyprlandData.isHyprland)
                                    Hyprland.dispatch(`closewindow address:${window.address}`);
                                else
                                    Quickshell.execDetached(["qdbus6", "org.kde.qs", "/bridge", "org.kde.qs.bridge.closeWindow", window.address]);
                            } else {
                                GlobalStates.overviewOpen = false;
                                if (HyprlandData.isHyprland)
                                    Hyprland.dispatch(`focuswindow address:${window.address}`);
                                else
                                    Quickshell.execDetached(["qdbus6", "org.kde.qs", "/bridge", "org.kde.qs.bridge.activateWindow", window.address]);
                            }
                        }
                    }

                    StyledToolTip {
                        extraVisibleCondition: false
                        alternativeVisibleCondition: dragArea.containsMouse && !dragArea.pressed
                        text: window.windowData?.title ?? ""
                    }
                }
            }

            Rectangle { // Focused workspace indicator
                id: focusedWorkspaceIndicator
                property int rowIndex: getWsRow(root.effectiveActiveWorkspaceId)
                property int colIndex: getWsColumn(root.effectiveActiveWorkspaceId)
                x: (root.workspaceImplicitWidth + workspaceSpacing) * colIndex
                y: (root.workspaceImplicitHeight + workspaceSpacing) * rowIndex
                z: 9000 // Above windows
                width: root.workspaceImplicitWidth
                height: root.workspaceImplicitHeight
                color: "transparent"
                property bool workspaceAtLeft: colIndex === 0
                property bool workspaceAtRight: colIndex === Config.options.overview.columns - 1
                property bool workspaceAtTop: rowIndex === 0
                property bool workspaceAtBottom: rowIndex === Config.options.overview.rows - 1
                topLeftRadius: (workspaceAtLeft && workspaceAtTop) ? root.largeWorkspaceRadius : root.smallWorkspaceRadius
                topRightRadius: (workspaceAtRight && workspaceAtTop) ? root.largeWorkspaceRadius : root.smallWorkspaceRadius
                bottomLeftRadius: (workspaceAtLeft && workspaceAtBottom) ? root.largeWorkspaceRadius : root.smallWorkspaceRadius
                bottomRightRadius: (workspaceAtRight && workspaceAtBottom) ? root.largeWorkspaceRadius : root.smallWorkspaceRadius
                border.width: 2
                border.color: root.activeBorderColor
                Behavior on x {
                    animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
                }
                Behavior on y {
                    animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
                }
                Behavior on topLeftRadius {
                    animation: Appearance.animation.elementMoveEnter.numberAnimation.createObject(this)
                }
                Behavior on topRightRadius {
                    animation: Appearance.animation.elementMoveEnter.numberAnimation.createObject(this)
                }
                Behavior on bottomLeftRadius {
                    animation: Appearance.animation.elementMoveEnter.numberAnimation.createObject(this)
                }
                Behavior on bottomRightRadius {
                    animation: Appearance.animation.elementMoveEnter.numberAnimation.createObject(this)
                }
            }
        }
    }
}