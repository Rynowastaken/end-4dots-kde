pragma ComponentBehavior: Bound
import qs
import qs.services
import qs.modules.common
import qs.modules.common.functions
import qs.modules.common.widgets
import Qt5Compat.GraphicalEffects
import QtQuick
import Quickshell
import org.kde.pipewire as PipeWire
import org.kde.taskmanager as TaskManager

/**
 * A window in the overview: a live preview, or just its icon when minimized or when there's nothing to show yet.
 */
Item {
    id: root
    property var windowData
    property bool hovered: false
    property bool pressed: false
    property bool compact: false // Icon only
    property bool centerIcon: true
    property real radius: 6
    property real topLeftRadius: radius
    property real topRightRadius: radius
    property real bottomLeftRadius: radius
    property real bottomRightRadius: radius

    readonly property bool hasPreview: previewLoader.item?.hasContent ?? false
    readonly property real iconSize: compact ? Math.min(width, height) * 0.75
        : Math.max(20, Math.min(width, height) * (hasPreview ? 0.25 : 0.4))

    readonly property string iconPath: {
        const bridgePath = String(windowData?.iconPath ?? "");
        if (bridgePath.startsWith("/")) return "file://" + bridgePath;
        if (bridgePath.length > 0) return bridgePath;
        return Quickshell.iconPath(AppSearch.guessIcon(windowData?.class), "image-missing");
    }

    Rectangle { // Shown until the preview arrives
        anchors.fill: parent
        topLeftRadius: root.topLeftRadius
        topRightRadius: root.topRightRadius
        bottomLeftRadius: root.bottomLeftRadius
        bottomRightRadius: root.bottomRightRadius
        visible: !root.hasPreview
        color: root.compact ? Appearance.colors.colLayer2 : Appearance.colors.colSurfaceContainerHighest
    }

    Loader {
        id: previewLoader
        anchors.fill: parent
        active: !root.compact && !HyprlandData.isHyprland && Boolean(root.windowData?.address)
        opacity: root.hasPreview ? 1 : 0
        Behavior on opacity {
            animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
        }
        sourceComponent: Item {
            readonly property bool hasContent: stream.nodeId > 0 && stream.ready && stream.streamSize.width > 1 && stream.streamSize.height > 1

            TaskManager.ScreencastingRequest {
                id: streamRequest
                uuid: String(root.windowData?.address ?? "")
            }
            PipeWire.PipeWireSourceItem {
                id: stream
                anchors.fill: parent
                nodeId: streamRequest.nodeId
                allowDmaBuf: true
                layer.enabled: parent.hasContent && width > 1 && height > 1
                layer.textureSize: Qt.size(Math.round(width * 3), Math.round(height * 3)) // Larger and mipmapped, for smooth downscaling
                layer.mipmap: true
                layer.smooth: true
                layer.effect: OpacityMask {
                    maskSource: Rectangle {
                        width: Math.max(1, stream.width)
                        height: Math.max(1, stream.height)
                        topLeftRadius: root.topLeftRadius
                        topRightRadius: root.topRightRadius
                        bottomLeftRadius: root.bottomLeftRadius
                        bottomRightRadius: root.bottomRightRadius
                    }
                }
            }
        }
    }

    Rectangle { // Hover/press tint and outline
        anchors.fill: parent
        topLeftRadius: root.topLeftRadius
        topRightRadius: root.topRightRadius
        bottomLeftRadius: root.bottomLeftRadius
        bottomRightRadius: root.bottomRightRadius
        color: root.pressed ? ColorUtils.transparentize(Appearance.colors.colLayer2Active, 0.5)
            : root.hovered ? ColorUtils.transparentize(Appearance.colors.colLayer2Hover, 0.7)
            : "transparent"
        border.width: 1
        border.color: root.hovered ? Appearance.colors.colPrimary : ColorUtils.transparentize(Appearance.m3colors.m3outline, 0.7)
    }

    StyledImage {
        id: windowIcon
        readonly property bool centered: root.compact || root.centerIcon || !root.hasPreview
        x: centered ? (root.width - width) / 2 : root.width - width - 6
        y: centered ? (root.height - height) / 2 : root.height - height - 6
        width: root.iconSize
        height: root.iconSize
        sourceSize: Qt.size(64, 64)
        mipmap: true
        source: root.iconPath
    }
}
