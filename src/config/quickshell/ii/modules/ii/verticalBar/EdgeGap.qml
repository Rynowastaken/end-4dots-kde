import QtQuick
import Quickshell
import Quickshell.Wayland

/**
 * Invisible, click-through strip that keeps maximized windows off one screen edge.
 */
PanelWindow {
    property real gap: 0

    color: "transparent"
    implicitWidth: 1
    implicitHeight: 1
    exclusiveZone: gap
    mask: Region {}
    WlrLayershell.namespace: "quickshell:windowGap"
    WlrLayershell.layer: WlrLayer.Background // Below the bar's layer, so that the bar itself isn't pushed
}
