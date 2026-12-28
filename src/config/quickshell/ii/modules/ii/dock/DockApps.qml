pragma ComponentBehavior: Bound
import Qt5Compat.GraphicalEffects
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Widgets
import Quickshell.Wayland
import org.kde.kirigami as Kirigami
import org.kde.pipewire as PipeWire
import org.kde.taskmanager as TaskManager
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions

Item {
    id: root
    signal windowMinimized()

    property var dockWindow: null
    property Item dockSlideContainer: null

    property real maxWindowPreviewHeight: 200
    property real maxWindowPreviewWidth: 300
    property real fallbackPreviewWidth: 236
    property real fallbackPreviewHeight: 118
    property real windowControlsHeight: 30
    property real buttonPadding: 5

    property Item lastHoveredButton: null
    property string hoveredAppKey: ""
    property bool buttonHovered: false
    property Item contextMenuButton: null
    property var contextMenuApp: null
    property var contextMenuDesktopEntry: null
    property bool contextMenuOpen: false
    property real contextMenuAnchorX: 0
    property bool requestDockShow: previewPopup.show || previewPopup.visible || root.buttonHovered || root.contextMenuOpen

    // Per-winId last-frame thumbnail cache (retains QQuickItemGrabResult so image:// URL stays valid)
    property var _thumbnailCache: ({})
    property int _thumbnailCacheVersion: 0

    Layout.fillHeight: true
    Layout.topMargin: Appearance.sizes.hyprlandGapsOut
    implicitWidth: listView.implicitWidth

    function notifyWindowMinimized() {
        root.windowMinimized();
    }

    function dismissPreview() {
        root.buttonHovered = false;
        root.hoveredAppKey = "";
        previewPopup.show = false;
        updateTimer.stop();
    }

    function openContextMenu(btn) {
        if (!btn || btn.isSeparator || !btn.appToplevel)
            return;
        if (root.contextMenuOpen && root.contextMenuButton === btn) {
            root.closeContextMenu();
            return;
        }
        root.dismissPreview();
        let anchorX = 0;
        if (root.dockSlideContainer) {
            const local = btn.mapToItem(root.dockSlideContainer, 0, 0);
            anchorX = root.dockSlideContainer.x + local.x + btn.width / 2;
        } else if (root.QsWindow) {
            anchorX = root.QsWindow.mapFromItem(btn, btn.width / 2, 0).x;
        }
        root.contextMenuAnchorX = anchorX;
        const entry = btn.desktopEntry
            ?? btn.appToplevel?.desktopEntry
            ?? AppSearch.resolveDesktopEntry(btn.appToplevel?.appId ?? "")
            ?? DesktopEntries.heuristicLookup(btn.appToplevel?.appId ?? "");
        root.contextMenuButton = btn;
        root.contextMenuDesktopEntry = entry;
        root.contextMenuApp = btn.appToplevel;
        root.contextMenuOpen = true;
    }

    function closeContextMenu() {
        root.contextMenuOpen = false;
        root.contextMenuButton = null;
        root.contextMenuApp = null;
        root.contextMenuDesktopEntry = null;
    }

    function computeButtonGlobalRect(btn) {
        if (!btn || !root.dockWindow || !root.dockSlideContainer)
            return null;
        const scr = root.dockWindow.screen;
        if (!scr)
            return null;
        const local = btn.mapToItem(root.dockSlideContainer, 0, 0);
        const w = Math.max(1, Math.round(btn.width));
        const h = Math.max(1, Math.round(btn.height));
        const gx = Math.round((scr.x ?? 0) + root.dockSlideContainer.x + local.x);
        const gy = Math.round((scr.y ?? 0) + (scr.height ?? 0) - root.dockWindow.implicitHeight + local.y);
        return { x: gx, y: gy, w: w, h: h };
    }

    function syncAllIconGeometries() {
        if (!TaskbarApps.kwinBridgeActive || !root.dockWindow || !root.dockSlideContainer)
            return;
        const scr = root.dockWindow.screen;
        if (!scr)
            return;

        const byId = {};
        const byApp = {};
        const count = listView.count;
        for (let i = 0; i < count; i++) {
            const btn = listView.itemAtIndex(i);
            if (!btn || btn.isSeparator || !btn.appToplevel)
                continue;
            const rect = root.computeButtonGlobalRect(btn);
            if (!rect)
                continue;
            const entry = btn.appToplevel;
            const addAppKey = (raw) => {
                const k = String(raw ?? "").trim().toLowerCase();
                if (!k) return;
                byApp[k] = rect;
                if (k.includes("."))
                    byApp[k.split(".").pop()] = rect;
            };
            addAppKey(entry.appId);
            addAppKey(entry.canonicalKey);

            const tls = entry.toplevels ?? [];
            for (let j = 0; j < tls.length; j++) {
                const tl = tls[j];
                if (!tl) continue;
                const wid = String(tl.winId ?? "");
                if (wid.length > 0)
                    byId[wid] = rect;
                addAppKey(tl.desktopFileName);
                addAppKey(tl.resourceClass);
                addAppKey(tl.resourceName);
                addAppKey(tl.appId);
            }
        }

        const dockFallback = {};
        const fallbackRect = {
            x: Math.round((scr.x ?? 0) + (scr.width ?? 0) / 2 - 24),
            y: Math.round((scr.y ?? 0) + (scr.height ?? 0) - root.dockWindow.implicitHeight + 12),
            w: 48,
            h: 48
        };
        if (scr.name)
            dockFallback[String(scr.name)] = fallbackRect;
        dockFallback["default"] = fallbackRect;

        TaskbarApps.syncIconGeometries(byId, byApp, dockFallback);
    }

    function scheduleGeometrySync() {
        geometrySyncTimer.restart();
    }

    function saveThumbnailCache(winId, grabResult, w, h) {
        if (!winId || !grabResult || !grabResult.url)
            return;
        root._thumbnailCache[winId] = {
            url: grabResult.url,
            width: Math.max(1, Math.round(w)),
            height: Math.max(1, Math.round(h)),
            _grabResult: grabResult
        };
        root._thumbnailCacheVersion++;
    }

    function pruneThumbnailCache() {
        const liveIds = {};
        const apps = TaskbarApps.apps ?? [];
        for (let i = 0; i < apps.length; i++) {
            const tls = apps[i]?.toplevels ?? [];
            for (let j = 0; j < tls.length; j++) {
                const id = String(tls[j]?.winId ?? "");
                if (id.length > 0)
                    liveIds[id] = true;
            }
        }
        let changed = false;
        for (const key of Object.keys(root._thumbnailCache)) {
            if (!liveIds[key]) {
                delete root._thumbnailCache[key];
                changed = true;
            }
        }
        if (changed)
            root._thumbnailCacheVersion++;
    }

    Timer {
        id: geometrySyncTimer
        interval: 150
        repeat: false
        onTriggered: root.syncAllIconGeometries()
    }

    Connections {
        target: TaskbarApps
        function onAppsChanged() {
            root.pruneThumbnailCache();
            root.scheduleGeometrySync();
        }
        function onKwinBridgeActiveChanged() {
            if (TaskbarApps.kwinBridgeActive)
                root.scheduleGeometrySync();
        }
    }

    Component.onCompleted: root.scheduleGeometrySync()

    StyledListView {
        id: listView
        spacing: 2
        orientation: ListView.Horizontal
        animateAppearance: false
        animateMovement: false
        anchors {
            top: parent.top
            bottom: parent.bottom
        }
        implicitWidth: contentWidth

        onCountChanged: root.scheduleGeometrySync()
        onContentWidthChanged: root.scheduleGeometrySync()

        Behavior on implicitWidth {
            animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
        }

        model: ScriptModel {
            objectProp: "appId"
            values: TaskbarApps.apps
        }
        delegate: DockAppButton {
            required property var modelData
            appToplevel: modelData
            appListRoot: root

            topInset: Appearance.sizes.hyprlandGapsOut + root.buttonPadding
            bottomInset: Appearance.sizes.hyprlandGapsOut + root.buttonPadding
        }
    }

    PanelWindow {
        id: previewPopup
        property var appTopLevel: {
            if (root.lastHoveredButton?.appToplevel)
                return root.lastHoveredButton.appToplevel;
            if (root.hoveredAppKey.length > 0) {
                for (let i = 0; i < TaskbarApps.apps.length; i++) {
                    const entry = TaskbarApps.apps[i];
                    if (entry && (entry.canonicalKey === root.hoveredAppKey || entry.appId === root.hoveredAppKey))
                        return entry;
                }
            }
            return null;
        }

        readonly property bool popupHovered: previewPopup.show && (popupHoverHandler.hovered || popupMouseArea.containsMouse)

        property bool shouldShow: (popupHovered || root.buttonHovered)
            && !root.contextMenuOpen
            && Boolean(root.lastHoveredButton)
            && Boolean(appTopLevel)
            && Boolean(appTopLevel.toplevels)
            && appTopLevel.toplevels.length > 0

        property bool show: false
        property real anchorCenterX: 0

        function updateAnchorX() {
            const btn = root.lastHoveredButton;
            if (!btn)
                return;
            if (root.dockSlideContainer) {
                const local = btn.mapToItem(root.dockSlideContainer, 0, 0);
                previewPopup.anchorCenterX = root.dockSlideContainer.x + local.x + btn.width / 2;
            } else if (root.QsWindow) {
                previewPopup.anchorCenterX = root.QsWindow.mapFromItem(btn, btn.width / 2, 0).x;
            }
        }

        Connections {
            target: root
            function onLastHoveredButtonChanged() {
                if (root.lastHoveredButton) {
                    if (typeof TaskbarApps.ensureWaylandToplevels === "function") {
                        TaskbarApps.ensureWaylandToplevels();
                    }
                    previewPopup.updateAnchorX();
                    Qt.callLater(previewPopup.updateAnchorX);
                }
            }
            function onButtonHoveredChanged() {
                updateTimer.restart();
            }
        }

        onShouldShowChanged: {
            if (shouldShow && previewPopup.show) {
                updateTimer.stop();
                return;
            }
            updateTimer.restart();
        }

        onShowChanged: {
            if (show && root.lastHoveredButton) {
                if (typeof TaskbarApps.ensureWaylandToplevels === "function") {
                    TaskbarApps.ensureWaylandToplevels();
                }
                previewPopup.updateAnchorX();
                Qt.callLater(previewPopup.updateAnchorX);
            }
        }

        Timer {
            id: updateTimer
            interval: previewPopup.shouldShow ? 100 : 250
            onTriggered: {
                previewPopup.show = previewPopup.shouldShow;
            }
        }

        screen: root.dockWindow?.screen ?? null
        visible: previewPopup.show || popupBackground.opacity > 0.01
        color: "transparent"
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.namespace: "quickshell:dockPreview"
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

        anchors {
            bottom: true
            left: true
            right: true
        }

        implicitHeight: Math.max(260, root.maxWindowPreviewHeight + root.windowControlsHeight + (root.dockWindow?.implicitHeight ?? 85) + 80)

        mask: Region {
            item: previewPopup.show ? popupMouseArea : null
        }

        BackgroundEffect.blurRegion: Region {
            item: (Config.options.appearance.transparency.enable && previewPopup.visible && popupBackground.opacity > 0.01) ? popupBackground : null
            radius: Math.round(popupBackground.radius)
        }

        MouseArea {
            id: popupMouseArea
            x: Math.max(12, Math.min(previewPopup.width - width - 12, previewPopup.anchorCenterX - width / 2))
            anchors.bottom: parent.bottom
            anchors.bottomMargin: Math.max(0, (root.dockWindow?.implicitHeight ?? 85) - Appearance.sizes.elevationMargin)
            width: implicitWidth
            height: implicitHeight
            implicitWidth: popupBackground.implicitWidth + 16
            implicitHeight: popupBackground.implicitHeight + 16
            hoverEnabled: true

            Behavior on x {
                enabled: previewPopup.show && popupBackground.opacity > 0.5
                NumberAnimation {
                    duration: 140
                    easing.type: Easing.OutCubic
                }
            }

            HoverHandler {
                id: popupHoverHandler
            }

            StyledRectangularShadow {
                target: popupBackground
                opacity: previewPopup.show ? 1 : 0
                visible: previewPopup.show || opacity > 0
                Behavior on opacity {
                    NumberAnimation {
                        duration: 180
                        easing.type: Easing.OutCubic
                    }
                }
            }

            Rectangle {
                id: popupBackground
                property real padding: 6
                opacity: previewPopup.show ? 1 : 0
                scale: previewPopup.show ? 1.0 : 0.96
                transformOrigin: Item.Bottom
                visible: previewPopup.show || opacity > 0
                transform: Translate {
                    y: previewPopup.show ? 0 : 8
                    Behavior on y {
                        NumberAnimation {
                            duration: 200
                            easing.type: Easing.OutCubic
                        }
                    }
                }
                Behavior on opacity {
                    NumberAnimation {
                        duration: 180
                        easing.type: Easing.OutCubic
                    }
                }
                Behavior on scale {
                    NumberAnimation {
                        duration: 200
                        easing.type: Easing.OutCubic
                    }
                }
                clip: true
                color: Appearance.m3colors.m3surfaceContainer
                border.width: 1
                border.color: Appearance.colors.colLayer0Border
                radius: Appearance.rounding.normal
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 8
                anchors.horizontalCenter: parent.horizontalCenter
                implicitHeight: previewRowLayout.implicitHeight + padding * 2
                implicitWidth: previewRowLayout.implicitWidth + padding * 2

                RowLayout {
                    id: previewRowLayout
                    anchors.centerIn: parent
                    spacing: 6

                    Repeater {
                        model: ScriptModel {
                            objectProp: "winId"
                            values: previewPopup.appTopLevel?.toplevels ?? []
                        }
                        RippleButton {
                            id: windowButton
                            required property var modelData

                            function _normalizeFileUrl(p) {
                                if (!p || p.length === 0)
                                    return "";
                                if (p.startsWith("file://"))
                                    return p;
                                if (p.startsWith("/"))
                                    return "file://" + p;
                                return "";
                            }

                            readonly property string winKey: String(modelData?.winId ?? "")
                            readonly property bool isKdeProxy: Boolean(modelData?.isKdeProxy ?? modelData?.isKwinWrapper ?? false)
                            readonly property var captureTarget: modelData?.waylandToplevel ?? modelData?.captureSource ?? (!isKdeProxy ? modelData : null)
                            readonly property bool useKwinThumbnail: windowButton.isKdeProxy && windowButton.captureTarget === null && windowButton.winKey.length > 0

                            property int _retryCount: 0
                            property bool _recreatingCapture: false
                            property bool _fallbackGraceElapsed: false

                            readonly property var cachedThumb: {
                                const _v = root._thumbnailCacheVersion;
                                return (winKey.length > 0 && root._thumbnailCache[winKey]) ? root._thumbnailCache[winKey] : null;
                            }
                            readonly property bool hasCachedPreview: Boolean(cachedThumb && cachedThumb.url)

                            readonly property real liveWidth: screencopyLoader.item?.implicitWidth ?? 0
                            readonly property real liveHeight: screencopyLoader.item?.implicitHeight ?? 0
                            readonly property bool hasPipeWirePreview: Boolean(pipewireLoader.item?.hasContent)
                            readonly property real pwVisualWidth: {
                                const sw = pipewireLoader.item?.streamWidth ?? 0;
                                const sh = pipewireLoader.item?.streamHeight ?? 0;
                                if (sw <= 1 || sh <= 1)
                                    return root.fallbackPreviewWidth;
                                const scale = Math.min(root.maxWindowPreviewWidth / sw, root.maxWindowPreviewHeight / sh, 1.0);
                                return Math.max(1, Math.round(sw * scale));
                            }
                            readonly property real pwVisualHeight: {
                                const sw = pipewireLoader.item?.streamWidth ?? 0;
                                const sh = pipewireLoader.item?.streamHeight ?? 0;
                                if (sw <= 1 || sh <= 1)
                                    return root.fallbackPreviewHeight;
                                const scale = Math.min(root.maxWindowPreviewWidth / sw, root.maxWindowPreviewHeight / sh, 1.0);
                                return Math.max(1, Math.round(sh * scale));
                            }
                            readonly property bool hasLivePreview: (Boolean(captureTarget)
                                && Boolean(screencopyLoader.item?.hasContent)
                                && (liveWidth > 1 || (screencopyLoader.item?.sourceSize?.width ?? 0) > 1)
                                && (liveHeight > 1 || (screencopyLoader.item?.sourceSize?.height ?? 0) > 1))
                                || hasPipeWirePreview

                            readonly property bool hasVisualPreview: hasLivePreview || hasCachedPreview
                            readonly property bool showFallbackCard: !hasVisualPreview && ((!useKwinThumbnail && captureTarget === null) || _fallbackGraceElapsed)

                            readonly property bool isActive: Boolean(modelData?.activated) && !Boolean(modelData?.minimized)
                            readonly property bool isMinimized: Boolean(modelData?.minimized)
                            readonly property int desktopNum: Number(modelData?.desktop ?? -1)

                            function _resetCaptureState() {
                                windowButton._retryCount = 0;
                                windowButton._fallbackGraceElapsed = false;
                                captureRetryTimer.stop();
                                if (previewPopup.visible && windowButton.captureTarget !== null && !windowButton.hasLivePreview) {
                                    fallbackGraceTimer.restart();
                                    captureRetryTimer.restart();
                                } else if (previewPopup.visible && windowButton.useKwinThumbnail) {
                                    if (!windowButton.hasVisualPreview) {
                                        fallbackGraceTimer.restart();
                                    } else {
                                        fallbackGraceTimer.stop();
                                    }
                                    if (!windowButton.hasPipeWirePreview && !windowButton.hasCachedPreview) {
                                        kwinFallbackCaptureTimer.restart();
                                    } else {
                                        kwinFallbackCaptureTimer.stop();
                                    }
                                } else {
                                    fallbackGraceTimer.stop();
                                    kwinFallbackCaptureTimer.stop();
                                }
                            }

                            function requestKwinThumbnail() {
                                if (!previewPopup.visible || !windowButton.useKwinThumbnail || kwinThumbProc.running)
                                    return;
                                kwinThumbProc.command = [
                                    "qdbus6", "org.kde.qs", "/bridge",
                                    "org.kde.qs.bridge.captureWindowThumbnail",
                                    windowButton.winKey,
                                    String(Math.round(root.maxWindowPreviewWidth * 2)),
                                    String(Math.round(root.maxWindowPreviewHeight * 2))
                                ];
                                kwinThumbProc.running = true;
                            }

                            function _triggerCaptureRetry() {
                                if (!previewPopup.visible || windowButton.hasLivePreview || windowButton.captureTarget === null)
                                    return;
                                if (windowButton._retryCount >= 3)
                                    return;
                                windowButton._retryCount++;
                                windowButton._recreatingCapture = true;
                                Qt.callLater(() => {
                                    windowButton._recreatingCapture = false;
                                    if (previewPopup.visible && !windowButton.hasLivePreview && windowButton._retryCount < 3) {
                                        captureRetryTimer.restart();
                                    }
                                });
                            }

                            onCaptureTargetChanged: windowButton._resetCaptureState()
                            onHasLivePreviewChanged: {
                                if (windowButton.hasLivePreview) {
                                    windowButton._retryCount = 0;
                                    windowButton._fallbackGraceElapsed = false;
                                    fallbackGraceTimer.stop();
                                    captureRetryTimer.stop();
                                    kwinFallbackCaptureTimer.stop();
                                    cacheGrabTimer.restart();
                                }
                            }

                            Connections {
                                target: previewPopup
                                function onVisibleChanged() {
                                    if (previewPopup.visible) {
                                        if (windowButton.captureTarget === null && typeof TaskbarApps.ensureWaylandToplevels === "function") {
                                            TaskbarApps.ensureWaylandToplevels();
                                        }
                                        windowButton._resetCaptureState();
                                    } else {
                                        fallbackGraceTimer.stop();
                                        captureRetryTimer.stop();
                                        cacheGrabTimer.stop();
                                        kwinFallbackCaptureTimer.stop();
                                    }
                                }
                            }

                            Timer {
                                id: fallbackGraceTimer
                                interval: 380
                                repeat: false
                                onTriggered: {
                                    if (!windowButton.hasVisualPreview) {
                                        windowButton._fallbackGraceElapsed = true;
                                    }
                                }
                            }

                            Timer {
                                id: captureRetryTimer
                                interval: 220 + windowButton._retryCount * 300
                                repeat: false
                                onTriggered: windowButton._triggerCaptureRetry()
                            }

                            Timer {
                                id: cacheGrabTimer
                                interval: 140
                                repeat: false
                                onTriggered: {
                                    const view = windowButton.hasPipeWirePreview ? pipewireLoader.item : screencopyLoader.item;
                                    if (!previewPopup.visible || !view || !windowButton.hasLivePreview || windowButton.winKey.length === 0)
                                        return;
                                    if (view.width <= 1 || view.height <= 1)
                                        return;
                                    const key = windowButton.winKey;
                                    const grabW = view.width;
                                    const grabH = view.height;
                                    try {
                                        view.grabToImage(function(result) {
                                            if (result && result.url) {
                                                root.saveThumbnailCache(key, result, grabW, grabH);
                                            }
                                        });
                                    } catch (e) {}
                                }
                            }

                            Process {
                                id: kwinThumbProc
                                property string targetWinKey: ""
                                onStarted: {
                                    kwinThumbProc.targetWinKey = windowButton.winKey;
                                }
                                stdout: StdioCollector {
                                    onStreamFinished: {
                                        const raw = String(text || "").trim();
                                        if (raw.length === 0)
                                            return;
                                        try {
                                            const parsed = JSON.parse(raw);
                                            if (parsed && parsed.url) {
                                                const key = kwinThumbProc.targetWinKey || windowButton.winKey;
                                                root.saveThumbnailCache(key, { url: parsed.url }, parsed.width ?? root.fallbackPreviewWidth, parsed.height ?? root.fallbackPreviewHeight);
                                                fallbackGraceTimer.stop();
                                            }
                                        } catch (e) {}
                                    }
                                }
                            }

                            Timer {
                                id: kwinFallbackCaptureTimer
                                interval: 450
                                repeat: false
                                onTriggered: {
                                    if (previewPopup.visible && windowButton.useKwinThumbnail && !windowButton.hasPipeWirePreview && !windowButton.hasCachedPreview) {
                                        windowButton.requestKwinThumbnail();
                                    }
                                }
                            }

                            Component.onCompleted: {
                                if (previewPopup.visible) {
                                    windowButton._resetCaptureState();
                                }
                            }

                            readonly property string windowIconFileUrl: {
                                const winPath = windowButton._normalizeFileUrl(windowButton.modelData?.iconPath ?? "");
                                if (winPath.length > 0) return winPath;
                                const appPath = windowButton._normalizeFileUrl(previewPopup.appTopLevel?.iconPath ?? "");
                                if (appPath.length > 0) return appPath;
                                const entryIcon = previewPopup.appTopLevel?.desktopEntry?.icon ?? "";
                                const entryPath = windowButton._normalizeFileUrl(entryIcon);
                                if (entryPath.length > 0) return entryPath;
                                const iconName = entryIcon
                                    || (windowButton.modelData?.iconName ?? "")
                                    || AppSearch.guessIcon(windowButton.modelData?.appId ?? previewPopup.appTopLevel?.appId ?? "");
                                if (iconName.length > 0) {
                                    const qsPath = Quickshell.iconPath(iconName, true);
                                    if (qsPath && qsPath.length > 0 && !qsPath.includes("image-missing"))
                                        return qsPath;
                                }
                                return "";
                            }
                            readonly property string windowIconFallbackName: {
                                const entryIcon = previewPopup.appTopLevel?.desktopEntry?.icon ?? "";
                                if (entryIcon.length > 0 && !entryIcon.startsWith("/") && !entryIcon.startsWith("file://"))
                                    return entryIcon;
                                const winName = windowButton.modelData?.iconName ?? "";
                                if (winName.length > 0 && !winName.startsWith("/") && !winName.startsWith("file://"))
                                    return winName;
                                const appId = windowButton.modelData?.appId ?? previewPopup.appTopLevel?.appId ?? "";
                                if (appId.length === 0)
                                    return "";
                                const guessed = AppSearch.guessIcon(appId);
                                return (guessed && guessed !== "image-missing") ? guessed : "";
                            }
                            readonly property string windowTitle: {
                                const t = String(modelData?.title ?? "").trim();
                                if (t.length > 0) return t;
                                const entry = previewPopup.appTopLevel?.desktopEntry;
                                if (entry && entry.name) return entry.name;
                                return String(modelData?.appId ?? previewPopup.appTopLevel?.appId ?? "");
                            }
                            readonly property string stateLabel: {
                                const parts = [];
                                if (isMinimized) parts.push("Minimized");
                                else if (isActive) parts.push("Active");
                                if (desktopNum > 0) parts.push(`Desktop ${desktopNum}`);
                                return parts.join(" · ");
                            }

                            readonly property real previewVisualWidth: {
                                if (hasPipeWirePreview)
                                    return Math.max(root.fallbackPreviewWidth, Math.min(root.maxWindowPreviewWidth, pwVisualWidth));
                                if (hasLivePreview)
                                    return Math.max(root.fallbackPreviewWidth, Math.min(root.maxWindowPreviewWidth, liveWidth > 1 ? liveWidth : (screencopyLoader.item?.width ?? root.fallbackPreviewWidth)));
                                if (hasCachedPreview)
                                    return Math.max(root.fallbackPreviewWidth, Math.min(root.maxWindowPreviewWidth, cachedThumb.width));
                                return root.fallbackPreviewWidth;
                            }
                            readonly property real previewVisualHeight: {
                                if (hasPipeWirePreview)
                                    return Math.max(80, Math.min(root.maxWindowPreviewHeight, pwVisualHeight));
                                if (hasLivePreview)
                                    return Math.max(80, Math.min(root.maxWindowPreviewHeight, liveHeight > 1 ? liveHeight : (screencopyLoader.item?.height ?? root.fallbackPreviewHeight)));
                                if (hasCachedPreview)
                                    return Math.max(80, Math.min(root.maxWindowPreviewHeight, cachedThumb.height));
                                return root.fallbackPreviewHeight;
                            }

                            Layout.fillHeight: true
                            padding: 4
                            buttonRadius: Appearance.rounding.small
                            colBackground: isActive
                                ? ColorUtils.transparentize(Appearance.colors.colPrimaryContainer, 0.72)
                                : ColorUtils.transparentize(Appearance.colors.colLayer1, 0.5)
                            colBackgroundHover: ColorUtils.transparentize(Appearance.colors.colLayer2, 0.25)

                            implicitWidth: contentColumn.implicitWidth + padding * 2
                            implicitHeight: contentColumn.implicitHeight + padding * 2

                            middleClickAction: () => {
                                windowButton.modelData?.close();
                            }
                            onClicked: {
                                const rect = root.computeButtonGlobalRect(root.lastHoveredButton);
                                windowButton.modelData?.activate(rect);
                                root.dismissPreview();
                            }

                            contentItem: ColumnLayout {
                                id: contentColumn
                                spacing: 6
                                implicitWidth: windowButton.previewVisualWidth

                                RowLayout {
                                    Layout.fillWidth: true
                                    Layout.preferredWidth: windowButton.previewVisualWidth
                                    spacing: 6

                                    Item {
                                        Layout.leftMargin: 4
                                        Layout.alignment: Qt.AlignVCenter
                                        implicitWidth: 16
                                        implicitHeight: 16

                                        Image {
                                            id: headerIconImage
                                            anchors.fill: parent
                                            visible: status === Image.Ready
                                            source: windowButton.windowIconFileUrl
                                            sourceSize: Qt.size(
                                                Math.round(16 * Math.max(1, Screen.devicePixelRatio)),
                                                Math.round(16 * Math.max(1, Screen.devicePixelRatio))
                                            )
                                            fillMode: Image.PreserveAspectFit
                                            smooth: true
                                            mipmap: true
                                            asynchronous: true
                                        }

                                        Loader {
                                            anchors.fill: parent
                                            active: windowButton.windowIconFileUrl.length === 0 || headerIconImage.status === Image.Error
                                            sourceComponent: Kirigami.Icon {
                                                source: windowButton.windowIconFallbackName
                                                fallback: "application-x-executable"
                                                implicitWidth: 16
                                                implicitHeight: 16
                                                roundToIconSize: false
                                                isMask: false
                                            }
                                        }
                                    }

                                    StyledText {
                                        Layout.fillWidth: true
                                        font.pixelSize: Appearance.font.pixelSize.small
                                        font.weight: windowButton.isActive ? Font.Medium : Font.Normal
                                        text: windowButton.windowTitle
                                        elide: Text.ElideRight
                                        color: Appearance.m3colors.m3onSurface
                                    }

                                    GroupButton {
                                        id: closeButton
                                        colBackground: ColorUtils.transparentize(Appearance.colors.colSurfaceContainer)
                                        baseWidth: root.windowControlsHeight
                                        baseHeight: root.windowControlsHeight
                                        buttonRadius: Appearance.rounding.full
                                        contentItem: MaterialSymbol {
                                            anchors.centerIn: parent
                                            horizontalAlignment: Text.AlignHCenter
                                            text: "close"
                                            iconSize: Appearance.font.pixelSize.normal
                                            color: Appearance.m3colors.m3onSurface
                                        }
                                        onClicked: {
                                            windowButton.modelData?.close();
                                        }
                                    }
                                }

                                Item {
                                    id: previewArea
                                    Layout.fillWidth: true
                                    implicitWidth: windowButton.previewVisualWidth
                                    implicitHeight: windowButton.previewVisualHeight

                                    // Neutral surface shown briefly during capture warmup before grace expires
                                    Rectangle {
                                        anchors.fill: parent
                                        visible: !windowButton.hasVisualPreview && !windowButton.showFallbackCard
                                        radius: Appearance.rounding.small
                                        color: Appearance.colors.colLayer2
                                        border.width: 1
                                        border.color: Appearance.colors.colLayer0Border
                                    }

                                    // Cached last-frame thumbnail (keeps minimized / warming-up windows visual)
                                    Image {
                                        id: cachedPreviewImage
                                        anchors.centerIn: parent
                                        width: windowButton.cachedThumb ? Math.min(parent.width, windowButton.cachedThumb.width) : 0
                                        height: windowButton.cachedThumb ? Math.min(parent.height, windowButton.cachedThumb.height) : 0
                                        visible: windowButton.hasCachedPreview && !windowButton.hasLivePreview
                                        source: windowButton.cachedThumb?.url ?? ""
                                        cache: false
                                        fillMode: Image.PreserveAspectFit
                                        smooth: true
                                        mipmap: true
                                        layer.enabled: visible && width > 1 && height > 1
                                        layer.effect: OpacityMask {
                                            maskSource: Rectangle {
                                                width: cachedPreviewImage.width
                                                height: cachedPreviewImage.height
                                                radius: Appearance.rounding.small
                                            }
                                        }
                                    }

                                    // Clean M3 ii fallback card (only when live capture & cache are unavailable)
                                    Rectangle {
                                        anchors.fill: parent
                                        visible: windowButton.showFallbackCard
                                        radius: Appearance.rounding.small
                                        color: Appearance.colors.colLayer2
                                        border.width: windowButton.isActive ? 1.5 : 1
                                        border.color: windowButton.isActive
                                            ? Appearance.colors.colPrimary
                                            : Appearance.colors.colLayer0Border

                                        ColumnLayout {
                                            anchors.centerIn: parent
                                            width: parent.width - 24
                                            spacing: 8

                                            Item {
                                                Layout.alignment: Qt.AlignHCenter
                                                implicitWidth: 44
                                                implicitHeight: 44
                                                opacity: windowButton.isMinimized ? 0.55 : 0.95

                                                Image {
                                                    id: fallbackCardIconImage
                                                    anchors.fill: parent
                                                    visible: status === Image.Ready
                                                    source: windowButton.windowIconFileUrl
                                                    sourceSize: Qt.size(
                                                        Math.round(44 * Math.max(1, Screen.devicePixelRatio)),
                                                        Math.round(44 * Math.max(1, Screen.devicePixelRatio))
                                                    )
                                                    fillMode: Image.PreserveAspectFit
                                                    smooth: true
                                                    mipmap: true
                                                    asynchronous: true
                                                }

                                                Loader {
                                                    anchors.fill: parent
                                                    active: windowButton.windowIconFileUrl.length === 0 || fallbackCardIconImage.status === Image.Error
                                                    sourceComponent: Kirigami.Icon {
                                                        source: windowButton.windowIconFallbackName
                                                        fallback: "application-x-executable"
                                                        implicitWidth: 44
                                                        implicitHeight: 44
                                                        roundToIconSize: false
                                                        isMask: false
                                                    }
                                                }
                                            }

                                            Rectangle {
                                                visible: windowButton.stateLabel.length > 0
                                                Layout.alignment: Qt.AlignHCenter
                                                radius: Appearance.rounding.full
                                                color: windowButton.isActive
                                                    ? Appearance.colors.colPrimaryContainer
                                                    : Appearance.colors.colLayer1
                                                implicitWidth: stateText.implicitWidth + 14
                                                implicitHeight: stateText.implicitHeight + 6

                                                StyledText {
                                                    id: stateText
                                                    anchors.centerIn: parent
                                                    text: windowButton.stateLabel
                                                    font.pixelSize: Appearance.font.pixelSize.smaller
                                                    color: windowButton.isActive
                                                        ? Appearance.colors.colOnPrimaryContainer
                                                        : Appearance.colors.colSubtext
                                                }
                                            }
                                        }
                                    }

                                    // Live KDE PipeWire GPU window stream (zero Python overhead)
                                    Loader {
                                        id: pipewireLoader
                                        active: previewPopup.show && windowButton.useKwinThumbnail
                                        visible: true
                                        opacity: windowButton.hasPipeWirePreview ? 1 : 0
                                        anchors.centerIn: parent
                                        width: windowButton.pwVisualWidth
                                        height: windowButton.pwVisualHeight
                                        Behavior on opacity {
                                            NumberAnimation {
                                                duration: 120
                                                easing.type: Easing.OutCubic
                                            }
                                        }
                                        sourceComponent: Item {
                                            id: pipewireContainer
                                            readonly property bool hasContent: pwSource.nodeId > 0
                                                && pwSource.ready
                                                && pwSource.streamSize.width > 1
                                                && pwSource.streamSize.height > 1
                                            readonly property real streamWidth: pwSource.streamSize.width
                                            readonly property real streamHeight: pwSource.streamSize.height

                                            TaskManager.ScreencastingRequest {
                                                id: screencastReq
                                                uuid: windowButton.winKey
                                            }

                                            PipeWire.PipeWireSourceItem {
                                                id: pwSource
                                                anchors.fill: parent
                                                nodeId: screencastReq.nodeId
                                                allowDmaBuf: true
                                                layer.enabled: pipewireContainer.hasContent && pwSource.width > 1 && pwSource.height > 1
                                                layer.effect: OpacityMask {
                                                    maskSource: Rectangle {
                                                        width: Math.max(1, pwSource.width)
                                                        height: Math.max(1, pwSource.height)
                                                        radius: Appearance.rounding.small
                                                    }
                                                }
                                            }
                                        }
                                    }

                                    // Live Wayland ScreencopyView (always visible=true when active so Qt Quick
                                    // delivers frames; opacity gates visual reveal cleanly)
                                    Loader {
                                        id: screencopyLoader
                                        active: previewPopup.visible && windowButton.captureTarget !== null && !windowButton._recreatingCapture
                                        visible: true
                                        opacity: windowButton.hasLivePreview ? 1 : 0
                                        anchors.centerIn: parent
                                        Behavior on opacity {
                                            NumberAnimation {
                                                duration: 120
                                                easing.type: Easing.OutCubic
                                            }
                                        }
                                        sourceComponent: ScreencopyView {
                                            id: screencopyView
                                            captureSource: windowButton.captureTarget
                                            live: true
                                            paintCursor: true
                                            constraintSize: Qt.size(root.maxWindowPreviewWidth, root.maxWindowPreviewHeight)
                                            layer.enabled: screencopyView.hasContent && screencopyView.width > 1 && screencopyView.height > 1
                                            layer.effect: OpacityMask {
                                                maskSource: Rectangle {
                                                    width: Math.max(1, screencopyView.width)
                                                    height: Math.max(1, screencopyView.height)
                                                    radius: Appearance.rounding.small
                                                }
                                            }
                                            onStopped: {
                                                if (previewPopup.visible && windowButton.captureTarget !== null) {
                                                    captureRetryTimer.restart();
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
        }
    }

    PanelWindow {
        id: contextMenuWindow

        property string cachedAppName: ""
        property bool cachedHasRunning: false
        property bool cachedIsPinned: false
        property int cachedWindowCount: 0
        property var cachedDesktopActions: []
        property var recentFiles: []
        property var virtualDesktops: []
        property string activeSubmenu: ""
        property string currentAppKeysCsv: ""

        function buildAppKeysCsv(app, entry) {
            const seen = {};
            const keys = [];
            const addKey = (raw) => {
                const s = String(raw ?? "").trim().toLowerCase();
                if (!s)
                    return;
                const stripped = s.endsWith(".desktop") ? s.slice(0, -8) : s;
                for (const variant of [s, stripped]) {
                    if (variant && !seen[variant]) {
                        seen[variant] = true;
                        keys.push(variant);
                    }
                }
            };
            addKey(app?.appId);
            addKey(app?.canonicalKey);
            addKey(entry?.id);
            const firstTl = (app?.toplevels ?? [])[0];
            if (firstTl) {
                addKey(firstTl.desktopFileName);
                addKey(firstTl.resourceClass);
                addKey(firstTl.resourceName);
                addKey(firstTl.appId);
            }
            return keys.join(",");
        }

        function loadContextMenuData(app, entry) {
            const csv = contextMenuWindow.buildAppKeysCsv(app, entry);
            contextMenuWindow.currentAppKeysCsv = csv;
            contextMenuWindow.recentFiles = [];
            contextMenuWindow.activeSubmenu = "";

            if (csv.length > 0) {
                if (recentFilesProc.running)
                    recentFilesProc.running = false;
                recentFilesProc.command = [
                    "qdbus6", "org.kde.qs", "/bridge",
                    "org.kde.qs.bridge.getRecentFiles", csv
                ];
                recentFilesProc.running = true;
            }

            if (desktopsProc.running)
                desktopsProc.running = false;
            desktopsProc.command = [
                "qdbus6", "org.kde.qs", "/bridge",
                "org.kde.qs.bridge.getDesktops"
            ];
            desktopsProc.running = true;
        }

        function runForAllWindows(methodName, extraArg) {
            const tls = (root.contextMenuApp?.toplevels ?? []).slice();
            root.closeContextMenu();
            for (let i = 0; i < tls.length; i++) {
                const winId = String(tls[i]?.winId ?? "");
                if (winId.length === 0)
                    continue;
                const args = ["qdbus6", "org.kde.qs", "/bridge", "org.kde.qs.bridge." + methodName, winId];
                if (extraArg !== undefined && extraArg !== null)
                    args.push(String(extraArg));
                Quickshell.execDetached(args);
            }
        }

        Process {
            id: recentFilesProc
            stdout: StdioCollector {
                onStreamFinished: {
                    try {
                        const parsed = JSON.parse(String(text || "[]").trim() || "[]");
                        contextMenuWindow.recentFiles = Array.isArray(parsed) ? parsed : [];
                    } catch (e) {
                        contextMenuWindow.recentFiles = [];
                    }
                }
            }
        }

        Process {
            id: desktopsProc
            stdout: StdioCollector {
                onStreamFinished: {
                    try {
                        const parsed = JSON.parse(String(text || "[]").trim() || "[]");
                        contextMenuWindow.virtualDesktops = Array.isArray(parsed) ? parsed : [];
                    } catch (e) {
                        contextMenuWindow.virtualDesktops = [];
                    }
                }
            }
        }

        Connections {
            target: root
            function onContextMenuAppChanged() {
                if (root.contextMenuApp) {
                    contextMenuWindow.cachedAppName = root.contextMenuDesktopEntry?.name
                        || root.contextMenuApp?.desktopEntry?.name
                        || root.contextMenuApp?.appId
                        || "";
                    const tls = root.contextMenuApp?.toplevels ?? [];
                    contextMenuWindow.cachedWindowCount = tls.length;
                    contextMenuWindow.cachedHasRunning = tls.length > 0;
                    contextMenuWindow.cachedIsPinned = TaskbarApps.isPinned(root.contextMenuApp?.appId ?? "")
                        || Boolean(root.contextMenuApp?.pinned);
                }
            }
            function onContextMenuDesktopEntryChanged() {
                if (root.contextMenuDesktopEntry) {
                    contextMenuWindow.cachedAppName = root.contextMenuDesktopEntry?.name
                        || contextMenuWindow.cachedAppName;
                    contextMenuWindow.cachedDesktopActions = Array.from(root.contextMenuDesktopEntry?.actions ?? []);
                } else if (root.contextMenuApp) {
                    contextMenuWindow.cachedDesktopActions = [];
                }
            }
            function onContextMenuOpenChanged() {
                if (root.contextMenuOpen) {
                    contextMenuWindow.loadContextMenuData(root.contextMenuApp, root.contextMenuDesktopEntry);
                    GlobalFocusGrab.addDismissable(contextMenuWindow);
                    Qt.callLater(() => contextMenuFocusScope.forceActiveFocus());
                } else {
                    contextMenuWindow.activeSubmenu = "";
                    GlobalFocusGrab.removeDismissable(contextMenuWindow);
                }
            }
        }

        Connections {
            target: GlobalFocusGrab
            function onDismissed() {
                if (root.contextMenuOpen) {
                    root.closeContextMenu();
                }
            }
        }

        screen: root.dockWindow?.screen ?? null
        visible: root.contextMenuOpen || contextMenuCard.opacity > 0.01
        color: "transparent"
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.namespace: "quickshell:dockContextMenu"
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.keyboardFocus: root.contextMenuOpen ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.None

        anchors {
            top: true
            bottom: true
            left: true
            right: true
        }

        BackgroundEffect.blurRegion: Region {
            item: (Config.options.appearance.transparency.enable && contextMenuWindow.visible) ? contextMenuCard : null
            radius: Math.round(contextMenuCard.radius)
        }

        FocusScope {
            id: contextMenuFocusScope
            anchors.fill: parent
            focus: true
            Keys.onEscapePressed: root.closeContextMenu()

            MouseArea {
                anchors.fill: parent
                enabled: root.contextMenuOpen
                acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
                onPressed: root.closeContextMenu()
            }

            StyledRectangularShadow {
                target: contextMenuCard
                opacity: root.contextMenuOpen ? 1 : 0
                visible: root.contextMenuOpen || opacity > 0
                Behavior on opacity {
                    NumberAnimation {
                        duration: 140
                        easing.type: Easing.OutCubic
                    }
                }
            }

            Rectangle {
                id: contextMenuCard
                readonly property real padding: 6
                readonly property bool hasRunningWindows: root.contextMenuApp
                    ? ((root.contextMenuApp?.toplevels?.length ?? 0) > 0)
                    : contextMenuWindow.cachedHasRunning
                readonly property int windowCount: root.contextMenuApp
                    ? (root.contextMenuApp?.toplevels?.length ?? 0)
                    : contextMenuWindow.cachedWindowCount
                readonly property bool isAppPinned: root.contextMenuApp
                    ? (TaskbarApps.isPinned(root.contextMenuApp?.appId ?? "") || Boolean(root.contextMenuApp?.pinned))
                    : contextMenuWindow.cachedIsPinned
                readonly property string appDisplayName: root.contextMenuApp
                    ? (root.contextMenuDesktopEntry?.name || root.contextMenuApp?.desktopEntry?.name || root.contextMenuApp?.appId || "")
                    : contextMenuWindow.cachedAppName
                readonly property var desktopActions: root.contextMenuDesktopEntry
                    ? Array.from(root.contextMenuDesktopEntry?.actions ?? [])
                    : (root.contextMenuApp ? [] : contextMenuWindow.cachedDesktopActions)
                readonly property var primaryToplevel: (root.contextMenuApp?.toplevels ?? [])[0] ?? null
                readonly property bool hasNewWindowAction: desktopActions.some(
                    a => String(a?.name ?? "").trim().toLowerCase() === "new window"
                )

                opacity: root.contextMenuOpen ? 1 : 0
                scale: root.contextMenuOpen ? 1.0 : 0.96
                transformOrigin: Item.Bottom
                transform: Translate {
                    y: root.contextMenuOpen ? 0 : 8
                    Behavior on y {
                        NumberAnimation {
                            duration: 140
                            easing.type: Easing.OutCubic
                        }
                    }
                }
                Behavior on opacity {
                    NumberAnimation {
                        duration: 140
                        easing.type: Easing.OutCubic
                    }
                }
                Behavior on scale {
                    NumberAnimation {
                        duration: 140
                        easing.type: Easing.OutCubic
                    }
                }

                x: Math.max(12, Math.min(contextMenuWindow.width - width - 12, root.contextMenuAnchorX - width / 2))
                anchors.bottom: parent.bottom
                anchors.bottomMargin: (root.dockWindow?.implicitHeight ?? 85) + 4

                implicitWidth: Math.min(340, Math.max(230, menuColumn.implicitWidth + padding * 2))
                implicitHeight: menuColumn.implicitHeight + padding * 2
                clip: true
                color: Appearance.m3colors.m3surfaceContainer
                border.width: 1
                border.color: Appearance.colors.colLayer0Border
                radius: Appearance.rounding.normal

                // Swallow clicks inside the menu card padding so backdrop doesn't dismiss
                MouseArea {
                    anchors.fill: parent
                    acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
                    onPressed: event => { event.accepted = true; }
                }

                ColumnLayout {
                    id: menuColumn
                    anchors.fill: parent
                    anchors.margins: contextMenuCard.padding
                    spacing: 2

                    // Section 1: Recent Files
                    Item {
                        visible: contextMenuWindow.recentFiles.length > 0
                        Layout.fillWidth: true
                        implicitHeight: recentHeaderLabel.implicitHeight + 8

                        StyledText {
                            id: recentHeaderLabel
                            anchors.centerIn: parent
                            text: Translation.tr("Recent Files")
                            font.pixelSize: Appearance.font.pixelSize.smaller
                            font.weight: Font.Medium
                            color: Appearance.colors.colSubtext
                        }
                    }

                    Repeater {
                        id: recentFilesRepeater
                        model: contextMenuWindow.recentFiles

                        delegate: RippleButton {
                            id: recentItem
                            required property var modelData
                            Layout.fillWidth: true
                            buttonRadius: Math.max(4, contextMenuCard.radius - 4)
                            horizontalPadding: 10
                            implicitWidth: Math.min(316, recentContent.implicitWidth + horizontalPadding * 2)
                            implicitHeight: 30
                            releaseAction: () => {
                                const url = String(recentItem.modelData?.url ?? "");
                                root.closeContextMenu();
                                if (url.length > 0) {
                                    Quickshell.execDetached(["kioclient", "exec", url]);
                                }
                            }

                            contentItem: RowLayout {
                                id: recentContent
                                anchors {
                                    verticalCenter: parent.verticalCenter
                                    left: parent.left
                                    right: parent.right
                                    leftMargin: recentItem.horizontalPadding
                                    rightMargin: recentItem.horizontalPadding
                                }
                                spacing: 8

                                MaterialSymbol {
                                    iconSize: 16
                                    text: recentItem.modelData?.isUrl ? "public" : "description"
                                    color: Appearance.colors.colPrimary
                                }

                                StyledText {
                                    Layout.fillWidth: true
                                    text: String(recentItem.modelData?.label ?? "")
                                    font.pixelSize: Appearance.font.pixelSize.small
                                    elide: Text.ElideRight
                                }
                            }
                        }
                    }

                    RippleButton {
                        id: forgetRecentItem
                        visible: contextMenuWindow.recentFiles.length > 0
                        Layout.fillWidth: true
                        buttonRadius: Math.max(4, contextMenuCard.radius - 4)
                        horizontalPadding: 10
                        implicitWidth: forgetRecentContent.implicitWidth + horizontalPadding * 2
                        implicitHeight: 30
                        releaseAction: () => {
                            const csv = contextMenuWindow.currentAppKeysCsv;
                            contextMenuWindow.recentFiles = [];
                            root.closeContextMenu();
                            if (csv.length > 0) {
                                Quickshell.execDetached([
                                    "qdbus6", "org.kde.qs", "/bridge",
                                    "org.kde.qs.bridge.forgetRecentFiles", csv
                                ]);
                            }
                        }

                        contentItem: RowLayout {
                            id: forgetRecentContent
                            anchors {
                                verticalCenter: parent.verticalCenter
                                left: parent.left
                                right: parent.right
                                leftMargin: forgetRecentItem.horizontalPadding
                                rightMargin: forgetRecentItem.horizontalPadding
                            }
                            spacing: 8

                            MaterialSymbol {
                                iconSize: 16
                                text: "delete_sweep"
                            }

                            StyledText {
                                Layout.fillWidth: true
                                text: Translation.tr("Forget Recent Files")
                                font.pixelSize: Appearance.font.pixelSize.small
                            }
                        }
                    }

                    Rectangle {
                        visible: contextMenuWindow.recentFiles.length > 0
                        Layout.fillWidth: true
                        Layout.leftMargin: 6
                        Layout.rightMargin: 6
                        Layout.topMargin: 2
                        Layout.bottomMargin: 2
                        implicitHeight: 1
                        color: Appearance.colors.colLayer0Border
                    }

                    // Section 2: Actions header
                    Item {
                        Layout.fillWidth: true
                        implicitHeight: appHeaderLabel.implicitHeight + 8

                        StyledText {
                            id: appHeaderLabel
                            anchors {
                                left: parent.left
                                right: parent.right
                                verticalCenter: parent.verticalCenter
                                leftMargin: 10
                                rightMargin: 10
                            }
                            horizontalAlignment: Text.AlignHCenter
                            text: (contextMenuWindow.recentFiles.length > 0 || contextMenuCard.desktopActions.length > 0)
                                ? Translation.tr("Actions")
                                : contextMenuCard.appDisplayName
                            font.pixelSize: Appearance.font.pixelSize.smaller
                            font.weight: Font.Medium
                            color: Appearance.colors.colSubtext
                            elide: Text.ElideRight
                        }
                    }

                    Repeater {
                        id: desktopActionsRepeater
                        model: contextMenuCard.desktopActions

                        delegate: RippleButton {
                            id: actionItem
                            required property var modelData
                            readonly property string resolvedIcon: {
                                const iconName = String(actionItem.modelData?.icon ?? "").trim();
                                if (iconName.length === 0)
                                    return "";
                                if (iconName.startsWith("/") || iconName.startsWith("file://"))
                                    return iconName;
                                const p = Quickshell.iconPath(iconName, true);
                                return (p && p.length > 0 && !p.includes("image-missing")) ? p : "";
                            }

                            Layout.fillWidth: true
                            buttonRadius: Math.max(4, contextMenuCard.radius - 4)
                            horizontalPadding: 10
                            implicitWidth: actionContent.implicitWidth + horizontalPadding * 2
                            implicitHeight: 32
                            releaseAction: () => {
                                const act = actionItem.modelData;
                                root.closeContextMenu();
                                if (act && typeof act.execute === "function") {
                                    act.execute();
                                }
                            }

                            contentItem: RowLayout {
                                id: actionContent
                                anchors {
                                    verticalCenter: parent.verticalCenter
                                    left: parent.left
                                    right: parent.right
                                    leftMargin: actionItem.horizontalPadding
                                    rightMargin: actionItem.horizontalPadding
                                }
                                spacing: 8

                                Item {
                                    implicitWidth: 18
                                    implicitHeight: 18

                                    Image {
                                        anchors.fill: parent
                                        visible: actionItem.resolvedIcon.length > 0
                                        source: actionItem.resolvedIcon
                                        sourceSize: Qt.size(18, 18)
                                        fillMode: Image.PreserveAspectFit
                                        smooth: true
                                    }

                                    MaterialSymbol {
                                        anchors.centerIn: parent
                                        visible: actionItem.resolvedIcon.length === 0
                                        iconSize: 18
                                        text: "play_arrow"
                                    }
                                }

                                StyledText {
                                    Layout.fillWidth: true
                                    text: actionItem.modelData?.name ?? ""
                                    elide: Text.ElideRight
                                }
                            }
                        }
                    }

                    RippleButton {
                        id: launchMenuItem
                        visible: !contextMenuCard.hasNewWindowAction
                        Layout.fillWidth: true
                        buttonRadius: Math.max(4, contextMenuCard.radius - 4)
                        horizontalPadding: 10
                        implicitWidth: launchMenuContent.implicitWidth + horizontalPadding * 2
                        implicitHeight: 32
                        releaseAction: () => {
                            const btn = root.contextMenuButton;
                            root.closeContextMenu();
                            btn?.launchApp();
                        }

                        contentItem: RowLayout {
                            id: launchMenuContent
                            anchors {
                                verticalCenter: parent.verticalCenter
                                left: parent.left
                                right: parent.right
                                leftMargin: launchMenuItem.horizontalPadding
                                rightMargin: launchMenuItem.horizontalPadding
                            }
                            spacing: 8

                            MaterialSymbol {
                                iconSize: 18
                                text: contextMenuCard.hasRunningWindows ? "open_in_new" : "play_arrow"
                            }

                            StyledText {
                                Layout.fillWidth: true
                                text: contextMenuCard.hasRunningWindows
                                    ? Translation.tr("New Window")
                                    : Translation.tr("Launch")
                            }
                        }
                    }

                    // Section 3: Move to Desktop
                    RippleButton {
                        id: moveToDesktopMenuItem
                        visible: contextMenuCard.hasRunningWindows && contextMenuWindow.virtualDesktops.length > 1
                        Layout.fillWidth: true
                        buttonRadius: Math.max(4, contextMenuCard.radius - 4)
                        horizontalPadding: 10
                        implicitWidth: moveToDesktopContent.implicitWidth + horizontalPadding * 2
                        implicitHeight: 32
                        releaseAction: () => {
                            contextMenuWindow.activeSubmenu = (contextMenuWindow.activeSubmenu === "desktop") ? "" : "desktop";
                        }

                        contentItem: RowLayout {
                            id: moveToDesktopContent
                            anchors {
                                verticalCenter: parent.verticalCenter
                                left: parent.left
                                right: parent.right
                                leftMargin: moveToDesktopMenuItem.horizontalPadding
                                rightMargin: moveToDesktopMenuItem.horizontalPadding
                            }
                            spacing: 8

                            MaterialSymbol {
                                iconSize: 18
                                text: "grid_view"
                            }

                            StyledText {
                                Layout.fillWidth: true
                                text: Translation.tr("Move to Desktop")
                            }

                            MaterialSymbol {
                                iconSize: 18
                                text: contextMenuWindow.activeSubmenu === "desktop" ? "expand_more" : "chevron_right"
                                color: Appearance.colors.colSubtext
                            }
                        }
                    }

                    ColumnLayout {
                        id: desktopSubmenuColumn
                        visible: contextMenuCard.hasRunningWindows
                            && contextMenuWindow.virtualDesktops.length > 1
                            && contextMenuWindow.activeSubmenu === "desktop"
                        Layout.fillWidth: true
                        Layout.leftMargin: 16
                        spacing: 1

                        RippleButton {
                            id: allDesktopsItem
                            readonly property bool isChecked: Boolean(contextMenuCard.primaryToplevel?.onAllDesktops)
                            Layout.fillWidth: true
                            buttonRadius: Math.max(4, contextMenuCard.radius - 4)
                            horizontalPadding: 10
                            implicitWidth: allDesktopsContent.implicitWidth + horizontalPadding * 2
                            implicitHeight: 28
                            releaseAction: () => {
                                contextMenuWindow.runForAllWindows("moveToDesktop", 0);
                            }

                            contentItem: RowLayout {
                                id: allDesktopsContent
                                anchors {
                                    verticalCenter: parent.verticalCenter
                                    left: parent.left
                                    right: parent.right
                                    leftMargin: allDesktopsItem.horizontalPadding
                                    rightMargin: allDesktopsItem.horizontalPadding
                                }
                                spacing: 8

                                MaterialSymbol {
                                    iconSize: 16
                                    text: allDesktopsItem.isChecked ? "check" : "select_all"
                                    color: allDesktopsItem.isChecked ? Appearance.colors.colPrimary : Appearance.colors.colSubtext
                                }

                                StyledText {
                                    Layout.fillWidth: true
                                    text: Translation.tr("All Desktops")
                                    font.pixelSize: Appearance.font.pixelSize.small
                                }
                            }
                        }

                        Repeater {
                            id: desktopsRepeater
                            model: contextMenuWindow.virtualDesktops

                            delegate: RippleButton {
                                id: desktopEntryItem
                                required property var modelData
                                readonly property int desktopNum: Number(desktopEntryItem.modelData?.number ?? -1)
                                readonly property bool isChecked: !Boolean(contextMenuCard.primaryToplevel?.onAllDesktops)
                                    && Array.isArray(contextMenuCard.primaryToplevel?.desktops)
                                    && contextMenuCard.primaryToplevel.desktops.includes(desktopEntryItem.desktopNum)
                                Layout.fillWidth: true
                                buttonRadius: Math.max(4, contextMenuCard.radius - 4)
                                horizontalPadding: 10
                                implicitWidth: desktopEntryContent.implicitWidth + horizontalPadding * 2
                                implicitHeight: 28
                                releaseAction: () => {
                                    contextMenuWindow.runForAllWindows("moveToDesktop", desktopEntryItem.desktopNum);
                                }

                                contentItem: RowLayout {
                                    id: desktopEntryContent
                                    anchors {
                                        verticalCenter: parent.verticalCenter
                                        left: parent.left
                                        right: parent.right
                                        leftMargin: desktopEntryItem.horizontalPadding
                                        rightMargin: desktopEntryItem.horizontalPadding
                                    }
                                    spacing: 8

                                    MaterialSymbol {
                                        iconSize: 16
                                        text: desktopEntryItem.isChecked ? "check" : ""
                                        color: Appearance.colors.colPrimary
                                    }

                                    StyledText {
                                        Layout.fillWidth: true
                                        text: String(desktopEntryItem.modelData?.name ?? ("Desktop " + desktopEntryItem.desktopNum))
                                        font.pixelSize: Appearance.font.pixelSize.small
                                        elide: Text.ElideRight
                                    }
                                }
                            }
                        }
                    }

                    // Section 4: Pin / Unpin
                    RippleButton {
                        id: pinMenuItem
                        Layout.fillWidth: true
                        buttonRadius: Math.max(4, contextMenuCard.radius - 4)
                        horizontalPadding: 10
                        implicitWidth: pinMenuContent.implicitWidth + horizontalPadding * 2
                        implicitHeight: 32
                        releaseAction: () => {
                            const appId = root.contextMenuApp?.appId ?? "";
                            root.closeContextMenu();
                            if (appId) {
                                TaskbarApps.togglePin(appId);
                            }
                        }

                        contentItem: RowLayout {
                            id: pinMenuContent
                            anchors {
                                verticalCenter: parent.verticalCenter
                                left: parent.left
                                right: parent.right
                                leftMargin: pinMenuItem.horizontalPadding
                                rightMargin: pinMenuItem.horizontalPadding
                            }
                            spacing: 8

                            MaterialSymbol {
                                iconSize: 18
                                text: contextMenuCard.isAppPinned ? "keep_off" : "push_pin"
                            }

                            StyledText {
                                Layout.fillWidth: true
                                text: contextMenuCard.isAppPinned
                                    ? Translation.tr("Unpin from Dock")
                                    : Translation.tr("Pin to Dock")
                            }
                        }
                    }

                    // Section 5: More (Window actions)
                    RippleButton {
                        id: moreMenuItem
                        visible: contextMenuCard.hasRunningWindows
                        Layout.fillWidth: true
                        buttonRadius: Math.max(4, contextMenuCard.radius - 4)
                        horizontalPadding: 10
                        implicitWidth: moreMenuContent.implicitWidth + horizontalPadding * 2
                        implicitHeight: 32
                        releaseAction: () => {
                            contextMenuWindow.activeSubmenu = (contextMenuWindow.activeSubmenu === "more") ? "" : "more";
                        }

                        contentItem: RowLayout {
                            id: moreMenuContent
                            anchors {
                                verticalCenter: parent.verticalCenter
                                left: parent.left
                                right: parent.right
                                leftMargin: moreMenuItem.horizontalPadding
                                rightMargin: moreMenuItem.horizontalPadding
                            }
                            spacing: 8

                            MaterialSymbol {
                                iconSize: 18
                                text: "more_vert"
                            }

                            StyledText {
                                Layout.fillWidth: true
                                text: Translation.tr("More")
                            }

                            MaterialSymbol {
                                iconSize: 18
                                text: contextMenuWindow.activeSubmenu === "more" ? "expand_more" : "chevron_right"
                                color: Appearance.colors.colSubtext
                            }
                        }
                    }

                    ColumnLayout {
                        id: moreSubmenuColumn
                        visible: contextMenuCard.hasRunningWindows && contextMenuWindow.activeSubmenu === "more"
                        Layout.fillWidth: true
                        Layout.leftMargin: 16
                        spacing: 1

                        RippleButton {
                            id: minimizeMoreItem
                            readonly property bool isMinimized: Boolean(contextMenuCard.primaryToplevel?.minimized)
                            Layout.fillWidth: true
                            buttonRadius: Math.max(4, contextMenuCard.radius - 4)
                            horizontalPadding: 10
                            implicitWidth: minimizeMoreContent.implicitWidth + horizontalPadding * 2
                            implicitHeight: 28
                            releaseAction: () => {
                                contextMenuWindow.runForAllWindows("toggleMinimizeWindow");
                            }

                            contentItem: RowLayout {
                                id: minimizeMoreContent
                                anchors {
                                    verticalCenter: parent.verticalCenter
                                    left: parent.left
                                    right: parent.right
                                    leftMargin: minimizeMoreItem.horizontalPadding
                                    rightMargin: minimizeMoreItem.horizontalPadding
                                }
                                spacing: 8

                                MaterialSymbol {
                                    iconSize: 16
                                    text: minimizeMoreItem.isMinimized ? "open_in_full" : "remove"
                                }

                                StyledText {
                                    Layout.fillWidth: true
                                    text: minimizeMoreItem.isMinimized
                                        ? Translation.tr("Unminimize")
                                        : Translation.tr("Minimize")
                                    font.pixelSize: Appearance.font.pixelSize.small
                                }
                            }
                        }

                        RippleButton {
                            id: maximizeMoreItem
                            readonly property bool isMaximized: Boolean(contextMenuCard.primaryToplevel?.maximized)
                            Layout.fillWidth: true
                            buttonRadius: Math.max(4, contextMenuCard.radius - 4)
                            horizontalPadding: 10
                            implicitWidth: maximizeMoreContent.implicitWidth + horizontalPadding * 2
                            implicitHeight: 28
                            releaseAction: () => {
                                contextMenuWindow.runForAllWindows("toggleMaximizeWindow");
                            }

                            contentItem: RowLayout {
                                id: maximizeMoreContent
                                anchors {
                                    verticalCenter: parent.verticalCenter
                                    left: parent.left
                                    right: parent.right
                                    leftMargin: maximizeMoreItem.horizontalPadding
                                    rightMargin: maximizeMoreItem.horizontalPadding
                                }
                                spacing: 8

                                MaterialSymbol {
                                    iconSize: 16
                                    text: maximizeMoreItem.isMaximized ? "check" : "crop_square"
                                    color: maximizeMoreItem.isMaximized ? Appearance.colors.colPrimary : Appearance.colors.colOnLayer0
                                }

                                StyledText {
                                    Layout.fillWidth: true
                                    text: maximizeMoreItem.isMaximized
                                        ? Translation.tr("Restore")
                                        : Translation.tr("Maximize")
                                    font.pixelSize: Appearance.font.pixelSize.small
                                }
                            }
                        }

                        RippleButton {
                            id: keepAboveMoreItem
                            readonly property bool isChecked: Boolean(contextMenuCard.primaryToplevel?.keepAbove)
                            Layout.fillWidth: true
                            buttonRadius: Math.max(4, contextMenuCard.radius - 4)
                            horizontalPadding: 10
                            implicitWidth: keepAboveMoreContent.implicitWidth + horizontalPadding * 2
                            implicitHeight: 28
                            releaseAction: () => {
                                contextMenuWindow.runForAllWindows("toggleKeepAbove");
                            }

                            contentItem: RowLayout {
                                id: keepAboveMoreContent
                                anchors {
                                    verticalCenter: parent.verticalCenter
                                    left: parent.left
                                    right: parent.right
                                    leftMargin: keepAboveMoreItem.horizontalPadding
                                    rightMargin: keepAboveMoreItem.horizontalPadding
                                }
                                spacing: 8

                                MaterialSymbol {
                                    iconSize: 16
                                    text: keepAboveMoreItem.isChecked ? "check" : "vertical_align_top"
                                    color: keepAboveMoreItem.isChecked ? Appearance.colors.colPrimary : Appearance.colors.colOnLayer0
                                }

                                StyledText {
                                    Layout.fillWidth: true
                                    text: Translation.tr("Keep Above Others")
                                    font.pixelSize: Appearance.font.pixelSize.small
                                }
                            }
                        }

                        RippleButton {
                            id: keepBelowMoreItem
                            readonly property bool isChecked: Boolean(contextMenuCard.primaryToplevel?.keepBelow)
                            Layout.fillWidth: true
                            buttonRadius: Math.max(4, contextMenuCard.radius - 4)
                            horizontalPadding: 10
                            implicitWidth: keepBelowMoreContent.implicitWidth + horizontalPadding * 2
                            implicitHeight: 28
                            releaseAction: () => {
                                contextMenuWindow.runForAllWindows("toggleKeepBelow");
                            }

                            contentItem: RowLayout {
                                id: keepBelowMoreContent
                                anchors {
                                    verticalCenter: parent.verticalCenter
                                    left: parent.left
                                    right: parent.right
                                    leftMargin: keepBelowMoreItem.horizontalPadding
                                    rightMargin: keepBelowMoreItem.horizontalPadding
                                }
                                spacing: 8

                                MaterialSymbol {
                                    iconSize: 16
                                    text: keepBelowMoreItem.isChecked ? "check" : "vertical_align_bottom"
                                    color: keepBelowMoreItem.isChecked ? Appearance.colors.colPrimary : Appearance.colors.colOnLayer0
                                }

                                StyledText {
                                    Layout.fillWidth: true
                                    text: Translation.tr("Keep Below Others")
                                    font.pixelSize: Appearance.font.pixelSize.small
                                }
                            }
                        }

                        RippleButton {
                            id: fullscreenMoreItem
                            readonly property bool isChecked: Boolean(contextMenuCard.primaryToplevel?.fullscreen)
                            Layout.fillWidth: true
                            buttonRadius: Math.max(4, contextMenuCard.radius - 4)
                            horizontalPadding: 10
                            implicitWidth: fullscreenMoreContent.implicitWidth + horizontalPadding * 2
                            implicitHeight: 28
                            releaseAction: () => {
                                contextMenuWindow.runForAllWindows("toggleFullscreen");
                            }

                            contentItem: RowLayout {
                                id: fullscreenMoreContent
                                anchors {
                                    verticalCenter: parent.verticalCenter
                                    left: parent.left
                                    right: parent.right
                                    leftMargin: fullscreenMoreItem.horizontalPadding
                                    rightMargin: fullscreenMoreItem.horizontalPadding
                                }
                                spacing: 8

                                MaterialSymbol {
                                    iconSize: 16
                                    text: fullscreenMoreItem.isChecked ? "check" : "fullscreen"
                                    color: fullscreenMoreItem.isChecked ? Appearance.colors.colPrimary : Appearance.colors.colOnLayer0
                                }

                                StyledText {
                                    Layout.fillWidth: true
                                    text: Translation.tr("Fullscreen")
                                    font.pixelSize: Appearance.font.pixelSize.small
                                }
                            }
                        }
                    }

                    // Section 6: Close
                    Rectangle {
                        visible: contextMenuCard.hasRunningWindows
                        Layout.fillWidth: true
                        Layout.leftMargin: 6
                        Layout.rightMargin: 6
                        Layout.topMargin: 2
                        Layout.bottomMargin: 2
                        implicitHeight: 1
                        color: Appearance.colors.colLayer0Border
                    }

                    RippleButton {
                        id: closeMenuItem
                        Layout.fillWidth: true
                        visible: contextMenuCard.hasRunningWindows
                        buttonRadius: Math.max(4, contextMenuCard.radius - 4)
                        horizontalPadding: 10
                        implicitWidth: closeMenuContent.implicitWidth + horizontalPadding * 2
                        implicitHeight: 32
                        releaseAction: () => {
                            const tls = (root.contextMenuApp?.toplevels ?? []).slice();
                            root.closeContextMenu();
                            for (let i = 0; i < tls.length; i++) {
                                tls[i]?.close();
                            }
                        }

                        contentItem: RowLayout {
                            id: closeMenuContent
                            anchors {
                                verticalCenter: parent.verticalCenter
                                left: parent.left
                                right: parent.right
                                leftMargin: closeMenuItem.horizontalPadding
                                rightMargin: closeMenuItem.horizontalPadding
                            }
                            spacing: 8

                            MaterialSymbol {
                                iconSize: 18
                                text: "close"
                                color: Appearance.colors.colError
                            }

                            StyledText {
                                Layout.fillWidth: true
                                text: contextMenuCard.windowCount > 1
                                    ? Translation.tr("Close All Windows")
                                    : Translation.tr("Close Window")
                                color: Appearance.colors.colError
                            }
                        }
                    }
                }
            }
        }
    }
}