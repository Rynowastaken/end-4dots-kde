pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import Quickshell
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions

// Host closes its own overlay before the region selector opens. Recognition
// stays visible so the same button can stop it, in either search surface.
RowLayout {
    id: root
    objectName: "searchTools"
    spacing: 6
    signal regionSearchRequested()

    // IconToolbarButton normally derives its implicit width from its height
    // and fills a parent RowLayout. Nested in the dock header that feedback
    // let the toolbar consume nearly the entire menu. Size this self-contained
    // toolbar explicitly; both Overview and Applications use a 48 px row.
    readonly property int toolbarHeight: 48
    readonly property int buttonSize: toolbarHeight - 8
    readonly property int toolbarWidth: buttonSize * 2 + spacing + 4
    Layout.fillHeight: false
    Layout.fillWidth: false
    Layout.minimumWidth: toolbarWidth
    Layout.preferredWidth: toolbarWidth
    Layout.maximumWidth: toolbarWidth
    Layout.minimumHeight: toolbarHeight
    Layout.preferredHeight: toolbarHeight
    Layout.maximumHeight: toolbarHeight

    // Explicit constraints also work with Quickshell’s module loader.
    IconToolbarButton {
        implicitWidth: root.buttonSize
        implicitHeight: root.buttonSize
        Layout.fillWidth: false
        Layout.fillHeight: false
        Layout.minimumWidth: root.buttonSize
        Layout.preferredWidth: root.buttonSize
        Layout.maximumWidth: root.buttonSize
        Layout.minimumHeight: root.buttonSize
        Layout.preferredHeight: root.buttonSize
        Layout.maximumHeight: root.buttonSize
        Layout.topMargin: 4
        Layout.bottomMargin: 4
        objectName: "lensButton"
        onClicked: {
            root.regionSearchRequested();
            Quickshell.execDetached(["qs", "-p", Quickshell.shellPath(""), "ipc", "call", "region", "search"]);
        }
        text: "image_search"
        StyledToolTip {
            text: Translation.tr("Google Lens")
        }
    }

    IconToolbarButton {
        implicitWidth: root.buttonSize
        implicitHeight: root.buttonSize
        Layout.fillWidth: false
        Layout.fillHeight: false
        Layout.minimumWidth: root.buttonSize
        Layout.preferredWidth: root.buttonSize
        Layout.maximumWidth: root.buttonSize
        Layout.minimumHeight: root.buttonSize
        Layout.preferredHeight: root.buttonSize
        Layout.maximumHeight: root.buttonSize
        Layout.topMargin: 4
        Layout.bottomMargin: 4
        id: songRecButton
        objectName: "songRecognitionButton"
        Layout.rightMargin: 4
        toggled: SongRec.running
        onClicked: SongRec.toggleRunning()
        text: "music_cast"

        StyledToolTip {
            text: Translation.tr("Recognize music")
        }

        colText: toggled ? Appearance.colors.colOnPrimary : Appearance.colors.colOnSurfaceVariant
        background: MaterialShape {
            RotationAnimation on rotation {
                running: songRecButton.toggled
                duration: 12000
                easing.type: Easing.Linear
                loops: Animation.Infinite
                from: 0
                to: 360
            }
            shape: {
                if (songRecButton.down) {
                    return songRecButton.toggled ? MaterialShape.Shape.Circle : MaterialShape.Shape.Square
                } else {
                    return songRecButton.toggled ? MaterialShape.Shape.SoftBurst : MaterialShape.Shape.Circle
                }
            }
            color: {
                if (songRecButton.toggled) {
                    return songRecButton.hovered ? Appearance.colors.colPrimaryHover : Appearance.colors.colPrimary
                } else {
                    return songRecButton.hovered ? Appearance.colors.colSurfaceContainerHigh : ColorUtils.transparentize(Appearance.colors.colSurfaceContainerHigh)
                }
            }
            Behavior on color {
                animation: Appearance.animation.elementMoveFast.colorAnimation.createObject(this)
            }
        }
    }
}
