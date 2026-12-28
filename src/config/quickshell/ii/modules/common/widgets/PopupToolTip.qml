pragma ComponentBehavior: Bound
import qs.modules.common
import qs.modules.common.widgets
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell

Item {
    id: root
    property string text: ""
    property bool extraVisibleCondition: true
    property bool alternativeVisibleCondition: false
    property real horizontalPadding: 10
    property real verticalPadding: 5
    property real horizontalMargin: horizontalPadding
    property real verticalMargin: verticalPadding
    
    function updateAnchor() {
        tooltipLoader.item?.updatePopupAnchor();
    }

    readonly property bool internalVisibleCondition: (extraVisibleCondition && (parent.hovered === undefined || parent?.hovered)) || alternativeVisibleCondition
    property var anchorEdges: Edges.Top
    property var anchorGravity: anchorEdges

    property Item contentItem: StyledToolTipContent {
        id: contentItem
        anchors.centerIn: parent
        text: root.text
        shown: false
        Component.onCompleted: shown = true
        horizontalPadding: root.horizontalPadding
        verticalPadding: root.verticalPadding
    }

    Loader {
        id: tooltipLoader
        anchors.fill: parent
        active: root.internalVisibleCondition
        sourceComponent: PopupWindow {
            id: tooltipPopup
            visible: true

            function syncAnchorRect() {
                const win = root.QsWindow?.window;
                const target = root.parent;
                if (!win || !target)
                    return;
                const pos = root.QsWindow.mapFromItem(target, 0, 0);
                anchor.rect.x = Math.round(pos.x);
                anchor.rect.y = Math.round(pos.y);
                anchor.rect.width = Math.max(1, Math.round(target.width));
                anchor.rect.height = Math.max(1, Math.round(target.height));
            }

            function updatePopupAnchor() {
                if (!root.QsWindow?.window || !root.parent)
                    return;
                anchor.updateAnchor();
            }

            anchor {
                window: root.QsWindow?.window ?? null
                rect.x: 0
                rect.y: 0
                rect.width: 1
                rect.height: 1
                edges: root.anchorEdges
                gravity: root.anchorGravity
                adjustment: PopupAdjustment.Slide | PopupAdjustment.Flip
                onAnchoring: tooltipPopup.syncAnchorRect()
            }
            mask: Region {
                item: null
            }

            color: "transparent"
            implicitWidth: Math.max(1, root.contentItem.implicitWidth + root.horizontalMargin * 2)
            implicitHeight: Math.max(1, root.contentItem.implicitHeight + root.verticalMargin * 2)

            Component.onCompleted: tooltipPopup.updatePopupAnchor()

            data: [root.contentItem]
        }
    }
}