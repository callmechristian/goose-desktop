import QtQuick
import "style"

// A row's shape while its data loads, in a GooseRowGroup: an icon tile and two
// lines (their lengths vary with `line`, so a column of them reads like rows),
// plus a trailing control's shape when trailingWidth is set (a switch: 36).
//     Repeater { model: 4; delegate: SkeletonRow { required property int index; line: index } }
Item {
 id: root
 property int line: 0
 property real trailingWidth: 0
 readonly property var titleWidths: [140, 112, 168, 124, 152]
 readonly property var detailWidths: [220, 184, 236, 168, 204]

 width: parent ? parent.width : 0
 implicitHeight: Theme.rowHeight + Theme.s3
 Accessible.ignored: true

 GooseSkeleton {
  x: Theme.s4
  anchors.verticalCenter: parent.verticalCenter
  width: Theme.controlSm
  height: width
  radius: Theme.radiusMd
 }
 Column {
  x: Theme.s4 + Theme.controlSm + Theme.s3
  anchors.verticalCenter: parent.verticalCenter
  spacing: Theme.s2
  GooseSkeleton { width: GooseMetrics.px(root.titleWidths[root.line % root.titleWidths.length]); height: Theme.s3 }
  GooseSkeleton { width: GooseMetrics.px(root.detailWidths[root.line % root.detailWidths.length]); height: Theme.s2 }
 }
 GooseSkeleton {
  visible: root.trailingWidth > 0
  x: parent.width - width - Theme.s4
  anchors.verticalCenter: parent.verticalCenter
  width: root.trailingWidth
  height: GooseMetrics.px(20)
  radius: height / 2
 }
}
