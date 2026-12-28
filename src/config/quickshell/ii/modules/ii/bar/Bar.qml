pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets

Scope {
    id: bar
    property bool showBarBackground: Config.options.bar.showBackground

    Variants {
        // For each monitor
        model: {
            const screens = Quickshell.screens;
            const list = Config.options.bar.screenList;
            if (!list || list.length === 0)
                return screens;
            return screens.filter(screen => list.includes(screen.name));
        }
        LazyLoader {
            id: barLoader
            active: (GlobalStates.barOpen || GlobalStates.overviewOpen) && !GlobalStates.screenLocked
            required property ShellScreen modelData
            component: PanelWindow { // Bar window
                id: barRoot
                screen: barLoader.modelData

                Timer {
                    id: showBarTimer
                    interval: (Config?.options.bar.autoHide.showWhenPressingSuper.delay ?? 100)
                    repeat: false
                    onTriggered: {
                        barRoot.superShow = true
                    }
                }
                Connections {
                    target: GlobalStates
                    function onSuperDownChanged() {
                        if (!Config?.options.bar.autoHide.showWhenPressingSuper.enable) return;
                        if (GlobalStates.superDown) showBarTimer.restart();
                        else {
                            showBarTimer.stop();
                            barRoot.superShow = false;
                        }
                    }
                }
                property bool superShow: false
                readonly property bool atBottom: Config.barAtBottom(barLoader.modelData)
                readonly property bool superReveal: superShow || GlobalStates.overviewOpen
                readonly property bool hasFullscreenWindow: HyprlandData.hasFullscreenOnScreen(barRoot.screen?.name ?? "")
                readonly property bool hasMaximizedWindow: HyprlandData.hasMaximizedOnScreen(barRoot.screen?.name ?? "")
                readonly property int effectiveCornerStyle: barRoot.hasMaximizedWindow ? 2 : Config.options.bar.cornerStyle
                readonly property real effectiveBarHeight: barRoot.effectiveCornerStyle == 1
                    ? (Appearance.sizes.baseBarHeight + Appearance.sizes.hyprlandGapsOut * 2)
                    : Appearance.sizes.baseBarHeight
                readonly property bool hideWhenFullscreen: (Config.options?.bar?.hideWhenFullscreen !== undefined)
                    ? Boolean(Config.options.bar.hideWhenFullscreen)
                    : (Config.options?.background?.hideWhenFullscreen ?? true)
                readonly property bool fullscreenHidden: hasFullscreenWindow && hideWhenFullscreen
                property bool mustShow: hoverRegion.containsMouse || superReveal
                readonly property bool barHidden: fullscreenHidden ? !superReveal : (Config?.options.bar.autoHide.enable && !mustShow)
                readonly property bool blurActive: Config.options.appearance.transparency.enable
                    && Config.options.bar.showBackground
                    && !barRoot.barHidden
                    && barRoot.visible
                property bool _blurRebinding: false
                property bool _pendingBlurRebind: false

                function scheduleBlurRefresh(forceRebind) {
                    if (forceRebind)
                        barRoot._pendingBlurRebind = true;
                    Qt.callLater(() => {
                        if (barBlurRegion)
                            barBlurRegion.changed();
                    });
                    blurRefreshTimer.restart();
                }

                Timer {
                    id: blurRefreshTimer
                    interval: Appearance.animation.elementMoveFast.duration + 60
                    repeat: false
                    onTriggered: {
                        if (!barRoot.blurActive) {
                            barRoot._pendingBlurRebind = false;
                            return;
                        }
                        if (barRoot._pendingBlurRebind) {
                            barRoot._pendingBlurRebind = false;
                            barRoot._blurRebinding = true;
                            Qt.callLater(() => {
                                barRoot._blurRebinding = false;
                                if (barBlurRegion)
                                    barBlurRegion.changed();
                            });
                        } else if (barBlurRegion) {
                            barBlurRegion.changed();
                        }
                    }
                }

                visible: !fullscreenHidden || superReveal
                exclusionMode: ExclusionMode.Ignore
                exclusiveZone: (fullscreenHidden || (Config?.options.bar.autoHide.enable && (!mustShow || !Config?.options.bar.autoHide.pushWindows))) ? 0 :
                    Appearance.sizes.baseBarHeight + (barRoot.effectiveCornerStyle == 1 ? Appearance.sizes.hyprlandGapsOut : 0)
                WlrLayershell.namespace: "quickshell:bar"
                WlrLayershell.layer: superReveal ? WlrLayer.Overlay : WlrLayer.Top
                implicitHeight: Appearance.sizes.barHeight + Appearance.rounding.screenRounding
                mask: Region {
                    item: barRoot.fullscreenHidden && !barRoot.superReveal ? null : hoverMaskRegion
                }
                color: "transparent"

                // KDE: Request compositor blur behind this layer shell surface.
                // Uses the org.kde.kwin.blur Wayland protocol via Quickshell's
                // BackgroundEffect attachment. When transparency is enabled this
                // prevents the rectangular fallback by giving KWin a proper blur
                // region that matches the bar's visible pill area.
                BackgroundEffect.blurRegion: Region {
                    id: barBlurRegion
                    item: (barRoot.blurActive && !barRoot._blurRebinding) ? barContent.backgroundItem : null
                    radius: Math.round(barContent.backgroundItem?.radius ?? 0)
                }

                // Positioning
                anchors {
                    top: !barRoot.atBottom
                    bottom: barRoot.atBottom
                    left: true
                    right: true
                }

                margins {
                    right: (Config.options.interactions.deadPixelWorkaround.enable && barRoot.anchors.right) * -1
                    bottom: (Config.options.interactions.deadPixelWorkaround.enable && barRoot.anchors.bottom) * -1
                }

                // Include in focus grab
                Component.onCompleted: {
                    GlobalFocusGrab.addPersistent(barRoot);
                    barRoot.scheduleBlurRefresh(true);
                }
                Component.onDestruction: {
                    GlobalFocusGrab.removePersistent(barRoot);
                }

                onHasMaximizedWindowChanged: barRoot.scheduleBlurRefresh(true)
                onEffectiveCornerStyleChanged: barRoot.scheduleBlurRefresh(true)
                onBarHiddenChanged: barRoot.scheduleBlurRefresh(true)
                onVisibleChanged: {
                    if (barRoot.visible)
                        barRoot.scheduleBlurRefresh(true);
                }
                onExclusiveZoneChanged: barRoot.scheduleBlurRefresh(true)

                Connections {
                    target: barContent.backgroundItem
                    ignoreUnknownSignals: true
                    function onXChanged() { barBlurRegion.changed(); }
                    function onYChanged() { barBlurRegion.changed(); }
                    function onWidthChanged() { barBlurRegion.changed(); }
                    function onHeightChanged() { barBlurRegion.changed(); }
                    function onRadiusChanged() { barBlurRegion.changed(); }
                }
                Connections {
                    target: barContent
                    ignoreUnknownSignals: true
                    function onXChanged() { barBlurRegion.changed(); }
                    function onYChanged() { barBlurRegion.changed(); }
                    function onWidthChanged() { barBlurRegion.changed(); }
                    function onHeightChanged() { barBlurRegion.changed(); }
                }
                Connections {
                    target: Config
                    ignoreUnknownSignals: true
                    function onReadyChanged() {
                        if (Config.ready)
                            barRoot.scheduleBlurRefresh(true);
                    }
                }
                Connections {
                    target: Config.options.appearance.transparency
                    ignoreUnknownSignals: true
                    function onEnableChanged() {
                        barRoot.scheduleBlurRefresh(true);
                    }
                }

                MouseArea  {
                    id: hoverRegion
                    hoverEnabled: !barRoot.fullscreenHidden
                    anchors {
                        fill: parent
                        rightMargin: (Config.options.interactions.deadPixelWorkaround.enable && barRoot.anchors.right) * 1
                        bottomMargin: (Config.options.interactions.deadPixelWorkaround.enable && barRoot.anchors.bottom) * 1
                    }

                    Item {
                        id: hoverMaskRegion
                        anchors {
                            fill: barContent
                            topMargin: -Config.options.bar.autoHide.hoverRegionWidth
                            bottomMargin: -Config.options.bar.autoHide.hoverRegionWidth
                        }
                    }

                    BarContent {
                        id: barContent
                        cornerStyle: barRoot.effectiveCornerStyle

                        implicitHeight: barRoot.effectiveBarHeight
                        Behavior on implicitHeight {
                            animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
                        }
                        anchors {
                            right: parent.right
                            left: parent.left
                            top: parent.top
                            bottom: undefined
                            topMargin: barRoot.barHidden ? -barRoot.effectiveBarHeight : 0
                            bottomMargin: (Config.options.interactions.deadPixelWorkaround.enable && barRoot.anchors.bottom) * -1
                            rightMargin: (Config.options.interactions.deadPixelWorkaround.enable && barRoot.anchors.right) * -1
                        }
                        Behavior on anchors.topMargin {
                            animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
                        }
                        Behavior on anchors.bottomMargin {
                            animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
                        }

                        states: State {
                            name: "bottom"
                            when: barRoot.atBottom
                            AnchorChanges {
                                target: barContent
                                anchors {
                                    right: parent.right
                                    left: parent.left
                                    top: undefined
                                    bottom: parent.bottom
                                }
                            }
                            PropertyChanges {
                                target: barContent
                                anchors.topMargin: 0
                                anchors.bottomMargin: barRoot.barHidden ? -barRoot.effectiveBarHeight : 0
                            }
                        }
                    }

                    // Round decorators
                    Loader {
                        id: roundDecorators
                        anchors {
                            left: parent.left
                            right: parent.right
                            top: barContent.bottom
                            bottom: undefined
                        }
                        height: Appearance.rounding.screenRounding
                        active: showBarBackground && barRoot.effectiveCornerStyle == 0 && !barRoot.barHidden // Hug

                        states: State {
                            name: "bottom"
                            when: barRoot.atBottom
                            AnchorChanges {
                                target: roundDecorators
                                anchors {
                                    right: parent.right
                                    left: parent.left
                                    top: undefined
                                    bottom: barContent.top
                                }
                            }
                        }

                        sourceComponent: Item {
                            implicitHeight: Appearance.rounding.screenRounding
                            RoundCorner {
                                id: leftCorner
                                anchors {
                                    top: parent.top
                                    bottom: parent.bottom
                                    left: parent.left
                                }

                                implicitSize: Appearance.rounding.screenRounding
                                color: showBarBackground ? Appearance.colors.colLayer0 : "transparent"

                                corner: RoundCorner.CornerEnum.TopLeft
                                states: State {
                                    name: "bottom"
                                    when: barRoot.atBottom
                                    PropertyChanges {
                                        leftCorner.corner: RoundCorner.CornerEnum.BottomLeft
                                    }
                                }
                            }
                            RoundCorner {
                                id: rightCorner
                                anchors {
                                    right: parent.right
                                    top: !barRoot.atBottom ? parent.top : undefined
                                    bottom: barRoot.atBottom ? parent.bottom : undefined
                                }
                                implicitSize: Appearance.rounding.screenRounding
                                color: showBarBackground ? Appearance.colors.colLayer0 : "transparent"

                                corner: RoundCorner.CornerEnum.TopRight
                                states: State {
                                    name: "bottom"
                                    when: barRoot.atBottom
                                    PropertyChanges {
                                        rightCorner.corner: RoundCorner.CornerEnum.BottomRight
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    IpcHandler {
        target: "bar"

        function toggle(): void {
            GlobalStates.barOpen = !GlobalStates.barOpen
        }

        function close(): void {
            GlobalStates.barOpen = false
        }

        function open(): void {
            GlobalStates.barOpen = true
        }
    }

    GlobalShortcut {
        name: "barToggle"
        description: "Toggles bar on press"

        onPressed: {
            GlobalStates.barOpen = !GlobalStates.barOpen;
        }
    }

    GlobalShortcut {
        name: "barOpen"
        description: "Opens bar on press"

        onPressed: {
            GlobalStates.barOpen = true;
        }
    }

    GlobalShortcut {
        name: "barClose"
        description: "Closes bar on press"

        onPressed: {
            GlobalStates.barOpen = false;
        }
    }
}