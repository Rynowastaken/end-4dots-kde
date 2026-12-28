import qs.services
import qs.modules.common
import qs.modules.common.functions
import Qt5Compat.GraphicalEffects
import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Widgets
import org.kde.kirigami as Kirigami

DockButton {
    id: root
    property var appToplevel
    property var appListRoot
    property int lastFocused: -1
    property real iconSize: 35
    property real countDotWidth: 10
    property real countDotHeight: 4
    property bool appIsActive: Boolean(appToplevel?.hasActiveWindow) || (appToplevel?.toplevels ?? []).some(t => Boolean(t?.activated) && !Boolean(t?.minimized))
    property bool allMinimized: Boolean(appToplevel?.allMinimized)

    // Reactive count of minimized windows for smooth minimize-to-dock / restore-from-dock animations
    readonly property int minimizedCount: {
        const list = root.appToplevel?.toplevels ?? [];
        let count = 0;
        for (let i = 0; i < list.length; i++) {
            if (Boolean(list[i]?.minimized)) count++;
        }
        return count;
    }
    property int _prevMinimizedCount: -1
    property real _animOffsetY: 0
    property real _animScale: 1.0

    readonly property bool isSeparator: appToplevel?.appId === "SEPARATOR"
    readonly property bool hasWindows: !root.isSeparator && (root.appToplevel?.toplevels?.length ?? 0) > 0
    readonly property bool isPointerHovered: root.hovered || buttonHoverHandler.hovered
    readonly property var desktopEntry: {
        if (root.isSeparator)
            return null;
        const _appsLen = AppSearch.list.length;
        const appId = root.appToplevel?.appId ?? "";
        return root.appToplevel?.desktopEntry
            ?? (appId.length > 0 ? (AppSearch.resolveDesktopEntry(appId) ?? DesktopEntries.heuristicLookup(appId)) : null);
    }

    function _normalizeFileUrl(p) {
        if (!p || p.length === 0)
            return "";
        if (p.startsWith("file://"))
            return p;
        if (p.startsWith("/"))
            return "file://" + p;
        return "";
    }

    readonly property string resolvedFileUrl: {
        if (root.isSeparator)
            return "";
        const bridgePath = root._normalizeFileUrl(root.appToplevel?.iconPath ?? "");
        if (bridgePath.length > 0)
            return bridgePath;

        const entryIcon = root.desktopEntry?.icon ?? root.appToplevel?.desktopEntry?.icon ?? "";
        const entryPath = root._normalizeFileUrl(entryIcon);
        if (entryPath.length > 0)
            return entryPath;

        const iconName = entryIcon || (root.appToplevel?.iconName ?? "") || AppSearch.guessIcon(root.appToplevel?.appId ?? "");
        if (iconName.length > 0) {
            const qsPath = Quickshell.iconPath(iconName, true);
            if (qsPath && qsPath.length > 0 && !qsPath.includes("image-missing"))
                return qsPath;
        }
        return "";
    }

    readonly property string fallbackIconName: {
        if (root.isSeparator)
            return "";
        const appId = root.appToplevel?.appId ?? "";
        if (appId.length === 0)
            return "";
        const entryIcon = root.desktopEntry?.icon ?? root.appToplevel?.desktopEntry?.icon ?? "";
        if (entryIcon.length > 0 && !entryIcon.startsWith("/") && !entryIcon.startsWith("file://"))
            return entryIcon;
        const bridgeName = root.appToplevel?.iconName ?? "";
        if (bridgeName.length > 0 && !bridgeName.startsWith("/") && !bridgeName.startsWith("file://"))
            return bridgeName;
        const guessed = AppSearch.guessIcon(appId);
        return (guessed && guessed !== "image-missing") ? guessed : "";
    }

    enabled: !isSeparator
    implicitWidth: isSeparator ? 1 : implicitHeight - topInset - bottomInset

    SequentialAnimation {
        id: minimizeReceiveAnim
        ParallelAnimation {
            NumberAnimation { target: root; property: "_animOffsetY"; to: -3; duration: 90; easing.type: Easing.OutQuad }
            NumberAnimation { target: root; property: "_animScale"; to: 1.06; duration: 90; easing.type: Easing.OutQuad }
        }
        ParallelAnimation {
            NumberAnimation { target: root; property: "_animOffsetY"; to: 5; duration: 150; easing.type: Easing.InOutCubic }
            NumberAnimation { target: root; property: "_animScale"; to: 0.84; duration: 150; easing.type: Easing.InOutCubic }
        }
        ParallelAnimation {
            NumberAnimation { target: root; property: "_animOffsetY"; to: 0; duration: 260; easing.type: Easing.OutBack; easing.overshoot: 1.3 }
            NumberAnimation { target: root; property: "_animScale"; to: 1.0; duration: 260; easing.type: Easing.OutBack; easing.overshoot: 1.3 }
        }
    }

    SequentialAnimation {
        id: restoreLiftAnim
        ParallelAnimation {
            NumberAnimation { target: root; property: "_animOffsetY"; to: -6; duration: 140; easing.type: Easing.OutCubic }
            NumberAnimation { target: root; property: "_animScale"; to: 1.09; duration: 140; easing.type: Easing.OutCubic }
        }
        ParallelAnimation {
            NumberAnimation { target: root; property: "_animOffsetY"; to: 0; duration: 220; easing.type: Easing.OutCubic }
            NumberAnimation { target: root; property: "_animScale"; to: 1.0; duration: 220; easing.type: Easing.OutCubic }
        }
    }

    onMinimizedCountChanged: {
        if (root.isSeparator)
            return;
        if (root._prevMinimizedCount < 0) {
            root._prevMinimizedCount = root.minimizedCount;
            return;
        }
        if (root.minimizedCount > root._prevMinimizedCount) {
            restoreLiftAnim.stop();
            minimizeReceiveAnim.restart();
            if (root.appListRoot && typeof root.appListRoot.notifyWindowMinimized === "function") {
                root.appListRoot.notifyWindowMinimized();
            }
        } else if (root.minimizedCount < root._prevMinimizedCount) {
            minimizeReceiveAnim.stop();
            restoreLiftAnim.restart();
        }
        root._prevMinimizedCount = root.minimizedCount;
    }

    Component.onCompleted: {
        root._prevMinimizedCount = root.minimizedCount;
    }

    function getTargetRect() {
        if (root.appListRoot && typeof root.appListRoot.computeButtonGlobalRect === "function") {
            return root.appListRoot.computeButtonGlobalRect(root);
        }
        return null;
    }

    function launchApp() {
        restoreLiftAnim.restart();
        const entry = root.desktopEntry ?? root.appToplevel?.desktopEntry ?? AppSearch.resolveDesktopEntry(root.appToplevel?.appId ?? "") ?? DesktopEntries.heuristicLookup(root.appToplevel?.appId ?? "");
        if (entry && typeof entry.execute === "function") {
            entry.execute();
            return;
        }
        if (typeof TaskbarApps.launchApp === "function") {
            TaskbarApps.launchApp(root.appToplevel?.appId ?? "");
        }
    }

    function activateSingleWindow(toplevel) {
        if (!toplevel)
            return;
        const rect = root.getTargetRect();
        if (typeof toplevel.activateOrMinimize === "function") {
            toplevel.activateOrMinimize(rect);
            return;
        }
        if (Boolean(toplevel.activated) && !Boolean(toplevel.minimized) && typeof toplevel.minimize === "function") {
            toplevel.minimize(rect);
        } else if (typeof toplevel.activate === "function") {
            toplevel.activate(rect);
        }
    }

    function syncHoverState() {
        if (!root.appListRoot)
            return;
        if (root.isPointerHovered && root.hasWindows) {
            root.appListRoot.lastHoveredButton = root;
            root.appListRoot.hoveredAppKey = root.appToplevel?.canonicalKey || root.appToplevel?.appId || "";
            root.appListRoot.buttonHovered = true;
        } else if (root.isPointerHovered && !root.hasWindows) {
            // Clear stale preview immediately when moving onto a pinned 0-window icon
            root.appListRoot.buttonHovered = false;
            root.appListRoot.lastHoveredButton = null;
            root.appListRoot.hoveredAppKey = "";
        } else if (root.appListRoot.lastHoveredButton === root) {
            root.appListRoot.buttonHovered = false;
            if (!root.hasWindows) {
                root.appListRoot.hoveredAppKey = "";
            }
        }
    }

    HoverHandler {
        id: buttonHoverHandler
        enabled: !root.isSeparator
    }

    onIsPointerHoveredChanged: root.syncHoverState()
    onHasWindowsChanged: root.syncHoverState()

    Component.onDestruction: {
        if (root.appListRoot && root.appListRoot.lastHoveredButton === root) {
            root.appListRoot.buttonHovered = false;
            root.appListRoot.lastHoveredButton = null;
        }
    }

    onAppToplevelChanged: {
        const toplevels = root.appToplevel?.toplevels ?? [];
        const activeIdx = toplevels.findIndex(t => Boolean(t?.activated) && !Boolean(t?.minimized));
        if (activeIdx !== -1) {
            root.lastFocused = activeIdx;
        } else if (root.lastFocused >= toplevels.length) {
            root.lastFocused = toplevels.length - 1;
        }
        root.syncHoverState();
    }

    Loader {
        active: root.isSeparator
        anchors {
            fill: parent
            topMargin: dockVisualBackground.margin + dockRow.padding + Appearance.rounding.normal
            bottomMargin: dockVisualBackground.margin + dockRow.padding + Appearance.rounding.normal
        }
        sourceComponent: DockSeparator {}
    }

    onClicked: {
        if (root.isSeparator)
            return;
        if (root.appListRoot && typeof root.appListRoot.dismissPreview === "function") {
            root.appListRoot.dismissPreview();
        }
        const toplevels = root.appToplevel?.toplevels ?? [];
        if (toplevels.length === 0) {
            root.launchApp();
            return;
        }
        if (toplevels.length === 1) {
            root.lastFocused = 0;
            root.activateSingleWindow(toplevels[0]);
            return;
        }

        // Multiple windows: if one is active, cycle to the next; otherwise focus lastFocused or first
        const activeIdx = toplevels.findIndex(t => Boolean(t?.activated) && !Boolean(t?.minimized));
        let targetIdx = 0;
        if (activeIdx !== -1) {
            targetIdx = (activeIdx + 1) % toplevels.length;
        } else if (root.lastFocused >= 0 && root.lastFocused < toplevels.length) {
            targetIdx = root.lastFocused;
        }
        root.lastFocused = targetIdx;
        toplevels[targetIdx]?.activate(root.getTargetRect());
    }

    middleClickAction: () => {
        if (!root.isSeparator) {
            root.launchApp();
        }
    }

    altAction: () => {
        if (!root.isSeparator && root.appListRoot) {
            root.appListRoot.openContextMenu(root);
        }
    }

    contentItem: Loader {
        active: !root.isSeparator
        sourceComponent: Item {
            anchors.centerIn: parent

            Item {
                id: iconImageLoader
                anchors.centerIn: parent
                width: root.iconSize
                height: root.iconSize
                visible: !Config.options.dock.monochromeIcons
                opacity: root.allMinimized ? 0.68 : 1.0

                property real baseScale: root.isPointerHovered ? 1.12 : (root.allMinimized ? 0.92 : 1.0)
                property real hoverOffsetY: root.isPointerHovered ? -3 : 0

                scale: baseScale * root._animScale
                transform: Translate {
                    y: iconImageLoader.hoverOffsetY + root._animOffsetY
                }

                Behavior on baseScale {
                    NumberAnimation {
                        duration: 180
                        easing.type: Easing.OutCubic
                    }
                }
                Behavior on hoverOffsetY {
                    NumberAnimation {
                        duration: 180
                        easing.type: Easing.OutCubic
                    }
                }
                Behavior on opacity {
                    NumberAnimation {
                        duration: 200
                        easing.type: Easing.OutCubic
                    }
                }

                Image {
                    id: directIconImage
                    anchors.fill: parent
                    visible: status === Image.Ready
                    source: root.resolvedFileUrl
                    sourceSize: Qt.size(
                        Math.round(root.iconSize * Math.max(1, Screen.devicePixelRatio)),
                        Math.round(root.iconSize * Math.max(1, Screen.devicePixelRatio))
                    )
                    fillMode: Image.PreserveAspectFit
                    smooth: true
                    mipmap: true
                    asynchronous: true
                    onStatusChanged: {
                        if (status === Image.Error) {
                            console.warn("[DockIcon] Image load error:", root.appToplevel?.appId, "source=", source);
                        }
                    }
                }

                Loader {
                    anchors.fill: parent
                    active: !root.isSeparator && (root.resolvedFileUrl.length === 0 || directIconImage.status === Image.Error)
                    sourceComponent: Kirigami.Icon {
                        source: root.fallbackIconName
                        fallback: "application-x-executable"
                        implicitWidth: root.iconSize
                        implicitHeight: root.iconSize
                        roundToIconSize: false
                        isMask: false
                    }
                }
            }

            Loader {
                active: Config.options.dock.monochromeIcons
                anchors.fill: iconImageLoader
                sourceComponent: Item {
                    Desaturate {
                        id: desaturatedIcon
                        visible: false
                        anchors.fill: parent
                        source: iconImageLoader
                        desaturation: 0.8
                    }
                    ColorOverlay {
                        anchors.fill: desaturatedIcon
                        source: desaturatedIcon
                        color: ColorUtils.transparentize(Appearance.colors.colPrimary, 0.9)
                    }
                }
            }

            RowLayout {
                spacing: 3
                anchors {
                    top: iconImageLoader.bottom
                    topMargin: 2
                    horizontalCenter: parent.horizontalCenter
                }
                Repeater {
                    model: Math.min(root.appToplevel?.toplevels?.length ?? 0, 3)
                    delegate: Rectangle {
                        required property int index
                        readonly property int winCount: root.appToplevel?.toplevels?.length ?? 0
                        radius: Appearance.rounding.full
                        implicitWidth: {
                            if (winCount > 3) return root.countDotHeight;
                            if (root.appIsActive) return root.countDotWidth + 4;
                            if (root.allMinimized) return root.countDotHeight + 2;
                            return root.countDotWidth;
                        }
                        implicitHeight: root.countDotHeight
                        color: root.appIsActive
                            ? Appearance.colors.colPrimary
                            : ColorUtils.transparentize(Appearance.colors.colOnLayer0, root.allMinimized ? 0.65 : 0.4)

                        Behavior on implicitWidth {
                            NumberAnimation {
                                duration: 200
                                easing.type: Easing.OutCubic
                            }
                        }
                        Behavior on color {
                            ColorAnimation {
                                duration: 180
                            }
                        }
                    }
                }
            }
        }
    }
}