import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Qt5Compat.GraphicalEffects
import qs.services
import qs.modules.common
import qs.modules.common.functions
import qs.modules.waffle.looks
import qs.modules.waffle.bar
import Quickshell
import Quickshell.Wayland

Button {
    id: root

    required property var toplevel
    property real previewWidthConstraint: 200
    property real previewHeightConstraint: 110
    padding: 5
    Layout.fillHeight: true

    signal activated()

    readonly property bool isKdeProxy: Boolean(toplevel?.isKdeProxy ?? toplevel?.isKwinWrapper ?? false)
    readonly property var captureTarget: toplevel?.waylandToplevel ?? toplevel?.captureSource ?? (!isKdeProxy ? toplevel : null)
    readonly property bool hasLivePreview: Boolean(captureTarget) && Boolean(screencopyLoader.item?.hasContent) && (screencopyLoader.item?.width ?? 0) > 1 && (screencopyLoader.item?.height ?? 0) > 1
    readonly property bool isActive: Boolean(toplevel?.activated) && !Boolean(toplevel?.minimized)
    readonly property bool isMinimized: Boolean(toplevel?.minimized)
    readonly property string stateLabel: isMinimized ? "Minimized" : (isActive ? "Active" : "")

    onClicked: {
        root.toplevel?.activate();
        root.activated();
    }

    background: Rectangle {
        id: background
        radius: Looks.radius.medium
        color: root.down ? Looks.colors.bg2Active : (root.hovered ? Looks.colors.bg2Hover : ColorUtils.transparentize(Looks.colors.bg2))
        Behavior on color {
            animation: Looks.transition.color.createObject(this)
        }
    }

    contentItem: ColumnLayout {
        id: contentItem
        anchors.fill: parent
        anchors.margins: root.padding
        spacing: 5

        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: false
            spacing: 8

            WAppIcon {
                id: appIcon
                Layout.leftMargin: Looks.radius.large - root.padding + 2
                Layout.alignment: Qt.AlignVCenter
                iconName: AppSearch.guessIcon(root.toplevel?.appId ?? "")
                implicitSize: 16
            }

            Item {
                id: appTitleContainer
                Layout.fillWidth: true
                Layout.fillHeight: true
                implicitHeight: closeButton.implicitHeight // Enforce height, because closeButton doesn't contribute when it's invisible
                WText {
                    id: appTitleText
                    anchors.fill: parent
                    text: root.toplevel?.title || root.toplevel?.appId || ""
                    elide: Text.ElideRight
                    font.pixelSize: Looks.font.pixelSize.large
                    font.weight: Looks.font.weight.thin
                    color: Looks.colors.fg1
                }
            }

            WindowCloseButton {
                id: closeButton
            }
        }

        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.margins: Looks.radius.large - root.padding
            Layout.topMargin: 0
            implicitWidth: root.hasLivePreview ? Math.max(screencopyLoader.item?.implicitWidth ?? 0, 120) : root.previewWidthConstraint
            implicitHeight: root.hasLivePreview ? (screencopyLoader.item?.implicitHeight ?? root.previewHeightConstraint) : root.previewHeightConstraint

            // Clean fallback card when ScreencopyView cannot capture a frame on KDE Wayland
            Rectangle {
                anchors.fill: parent
                visible: !root.hasLivePreview
                radius: Looks.radius.medium
                color: Looks.colors.bg2
                border.width: root.isActive ? 1.5 : 1
                border.color: root.isActive ? Looks.colors.accent : ColorUtils.transparentize(Looks.colors.fg1, 0.85)

                ColumnLayout {
                    anchors.centerIn: parent
                    spacing: 6

                    WAppIcon {
                        Layout.alignment: Qt.AlignHCenter
                        iconName: AppSearch.guessIcon(root.toplevel?.appId ?? "")
                        implicitSize: 38
                        opacity: root.isMinimized ? 0.55 : 0.95
                    }

                    WText {
                        visible: root.stateLabel.length > 0
                        Layout.alignment: Qt.AlignHCenter
                        text: root.stateLabel
                        font.pixelSize: Looks.font.pixelSize.small
                        color: root.isActive ? Looks.colors.accent : Looks.colors.fg1
                        opacity: root.isActive ? 1.0 : 0.7
                    }
                }
            }

            Loader {
                id: screencopyLoader
                active: root.visible && root.captureTarget !== null
                visible: root.hasLivePreview
                anchors.centerIn: parent
                sourceComponent: ScreencopyView {
                    id: screencopyView
                    captureSource: root.captureTarget
                    live: true
                    paintCursor: true
                    constraintSize: Qt.size(root.previewWidthConstraint, root.previewHeightConstraint)
                }
            }
        }
    }

    component WindowCloseButton: CloseButton {
        visible: root.hovered
        Layout.leftMargin: 4
        implicitHeight: 30
        implicitWidth: 30
        radius: Looks.radius.large - root.padding
        onClicked: {
            root.toplevel?.close();
        }
    }
}
