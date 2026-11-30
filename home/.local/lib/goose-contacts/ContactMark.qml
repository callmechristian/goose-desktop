import QtQuick
import "Tier.js" as Tier

// What stands for a contact in every view: a seven-segment tier ring around the avatar (segments lit =
// closeness), a dashed ring for a person without a tier, a rounded-square building tile for a business.
Item {
    id: mark
    property string name: ""
    property string photo: ""
    property string kind: "person"
    property string tier: ""
    property var tiers: []
    property real size: GooseMetrics.px(46)
    property real thickness: size >= GooseMetrics.px(100) ? Math.round(size * 0.07) : size >= GooseMetrics.px(40) ? GooseMetrics.px(4) : GooseMetrics.px(3)
    property bool dim: false
    property real fontScale: 0.38
    // A dashed ring even for a tiered person (the archive).
    property bool forceDashed: false
    readonly property bool business: kind === "business"
    readonly property int level: Tier.level(tiers, tier)
    readonly property color tierColor: Tier.color(tiers, tier)
    implicitWidth: size
    implicitHeight: size

    BizTile {
        visible: mark.business
        anchors.fill: parent
        size: mark.size
        photo: mark.photo
    }
    TierRing {
        visible: !mark.business
        anchors.fill: parent
        size: mark.size
        thickness: mark.thickness
        segments: Tier.segments(mark.tiers)
        level: mark.level
        color: mark.tierColor
        dashed: mark.forceDashed || mark.level === 0
        Avatar {
            anchors.fill: parent
            name: mark.name
            photo: mark.photo
            size: parent.width
            dim: mark.dim
            fontScale: mark.fontScale
        }
    }
}
