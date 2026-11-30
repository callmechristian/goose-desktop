pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Shapes
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "Tier.js" as Tier
import "PersonLogic.js" as Person
import "GraphLogic.js" as Logic

// The relationship graph (CONTACTS-HUB.md 11.2): the person in the middle, their relations around them. A contact is a Rings
// mark (tier ring, photo or monogram) with name and relation underneath; a person who is not in your contacts has a dashed
// ring. Edges follow the legend: a solid ember line for family, a dashed ice line for friends and colleagues. Thin curves
// join related people to each other (second-degree links read from their cards: partner and kids). A click on a contact
// opens their profile; a person who is not a contact opens the relations picker. With no relations yet the usual kinds are
// ghost nodes around the middle that each start an "add a relation of this kind".
Item {
    id: gr
    property var graph: null
    property var tiers: []
    property var contacts: []
    property var schema: ({vocab: {}})
    property bool compact: false
    property string hoverId: ""
    signal contactRequested(string uid)
    signal fieldRequested(string key, string tab)

    readonly property bool empty: !graph || graph.empty
    readonly property real boxHeight: GooseMetrics.px(compact ? 290 : 312)
    readonly property var photoOf: {
        const found = {};
        for (const row of contacts) found[row.uid] = row.photo || "";
        return found;
    }
    readonly property var nodes: graph ? graph.nodes.map(node => Object.assign({}, node, {level: Tier.level(tiers, node.tier)})) : []
    readonly property var plan: Logic.layout(nodes, width, boxHeight - GooseMetrics.px(22))
    readonly property var ghostKinds: Logic.ghosts(width, boxHeight - GooseMetrics.px(10))
    readonly property color familyColor: "#F2803A"
    readonly property color friendColor: "#9AADB8"
    implicitHeight: boxHeight + GooseMetrics.px(34)
    objectName: "relationGraph"

    function nodeById(id) { for (const node of nodes) if (node.id === id) return node; return null; }
    function dump(): var {
        return {empty: empty, nodes: nodes.map(node => ({id: node.id, name: node.name, state: node.state, kind: node.kind, contact: node.contact,
            x: plan.pos[node.id] ? Math.round(plan.pos[node.id].x) : -1, y: plan.pos[node.id] ? Math.round(plan.pos[node.id].y) : -1})),
            edges: graph ? graph.edges.length : 0, second: graph ? graph.edges.filter(edge => edge.degree === 2).length : 0};
    }
    function open(node) {
        if (node.contact && node.uid) contactRequested(node.uid);
        else fieldRequested("relations", "");
    }

    // edges
    Item {
        id: edgeLayer
        visible: !gr.empty
        width: gr.width; height: gr.boxHeight
        Repeater {
            model: gr.graph ? gr.graph.edges.filter(edge => edge.degree === 2) : []
            delegate: Shape {
                id: second
                required property var modelData
                readonly property var a: gr.plan.pos[modelData.a]
                readonly property var b: gr.plan.pos[modelData.b]
                visible: !!a && !!b
                anchors.fill: parent
                preferredRendererType: Shape.CurveRenderer
                ShapePath {
                    strokeColor: P.rgba(second.modelData.style === "family" ? "#F2803A" : "#9AADB8", gr.hoverId === second.modelData.a || gr.hoverId === second.modelData.b ? 0.85 : 0.3)
                    strokeWidth: 1
                    fillColor: "transparent"
                    strokeStyle: second.modelData.style === "family" ? ShapePath.SolidLine : ShapePath.DashLine
                    dashPattern: [3, 3]
                    PathSvg { path: second.a && second.b ? Logic.arc(second.a, second.b, gr.plan.centre) : "" }
                }
            }
        }
        Repeater {
            model: gr.graph ? gr.graph.edges.filter(edge => edge.degree === 1) : []
            delegate: Item {
                id: first
                required property var modelData
                readonly property var b: gr.plan.pos[modelData.b]
                readonly property bool family: modelData.style === "family"
                readonly property color tone: family ? gr.familyColor : gr.friendColor
                visible: !!b
                anchors.fill: parent
                Shape {
                    anchors.fill: parent
                    preferredRendererType: Shape.CurveRenderer
                    ShapePath {
                        strokeColor: P.rgba(first.family ? "#F2803A" : "#9AADB8", first.family ? 0.85 : 0.6)
                        strokeWidth: first.modelData.kind === "partner" || first.modelData.kind === "spouse" ? 2 : 1.4
                        fillColor: "transparent"
                        strokeStyle: first.family ? ShapePath.SolidLine : ShapePath.DashLine
                        dashPattern: [4, 4]
                        startX: gr.plan.centre.x; startY: gr.plan.centre.y
                        PathLine { x: first.b ? first.b.x : 0; y: first.b ? first.b.y : 0 }
                    }
                }
                Rectangle {
                    readonly property var spot: first.b ? Logic.along(gr.plan.centre, first.b, 0.62) : ({x: 0, y: 0})
                    x: spot.x - width / 2; y: spot.y - height / 2
                    width: GooseMetrics.px(22); height: width; radius: width / 2
                    color: "#121517"; border.width: GooseMetrics.border; border.color: P.rgba(first.family ? "#F2803A" : "#9AADB8", 0.55)
                    PIcon { anchors.centerIn: parent; name: Person.entryOf(gr.schema, "relation_kinds", first.modelData.kind).icon || "users"; size: GooseMetrics.px(12); stroke: 2; color: first.tone }
                }
            }
        }
    }

    // nodes
    Repeater {
        model: gr.empty ? [] : gr.nodes
        delegate: Item {
            id: node
            required property var modelData
            readonly property var spot: gr.plan.pos[modelData.id] || ({x: 0, y: 0, size: 40})
            readonly property bool center: modelData.id === "self"
            readonly property bool above: !center && spot.y < gr.plan.centre.y - GooseMetrics.px(50)
            readonly property bool hovered: gr.hoverId === modelData.id
            x: spot.x - width / 2; y: spot.y - spot.size / 2
            width: Math.max(GooseMetrics.px(spot.size), GooseMetrics.px(86)); height: GooseMetrics.px(spot.size)
            objectName: center ? "graphSelf" : "graphNode_" + modelData.id
            ContactMark {
                id: mark
                anchors.horizontalCenter: parent.horizontalCenter
                width: GooseMetrics.px(node.spot.size); height: width; size: width
                name: node.modelData.state === "text" ? "" : node.modelData.name
                photo: node.modelData.uid ? (gr.photoOf[node.modelData.uid] || "") : ""
                kind: node.modelData.contact_kind || "person"
                tier: node.modelData.tier || ""
                tiers: gr.tiers
                forceDashed: !node.modelData.contact
                dim: node.modelData.archived || !node.modelData.contact
                scale: node.hovered ? 1.07 : 1
                Behavior on scale { NumberAnimation { duration: 90 } }
            }
            Text {
                visible: node.modelData.state === "text" || node.modelData.state === "removed"
                anchors.centerIn: mark
                text: Logic.shortName(node.modelData.name, 8).slice(0, 1).toUpperCase()
                color: P.subtle; font.family: Style.font; font.pixelSize: GooseMetrics.px(node.spot.size * 0.34); font.weight: Font.DemiBold
            }
            Column {
                visible: !node.center
                x: 0; width: parent.width
                y: node.above ? -implicitHeight - GooseMetrics.px(3) : mark.height + GooseMetrics.px(4)
                spacing: 0
                Text { width: parent.width; horizontalAlignment: Text.AlignHCenter; text: Logic.shortName(node.modelData.name, 13); color: node.modelData.contact ? P.text : P.muted; font.family: Style.font; font.pixelSize: GooseMetrics.px(12); font.weight: Font.DemiBold; elide: Text.ElideRight }
                Text { width: parent.width; horizontalAlignment: Text.AlignHCenter; text: node.modelData.label; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(8.5); font.weight: Font.DemiBold; font.letterSpacing: 0.7; font.capitalization: Font.AllUppercase; elide: Text.ElideRight }
            }
            MouseArea {
                anchors.fill: mark
                enabled: !node.center
                hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                onEntered: gr.hoverId = node.modelData.id
                onExited: if (gr.hoverId === node.modelData.id) gr.hoverId = ""
                onClicked: gr.open(node.modelData)
            }
        }
    }

    // nobody yet: the usual kinds as ghosts
    Item {
        visible: gr.empty && gr.graph !== null
        width: gr.width; height: gr.boxHeight
        Repeater {
            model: gr.empty ? gr.ghostKinds : []
            delegate: Shape {
                id: ghostEdge
                required property var modelData
                anchors.fill: parent
                preferredRendererType: Shape.CurveRenderer
                ShapePath {
                    strokeColor: P.rgba("#EEEAE4", 0.12); strokeWidth: 1; fillColor: "transparent"; strokeStyle: ShapePath.DashLine; dashPattern: [2, 5]
                    startX: gr.width / 2; startY: gr.boxHeight * 0.46
                    PathLine { x: ghostEdge.modelData.x; y: ghostEdge.modelData.y }
                }
            }
        }
        ContactMark {
            x: gr.width / 2 - width / 2; y: gr.boxHeight * 0.46 - height / 2
            size: GooseMetrics.px(70)
            name: gr.graph ? gr.graph.nodes[0].name : ""
            photo: gr.graph && gr.graph.nodes[0].uid ? (gr.photoOf[gr.graph.nodes[0].uid] || "") : ""
            tier: gr.graph ? gr.graph.nodes[0].tier : ""
            tiers: gr.tiers
        }
        Repeater {
            model: gr.empty ? gr.ghostKinds : []
            delegate: Item {
                id: ghost
                required property var modelData
                readonly property var entry: Person.entryOf(gr.schema, "relation_kinds", modelData.kind)
                x: modelData.x - width / 2; y: modelData.y - GooseMetrics.px(22)
                width: GooseMetrics.px(76); height: GooseMetrics.px(66)
                objectName: "graphGhost_" + modelData.kind
                Item {
                    id: ghostRing
                    width: GooseMetrics.px(44); height: width; anchors.horizontalCenter: parent.horizontalCenter
                    DashedRect { anchors.fill: parent; radius: width / 2; strokeWidth: 1.5; dash: P.rgba("#EEEAE4", 0.22); fill: ghostArea.containsMouse ? P.accentSoft : "transparent" }
                    PIcon { anchors.centerIn: parent; name: ghost.entry.icon || "user-round"; size: GooseMetrics.px(18); stroke: 1.6; color: ghostArea.containsMouse ? P.accentText : P.disabled }
                }
                Text { anchors.horizontalCenter: parent.horizontalCenter; y: ghostRing.height + GooseMetrics.px(5); text: ghost.entry.label; color: P.subtle; font.family: Style.font; font.pixelSize: GooseMetrics.px(12); font.weight: Font.DemiBold }
                MouseArea { id: ghostArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: gr.fieldRequested("relations", "add:" + ghost.modelData.kind) }
            }
        }
        AddChip {
            objectName: "add_relation"
            x: gr.width / 2 - width / 2; y: gr.boxHeight * 0.46 + GooseMetrics.px(44)
            label: "Add a relation"; hot: true; solid: true
            onClicked: gr.fieldRequested("relations", "add")
        }
    }

    // legend
    Row {
        y: gr.boxHeight + GooseMetrics.px(6)
        spacing: GooseMetrics.px(14)
        visible: !gr.empty
        Row { spacing: GooseMetrics.px(6); anchors.verticalCenter: parent.verticalCenter
            Rectangle { anchors.verticalCenter: parent.verticalCenter; width: GooseMetrics.px(16); height: 2; color: gr.familyColor }
            Text { text: "Family"; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.weight: Font.DemiBold; font.letterSpacing: 0.8; font.capitalization: Font.AllUppercase } }
        Row { spacing: GooseMetrics.px(6); anchors.verticalCenter: parent.verticalCenter
            Row { anchors.verticalCenter: parent.verticalCenter; spacing: 2; Repeater { model: 3; Rectangle { required property int index; width: GooseMetrics.px(4); height: 2; color: gr.friendColor } } }
            Text { text: "Friends in contacts"; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.weight: Font.DemiBold; font.letterSpacing: 0.8; font.capitalization: Font.AllUppercase } }
        Row { spacing: GooseMetrics.px(6); anchors.verticalCenter: parent.verticalCenter
            DashedRect { anchors.verticalCenter: parent.verticalCenter; width: GooseMetrics.px(12); height: width; radius: width / 2; strokeWidth: 1.6; dash: P.rgba("#EEEAE4", 0.4) }
            Text { text: "Not a contact"; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.weight: Font.DemiBold; font.letterSpacing: 0.8; font.capitalization: Font.AllUppercase } }
    }
    Text {
        visible: gr.empty && gr.graph !== null
        y: gr.boxHeight + GooseMetrics.px(6)
        text: "Who do they know in your contacts?"
        color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.weight: Font.DemiBold; font.letterSpacing: 0.8; font.capitalization: Font.AllUppercase
    }
}
