import qs.services
import qs.modules.common
import qs.modules.common.widgets
import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland

Item {
    id: root
    readonly property HyprlandMonitor monitor: Hyprland.monitorFor(root.QsWindow.window?.screen)
    readonly property Toplevel activeWindow: ToplevelManager.activeToplevel
    readonly property int effectiveActiveWorkspaceId: HyprlandData.isHyprland
        ? (monitor?.activeWorkspace?.id ?? 1)
        : (HyprlandData.activeWorkspace?.id ?? HyprlandData.kwinCurrentDesktop ?? 1)

    readonly property var activeKdeWindow: {
        if (HyprlandData.isHyprland) return null;
        const wins = HyprlandData.windowList || [];
        for (let i = 0; i < wins.length; ++i) {
            if (wins[i] && wins[i].activated && !wins[i].minimized) return wins[i];
        }
        return null;
    }

    property bool focusingThisMonitor: HyprlandData.isHyprland
        ? (HyprlandData.activeWorkspace?.monitor == monitor?.name)
        : true
    property var biggestWindow: HyprlandData.biggestWindowForWorkspace(effectiveActiveWorkspaceId)

    implicitWidth: colLayout.implicitWidth

    ColumnLayout {
        id: colLayout

        anchors.verticalCenter: parent.verticalCenter
        anchors.left: parent.left
        anchors.right: parent.right
        spacing: -4

        StyledText {
            Layout.fillWidth: true
            font.pixelSize: Appearance.font.pixelSize.smaller
            color: Appearance.colors.colSubtext
            elide: Text.ElideRight
            text: {
                if (!HyprlandData.isHyprland) {
                    return root.activeKdeWindow?.class
                        || root.activeKdeWindow?.initialClass
                        || root.biggestWindow?.class
                        || Translation.tr("Desktop");
                }
                return (root.focusingThisMonitor && root.activeWindow?.activated && root.biggestWindow)
                    ? root.activeWindow?.appId
                    : (root.biggestWindow?.class ?? Translation.tr("Desktop"));
            }
        }

        StyledText {
            Layout.fillWidth: true
            font.pixelSize: Appearance.font.pixelSize.small
            color: Appearance.colors.colOnLayer0
            elide: Text.ElideRight
            text: {
                if (!HyprlandData.isHyprland) {
                    return root.activeKdeWindow?.title
                        || root.biggestWindow?.title
                        || `${Translation.tr("Workspace")} ${root.effectiveActiveWorkspaceId}`;
                }
                return (root.focusingThisMonitor && root.activeWindow?.activated && root.biggestWindow)
                    ? root.activeWindow?.title
                    : (root.biggestWindow?.title ?? `${Translation.tr("Workspace")} ${root.effectiveActiveWorkspaceId}`);
            }
        }
    }
}