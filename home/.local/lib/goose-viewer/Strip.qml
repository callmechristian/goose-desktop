pragma ComponentBehavior: Bound
import QtQuick
import "Logic.js" as Logic
import "style"

// The strip of the folder's photos at the bottom: small thumbnails (decoded at their own size, only
// for the ones near the viewport, because a ListView builds just what it shows plus a little), the
// current one outlined in Ember. A click goes to that photo.
Item {
    id: strip

    property var paths: []
    property var revisions: ({})            // path -> revision (Logic.fileUrl)
    property int current: 0
    readonly property int thumbWidth: GooseMetrics.px(64)
    readonly property int thumbHeight: GooseMetrics.px(44)
    readonly property int gap: Theme.space(1.5)
    property real maxWidth: 800

    signal picked(int index)

    implicitWidth: Math.min(maxWidth, list.contentWidth + 2 * Theme.s2)
    implicitHeight: thumbHeight + 2 * Theme.s2 + Theme.s1

    onCurrentChanged: center()
    onPathsChanged: Qt.callLater(center)
    function center() {
        if (list.count > 0 && current >= 0 && current < list.count)
            list.positionViewAtIndex(current, ListView.Center);
    }

    Rectangle {
        anchors.fill: parent
        radius: Theme.radiusMd
        color: Theme.alpha(Theme.surface, 0.92)
    }
    ListView {
        id: list
        anchors.fill: parent
        anchors.leftMargin: Theme.s2
        anchors.rightMargin: Theme.s2
        orientation: ListView.Horizontal
        spacing: strip.gap
        clip: true
        model: strip.paths
        cacheBuffer: (strip.thumbWidth + strip.gap) * 4
        boundsBehavior: Flickable.StopAtBounds
        activeFocusOnTab: false
        Accessible.role: Accessible.List
        Accessible.name: "Photos in this folder"

        delegate: Item {
            id: cell
            required property int index
            required property string modelData
            readonly property bool shown: index === strip.current
            width: strip.thumbWidth
            height: list.height
            Accessible.role: Accessible.Button
            Accessible.name: Logic.baseName(modelData) + (shown ? ", shown" : "")
            Accessible.onPressAction: strip.picked(index)

            Image {
                id: thumb
                anchors.centerIn: parent
                width: strip.thumbWidth
                height: strip.thumbHeight
                source: Logic.fileUrl(cell.modelData, strip.revisions[cell.modelData])
                sourceSize: Qt.size(strip.thumbWidth * 2, strip.thumbHeight * 2)
                fillMode: Image.PreserveAspectCrop
                asynchronous: true
                autoTransform: true
                cache: true
                opacity: cell.shown || hover.hovered ? 1 : 0.72
                Behavior on opacity {
                    enabled: Theme.motion
                    NumberAnimation { duration: Theme.durFast }
                }
            }
            Rectangle {
                anchors.centerIn: parent
                width: strip.thumbWidth
                height: strip.thumbHeight
                color: thumb.status === Image.Ready ? Theme.clear : Theme.raised
                z: -1
            }
            Rectangle {
                anchors.centerIn: parent
                width: strip.thumbWidth + Theme.s1
                height: strip.thumbHeight + Theme.s1
                radius: Theme.radiusSm
                color: Theme.clear
                border.width: cell.shown ? Theme.focusWidth : 0
                border.color: Theme.accent
            }
            TapHandler {
                onTapped: strip.picked(cell.index)
            }
            HoverHandler {
                id: hover
            }
        }
    }
}
