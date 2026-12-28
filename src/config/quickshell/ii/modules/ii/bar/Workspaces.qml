import qs
import qs.services
import qs.modules.common
import qs.modules.common.models
import qs.modules.common.widgets
import qs.modules.common.functions
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Widgets
import Qt5Compat.GraphicalEffects

Item {
    id: root
    property bool vertical: Config.options.bar.vertical
    property bool borderless: Config.options.bar.borderless
    readonly property HyprlandMonitor monitor: Hyprland.monitorFor(root.QsWindow.window?.screen)
    readonly property Toplevel activeWindow: ToplevelManager.activeToplevel
    readonly property int effectiveActiveWorkspaceId: Math.max(
        1,
        HyprlandData.isHyprland
            ? (monitor?.activeWorkspace?.id ?? 1)
            : (HyprlandData.activeWorkspace?.id ?? HyprlandData.kwinCurrentDesktop ?? 1)
    )

    readonly property int workspacesShown: Math.max(1, Config.options.bar.workspaces.shown)
    readonly property int workspaceGroup: Math.floor((effectiveActiveWorkspaceId - 1) / root.workspacesShown)
    property list<bool> workspaceOccupied: []
    property int widgetPadding: 4
    property real contentScale: 1
    property real workspaceButtonWidth: 26 * contentScale
    property real activeWorkspaceMargin: 2
    property real activeWorkspaceSize: workspaceButtonWidth - activeWorkspaceMargin * 2
    property real workspaceIconSize: workspaceButtonWidth * 0.69
    property real workspaceIconSizeShrinked: workspaceButtonWidth * 0.55
    property real workspaceIconOpacityShrinked: 1
    property real workspaceIconMarginShrinked: -4
    property int workspaceIndexInGroup: Math.max(
        0,
        Math.min(root.workspacesShown - 1, (effectiveActiveWorkspaceId - 1) % root.workspacesShown)
    )
    property int hoveredIndex: -1
    property real _wheelAccum: 0

    property bool showNumbers: false
    Timer {
        id: showNumbersTimer
        interval: (Config?.options.bar.autoHide.showWhenPressingSuper.delay ?? 100)
        repeat: false
        onTriggered: {
            root.showNumbers = true;
        }
    }
    Connections {
        target: GlobalStates
        function onSuperDownChanged() {
            if (!Config?.options.bar.autoHide.showWhenPressingSuper.enable)
                return;
            if (GlobalStates.superDown)
                showNumbersTimer.restart();
            else {
                showNumbersTimer.stop();
                root.showNumbers = false;
            }
        }
        function onSuperReleaseMightTriggerChanged() {
            if (!GlobalStates.superReleaseMightTrigger)
                showNumbersTimer.stop();
        }
    }

    // Function to update workspaceOccupied
    function updateWorkspaceOccupied() {
        workspaceOccupied = Array.from({ length: root.workspacesShown }, (_, i) => {
            const wsId = workspaceGroup * root.workspacesShown + i + 1;
            return Boolean(HyprlandData.workspaceById[wsId]?.windows > 0);
        });
    }

    // Occupied workspace updates
    Component.onCompleted: updateWorkspaceOccupied()
    Connections {
        target: HyprlandData
        function onWorkspaceByIdChanged() {
            updateWorkspaceOccupied();
        }
        function onWindowListChanged() {
            updateWorkspaceOccupied();
        }
        function onActiveWorkspaceChanged() {
            updateWorkspaceOccupied();
        }
    }
    Connections {
        target: Hyprland.workspaces
        enabled: HyprlandData.isHyprland
        function onValuesChanged() {
            updateWorkspaceOccupied();
        }
    }
    Connections {
        target: Hyprland
        enabled: HyprlandData.isHyprland
        function onFocusedWorkspaceChanged() {
            updateWorkspaceOccupied();
        }
    }
    onWorkspaceGroupChanged: {
        updateWorkspaceOccupied();
    }
    onWorkspacesShownChanged: {
        updateWorkspaceOccupied();
    }

    clip: true
    Layout.alignment: root.vertical ? Qt.AlignHCenter : Qt.AlignVCenter
    Layout.fillWidth: root.vertical
    Layout.fillHeight: !root.vertical

    readonly property real innerBarThickness: root.vertical
        ? Math.max(root.workspaceButtonWidth, Appearance.sizes.baseVerticalBarWidth - root.widgetPadding * 2)
        : Math.max(root.workspaceButtonWidth, Appearance.sizes.baseBarHeight - root.widgetPadding * 2)

    implicitWidth: root.vertical ? root.innerBarThickness : (root.workspaceButtonWidth * root.workspacesShown)
    implicitHeight: root.vertical ? (root.workspaceButtonWidth * root.workspacesShown) : root.innerBarThickness

    // Scroll to switch workspaces (plain scroll or Super+scroll)
    WheelHandler {
        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
        onWheel: (event) => {
            if (event.angleDelta.y === 0)
                return;
            root._wheelAccum += event.angleDelta.y;
            if (root._wheelAccum <= -120) {
                root._wheelAccum = 0;
                HyprlandData.switchDesktopRelative(1);
            } else if (root._wheelAccum >= 120) {
                root._wheelAccum = 0;
                HyprlandData.switchDesktopRelative(-1);
            }
            event.accepted = true;
        }
    }

    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.BackButton
        onPressed: (event) => {
            if (event.button === Qt.BackButton && HyprlandData.isHyprland) {
                Hyprland.dispatch(`hl.dsp.workspace.toggle_special("special")`);
            }
        }
    }

    // Workspaces - occupied background
    Grid {
        id: occupiedGrid
        z: 1
        anchors.centerIn: parent

        rowSpacing: 0
        columnSpacing: 0
        columns: root.vertical ? 1 : root.workspacesShown
        rows: root.vertical ? root.workspacesShown : 1

        Repeater {
            model: root.workspacesShown

            Rectangle {
                z: 1
                implicitWidth: root.workspaceButtonWidth
                implicitHeight: root.workspaceButtonWidth
                radius: width / 2
                property bool previousOccupied: index > 0 && Boolean(root.workspaceOccupied[index - 1])
                property bool rightOccupied: index < root.workspacesShown - 1 && Boolean(root.workspaceOccupied[index + 1])
                property real radiusPrev: previousOccupied ? 0 : (width / 2)
                property real radiusNext: rightOccupied ? 0 : (width / 2)

                topLeftRadius: radiusPrev
                bottomLeftRadius: root.vertical ? radiusNext : radiusPrev
                topRightRadius: root.vertical ? radiusPrev : radiusNext
                bottomRightRadius: radiusNext

                color: ColorUtils.transparentize(Appearance.m3colors.m3secondaryContainer, 0.4)
                opacity: root.workspaceOccupied[index] ? 1 : 0

                Behavior on opacity {
                    animation: Appearance.animation.elementMove.numberAnimation.createObject(this)
                }
                Behavior on radiusPrev {
                    animation: Appearance.animation.elementMove.numberAnimation.createObject(this)
                }
                Behavior on radiusNext {
                    animation: Appearance.animation.elementMove.numberAnimation.createObject(this)
                }
            }
        }
    }

    // Active workspace indicator (upstream TrailingIndicator geometry)
    Rectangle {
        id: activeIndicator
        z: 2

        AnimatedTabIndexPair {
            id: idxPair
            index: root.workspaceIndexInGroup
        }

        readonly property real indicatorPosition: Math.min(idxPair.idx1, idxPair.idx2) * root.workspaceButtonWidth + root.activeWorkspaceMargin
        readonly property real indicatorLength: Math.abs(idxPair.idx1 - idxPair.idx2) * root.workspaceButtonWidth + root.activeWorkspaceSize
        readonly property real indicatorThickness: root.activeWorkspaceSize

        radius: indicatorThickness / 2
        color: Appearance.colors.colPrimary

        width: root.vertical ? indicatorThickness : indicatorLength
        height: root.vertical ? indicatorLength : indicatorThickness
        x: root.vertical ? (parent.width - width) / 2 : indicatorPosition
        y: root.vertical ? indicatorPosition : (parent.height - height) / 2
    }

    // Hover indicator (upstream interaction highlight)
    Rectangle {
        id: hoverIndicator
        z: 3
        visible: opacity > 0
        opacity: root.hoveredIndex >= 0 ? 1 : 0
        radius: root.activeWorkspaceSize / 2
        color: ColorUtils.transparentize(Appearance.colors.colPrimary, 0.85)

        readonly property real hoverPos: Math.max(0, root.hoveredIndex) * root.workspaceButtonWidth + root.activeWorkspaceMargin
        width: root.activeWorkspaceSize
        height: root.activeWorkspaceSize
        x: root.vertical ? (parent.width - width) / 2 : hoverPos
        y: root.vertical ? hoverPos : (parent.height - height) / 2

        Behavior on opacity {
            animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
        }
        Behavior on x {
            enabled: !root.vertical && root.hoveredIndex >= 0
            animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
        }
        Behavior on y {
            enabled: root.vertical && root.hoveredIndex >= 0
            animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
        }
    }

    // Workspaces - interactive buttons, numbers, dots, and app icons
    Grid {
        z: 4
        anchors.fill: parent
        columns: root.vertical ? 1 : root.workspacesShown
        rows: root.vertical ? root.workspacesShown : 1
        columnSpacing: 0
        rowSpacing: 0

        Repeater {
            model: root.workspacesShown

            Button {
                id: button
                property int workspaceValue: root.workspaceGroup * root.workspacesShown + index + 1

                width: root.vertical ? root.width : root.workspaceButtonWidth
                height: root.vertical ? root.workspaceButtonWidth : root.height
                implicitWidth: width
                implicitHeight: height
                padding: 0
                topPadding: 0
                bottomPadding: 0
                leftPadding: 0
                rightPadding: 0
                hoverEnabled: true

                onHoveredChanged: {
                    if (hovered)
                        root.hoveredIndex = index;
                    else if (root.hoveredIndex === index)
                        root.hoveredIndex = -1;
                }
                onPressed: HyprlandData.setDesktop(workspaceValue)

                contentItem: Item {}

                background: Item {
                    id: workspaceButtonBackground
                    anchors.fill: parent
                    property var biggestWindow: HyprlandData.biggestWindowForWorkspace(button.workspaceValue)
                    property string mainAppIconSource: {
                        const bridgePath = String(biggestWindow?.iconPath ?? "");
                        if (bridgePath.length > 0) {
                            if (bridgePath.startsWith("file://"))
                                return bridgePath;
                            if (bridgePath.startsWith("/"))
                                return "file://" + bridgePath;
                            return bridgePath;
                        }
                        return Quickshell.iconPath(AppSearch.guessIcon(biggestWindow?.class), "image-missing");
                    }

                    StyledText { // Workspace number text
                        opacity: root.showNumbers
                            || ((Config.options?.bar.workspaces.alwaysShowNumbers && (!Config.options?.bar.workspaces.showAppIcons || !workspaceButtonBackground.biggestWindow || root.showNumbers))
                            || (root.showNumbers && !Config.options?.bar.workspaces.showAppIcons))
                            ? 1 : 0
                        z: 3

                        anchors.centerIn: parent
                        horizontalAlignment: Text.AlignHCenter
                        verticalAlignment: Text.AlignVCenter
                        font {
                            pixelSize: Math.round((Appearance.font.pixelSize.small - ((text.length - 1) * (text !== "10") * 2)) * root.contentScale)
                            family: Config.options?.bar.workspaces.useNerdFont ? Appearance.font.family.iconNerd : defaultFont
                        }
                        text: Config.options?.bar.workspaces.numberMap[button.workspaceValue - 1] || button.workspaceValue
                        elide: Text.ElideRight
                        color: (root.effectiveActiveWorkspaceId === button.workspaceValue)
                            ? Appearance.m3colors.m3onPrimary
                            : (root.workspaceOccupied[index]
                                ? Appearance.m3colors.m3onSecondaryContainer
                                : Appearance.colors.colOnLayer1Inactive)

                        Behavior on opacity {
                            animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
                        }
                    }

                    Rectangle { // Dot instead of ws number
                        id: wsDot
                        opacity: (Config.options?.bar.workspaces.alwaysShowNumbers
                            || root.showNumbers
                            || (Config.options?.bar.workspaces.showAppIcons && workspaceButtonBackground.biggestWindow))
                            ? 0 : 1
                        visible: opacity > 0
                        anchors.centerIn: parent
                        width: root.workspaceButtonWidth * 0.18
                        height: width
                        radius: width / 2
                        color: (root.effectiveActiveWorkspaceId === button.workspaceValue)
                            ? Appearance.m3colors.m3onPrimary
                            : (root.workspaceOccupied[index]
                                ? Appearance.m3colors.m3onSecondaryContainer
                                : Appearance.colors.colOnLayer1Inactive)

                        Behavior on opacity {
                            animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
                        }
                    }

                    Item { // Main app icon
                        anchors.centerIn: parent
                        width: root.workspaceButtonWidth
                        height: root.workspaceButtonWidth
                        opacity: !Config.options?.bar.workspaces.showAppIcons
                            ? 0
                            : (workspaceButtonBackground.biggestWindow && !root.showNumbers && Config.options?.bar.workspaces.showAppIcons)
                                ? 1
                                : workspaceButtonBackground.biggestWindow
                                    ? root.workspaceIconOpacityShrinked
                                    : 0
                        visible: opacity > 0

                        Image {
                            id: mainAppIcon
                            property real iconSize: (!root.showNumbers && Config.options?.bar.workspaces.showAppIcons)
                                ? root.workspaceIconSize
                                : root.workspaceIconSizeShrinked
                            anchors.bottom: parent.bottom
                            anchors.right: parent.right
                            anchors.bottomMargin: (!root.showNumbers && Config.options?.bar.workspaces.showAppIcons)
                                ? (root.workspaceButtonWidth - root.workspaceIconSize) / 2
                                : root.workspaceIconMarginShrinked
                            anchors.rightMargin: (!root.showNumbers && Config.options?.bar.workspaces.showAppIcons)
                                ? (root.workspaceButtonWidth - root.workspaceIconSize) / 2
                                : root.workspaceIconMarginShrinked

                            width: iconSize
                            height: iconSize
                            sourceSize.width: Math.ceil(iconSize)
                            sourceSize.height: Math.ceil(iconSize)
                            fillMode: Image.PreserveAspectFit
                            smooth: true
                            mipmap: true
                            asynchronous: true
                            source: workspaceButtonBackground.biggestWindow ? workspaceButtonBackground.mainAppIconSource : ""

                            Behavior on opacity {
                                animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
                            }
                            Behavior on anchors.bottomMargin {
                                animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
                            }
                            Behavior on anchors.rightMargin {
                                animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
                            }
                            Behavior on iconSize {
                                animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
                            }
                        }

                        Loader {
                            active: Config.options.bar.workspaces.monochromeIcons
                            anchors.fill: mainAppIcon
                            sourceComponent: Item {
                                Desaturate {
                                    id: desaturatedIcon
                                    visible: false // There's already color overlay
                                    anchors.fill: parent
                                    source: mainAppIcon
                                    desaturation: 0.8
                                }
                                ColorOverlay {
                                    anchors.fill: desaturatedIcon
                                    source: desaturatedIcon
                                    color: ColorUtils.transparentize(wsDot.color, 0.9)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}