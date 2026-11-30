pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import QtQuick.Shapes
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "WorldLogic.js" as World

// The World panel's body (CONTACTS-HUB.md 11.2): the offline world map with the countries they live in, are from, visited and
// want to visit tinted, a "Europe · zoom" inset when any of those are European, and the visited / wish-list flags underneath.
// The shapes are Natural Earth country outlines (world_map.json, backend op `world-map`); everything is drawn from that data
// with one dim land layer plus one shape per tinted country, so it stays cheap. Hovering a country names it; a click on a
// country cycles visited, wish list, none (or opens the country picker for where they live / are from).
Item {
    id: wm
    property var mapData: null           // the `world-map` op: {map: {width, height, countries, points}, europe: {box, codes}}
    property var profile: ({})
    property var contact: null
    property var schema: ({reference: {countries: []}})
    property bool compact: false
    signal fieldRequested(string key, string tab)
    signal countryClicked(string code)

    readonly property var geo: mapData ? mapData.map : null
    readonly property var europe: mapData ? mapData.europe : null
    readonly property var roles: World.roles(profile)
    readonly property var counts: World.counts(roles)
    readonly property bool sparse: Object.keys(roles).length === 0
    readonly property var names: {
        const found = {};
        for (const row of (schema.reference ? schema.reference.countries : [])) found[row.code] = row;
        return found;
    }
    readonly property var visited: (profile.travel || []).filter(item => item.role === "visited")
    readonly property var wish: (profile.travel || []).filter(item => item.role === "wish")
    readonly property string landPath: geo ? World.allPath(geo) : ""
    readonly property bool showInset: europe !== null && (sparse || World.anyEuropean(Object.keys(roles), europe))
    readonly property real side: GooseMetrics.px(262)
    readonly property real mapW: compact || !showInset ? width : width - side - GooseMetrics.px(18)
    readonly property real mapH: geo ? mapW * geo.height / geo.width : GooseMetrics.px(220)
    property string hoverCode: ""
    property point hoverAt: Qt.point(0, 0)
    implicitHeight: compact ? mapH + sideCol.implicitHeight + GooseMetrics.px(54) : Math.max(mapH + GooseMetrics.px(30), sideCol.implicitHeight)
    objectName: "worldMap"

    function nameOf(code) { return names[code] ? names[code].name : code; }
    function flagOf(code) { return names[code] ? names[code].flag : ""; }
    function colorOf(role) { return World.COLORS[role] || "#9AADB8"; }
    function cityOf(role) {
        if (!contact) return "";
        if (role === "home") return (contact.addresses || []).map(a => a.city).filter(c => c && c.length)[0] || "";
        return contact.birthplace || "";
    }
    function roleLabel(role) { return role === "home" ? "Lives here" : role === "origin" ? "From here" : role === "visited" ? "Visited" : role === "wish" ? "Wish list" : ""; }
    function dump(): var {
        return {sparse: sparse, counts: counts, inset: showInset, hover: hoverCode, visited: visited.map(item => item.code), wish: wish.map(item => item.code),
            roles: roles, loaded: geo !== null, tinted: Object.keys(roles).filter(code => geo && (geo.countries[code] || (geo.points && geo.points[code])))};
    }

    // One drawing of the map: the whole land layer dim, tinted countries over it, dots for the countries too small for a shape.
    // view = [x0, y0, x1, y1] in map units; pixels per unit follows from the item's width.
    component MapCanvas: Item {
        id: canvas
        property var view: [0, 0, 2000, 1000]
        property bool inset: false
        property bool interactive: true
        readonly property real k: width / Math.max(1, view[2] - view[0])
        height: (view[3] - view[1]) * k
        clip: true
        function mapPoint(px, py) { return Qt.point(px / k + view[0], py / k + view[1]); }
        function pixel(spot) { return Qt.point((spot[0] - view[0]) * k, (spot[1] - view[1]) * k); }
        Rectangle { anchors.fill: parent; radius: canvas.inset ? GooseMetrics.px(10) : 0; color: canvas.inset ? "#0E1012" : "transparent"; border.width: canvas.inset ? GooseMetrics.border : 0; border.color: P.line }
        Item {
            id: plane
            visible: wm.geo !== null
            x: -canvas.view[0] * canvas.k; y: -canvas.view[1] * canvas.k
            width: wm.geo ? wm.geo.width : 1; height: wm.geo ? wm.geo.height : 1
            scale: canvas.k
            transformOrigin: Item.TopLeft
            Shape {
                anchors.fill: parent
                preferredRendererType: Shape.GeometryRenderer
                ShapePath {
                    fillColor: wm.sparse && !canvas.inset ? "#1B2024" : "#232A2F"
                    strokeColor: "#343C43"
                    strokeWidth: 0.9 / canvas.k
                    fillRule: ShapePath.OddEvenFill
                    PathSvg { path: wm.landPath }
                }
            }
            Repeater {
                model: wm.geo ? Object.keys(wm.roles).filter(code => wm.geo.countries[code]) : []
                delegate: Shape {
                    id: tint
                    required property string modelData
                    readonly property string role: wm.roles[modelData]
                    readonly property color tone: wm.colorOf(role)
                    anchors.fill: parent
                    preferredRendererType: Shape.GeometryRenderer
                    objectName: canvas.inset ? "" : "tint_" + modelData
                    ShapePath {
                        fillColor: tint.role === "wish" ? P.rgba(tint.tone, 0.1) : P.rgba(tint.tone, tint.role === "visited" ? 0.55 : 0.85)
                        strokeColor: tint.tone
                        strokeWidth: (tint.role === "wish" ? 1.5 : 0.9) / canvas.k
                        strokeStyle: tint.role === "wish" ? ShapePath.DashLine : ShapePath.SolidLine
                        dashPattern: [3, 2]
                        PathSvg { path: wm.geo.countries[tint.modelData].d }
                    }
                }
            }
            Shape {
                visible: wm.hoverCode.length > 0 && wm.geo !== null && !!wm.geo.countries[wm.hoverCode]
                anchors.fill: parent
                preferredRendererType: Shape.GeometryRenderer
                ShapePath {
                    fillColor: P.rgba("#EEEAE4", 0.12); strokeColor: P.rgba("#EEEAE4", 0.65); strokeWidth: 1.2 / canvas.k
                    PathSvg { path: wm.geo && wm.geo.countries[wm.hoverCode] ? wm.geo.countries[wm.hoverCode].d : "" }
                }
            }
        }
        // dots for tiny countries and pins at home / origin (pixel sizes, so they do not scale)
        Repeater {
            model: wm.geo ? Object.keys(wm.roles) : []
            delegate: Item {
                id: pin
                required property string modelData
                readonly property string role: wm.roles[modelData]
                readonly property var spot: wm.geo ? World.spot(wm.geo, modelData) : null
                readonly property bool shaped: wm.geo !== null && !!wm.geo.countries[modelData]
                readonly property point at: spot ? canvas.pixel(spot) : Qt.point(-100, -100)
                readonly property bool major: role === "home" || role === "origin"
                visible: !!spot && (major || !shaped) && at.x > 0 && at.x < canvas.width && at.y > 0 && at.y < canvas.height
                x: at.x; y: at.y
                objectName: canvas.inset ? "" : "country_" + modelData
                width: 1; height: 1
                Rectangle {
                    x: -width / 2; y: -height / 2
                    width: GooseMetrics.px(pin.major ? 9 : 7); height: width; radius: width / 2
                    color: pin.major ? "#121517" : P.rgba(wm.colorOf(pin.role), 0.9)
                    border.width: pin.major ? 2 : 1; border.color: wm.colorOf(pin.role)
                }
                Rectangle {
                    visible: canvas.inset && pin.major && wm.cityOf(pin.role).length > 0
                    x: pin.role === "home" || pin.at.x + width + GooseMetrics.px(10) > canvas.width ? -width - GooseMetrics.px(7) : GooseMetrics.px(7)
                    y: pin.role === "home" ? -GooseMetrics.px(19) : GooseMetrics.px(2)
                    width: pinLabel.implicitWidth + GooseMetrics.px(10); height: GooseMetrics.px(16); radius: GooseMetrics.px(5)
                    color: P.rgba("#0E1012", 0.88)
                    Text {
                        id: pinLabel
                        anchors.centerIn: parent
                        text: wm.cityOf(pin.role)
                        color: wm.colorOf(pin.role); font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.weight: Font.Bold; font.letterSpacing: 0.6; font.capitalization: Font.AllUppercase
                    }
                }
            }
        }
        MouseArea {
            anchors.fill: parent
            enabled: canvas.interactive && wm.geo !== null
            hoverEnabled: true
            cursorShape: wm.hoverCode.length ? Qt.PointingHandCursor : Qt.ArrowCursor
            onPositionChanged: mouse => {
                const spot = canvas.mapPoint(mouse.x, mouse.y);
                wm.hoverCode = World.hit(wm.geo, spot.x, spot.y);
                wm.hoverAt = mapToItem(wm, mouse.x, mouse.y);
            }
            onExited: wm.hoverCode = ""
            onClicked: mouse => {
                const spot = canvas.mapPoint(mouse.x, mouse.y);
                const code = World.hit(wm.geo, spot.x, spot.y);
                if (code.length) wm.countryClicked(code);
            }
        }
    }
    component FlagTile: Rectangle {
        id: tile
        property string code: ""
        property bool dashed: false
        implicitWidth: GooseMetrics.px(36); implicitHeight: GooseMetrics.px(28)
        radius: GooseMetrics.px(8)
        color: tileArea.containsMouse ? P.controlHover : P.control
        border.width: dashed ? 0 : GooseMetrics.border; border.color: P.line
        DashedRect { visible: tile.dashed; anchors.fill: parent; radius: tile.radius; dash: P.rgba("#9AADB8", 0.5) }
        Text { anchors.centerIn: parent; text: wm.flagOf(tile.code); font.family: "Noto Color Emoji"; font.pixelSize: GooseMetrics.px(18) }
        MouseArea { id: tileArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
            onClicked: wm.fieldRequested("travel", "")
            onEntered: { wm.hoverCode = tile.code; wm.hoverAt = tile.mapToItem(wm, tile.width / 2, tile.height); }
            onExited: wm.hoverCode = "" }
    }
    component SmallLabel: Row {
        id: label
        property string text: ""
        spacing: GooseMetrics.px(8)
        width: parent ? parent.width : implicitWidth
        Text { id: labelText; anchors.verticalCenter: parent.verticalCenter; text: label.text; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.weight: Font.DemiBold; font.letterSpacing: 1.2; font.capitalization: Font.AllUppercase }
        Rectangle { anchors.verticalCenter: parent.verticalCenter; width: Math.max(0, label.width - labelText.width - GooseMetrics.px(8)); height: GooseMetrics.border; color: P.line }
    }

    // the world
    Item {
        id: mapBox
        x: 0; y: 0
        width: wm.mapW; height: wm.mapH + GooseMetrics.px(wm.compact ? 46 : 30)
        MapCanvas {
            id: mainMap
            objectName: "worldMapCanvas"
            width: wm.mapW
            view: wm.geo ? [0, 0, wm.geo.width, wm.geo.height] : [0, 0, 2000, 1000]
        }
        Rectangle {
            visible: wm.sparse && wm.geo !== null
            anchors.centerIn: mainMap
            width: emptyCol.implicitWidth + GooseMetrics.px(40); height: emptyCol.implicitHeight + GooseMetrics.px(26)
            radius: GooseMetrics.px(14); color: P.rgba("#121517", 0.92); border.width: GooseMetrics.border; border.color: P.line
            Column {
                id: emptyCol
                anchors.centerIn: parent; spacing: GooseMetrics.px(9)
                Text { anchors.horizontalCenter: parent.horizontalCenter; text: "No country known yet"; color: P.subtle; font.family: Style.font; font.pixelSize: GooseMetrics.px(13) }
                AddChip { anchors.horizontalCenter: parent.horizontalCenter; objectName: "add_home_country"; label: "Where do they live?"; hot: true; solid: true; onClicked: wm.fieldRequested("country", "") }
            }
        }
        // legend
        Flow {
            y: mainMap.height + GooseMetrics.px(10)
            width: parent.width
            spacing: GooseMetrics.px(16)
            Repeater {
                model: [{role: "home", text: "Lives in"}, {role: "origin", text: "From"}, {role: "visited", text: "Visited · " + wm.counts.visited}, {role: "wish", text: "Wish list · " + wm.counts.wish}]
                delegate: Row {
                    id: key
                    required property var modelData
                    spacing: GooseMetrics.px(6)
                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: GooseMetrics.px(9); height: width; radius: width / 2
                        color: key.modelData.role === "wish" ? "transparent" : wm.colorOf(key.modelData.role)
                        border.width: key.modelData.role === "wish" ? 1.5 : 0; border.color: wm.colorOf(key.modelData.role)
                    }
                    Text { anchors.verticalCenter: parent.verticalCenter; text: key.modelData.text; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.weight: Font.DemiBold; font.letterSpacing: 0.8; font.capitalization: Font.AllUppercase }
                }
            }
        }
    }

    // the side column: the Europe inset, then the flags
    Column {
        id: sideCol
        x: wm.compact ? 0 : wm.mapW + GooseMetrics.px(18)
        y: wm.compact ? mapBox.height + GooseMetrics.px(8) : 0
        width: wm.compact ? wm.width : wm.side
        spacing: GooseMetrics.px(10)
        Item {
            visible: wm.showInset
            width: parent.width; height: insetMap.height
            MapCanvas {
                id: insetMap
                objectName: "worldInset"
                inset: true
                width: parent.width
                view: wm.europe ? wm.europe.box : [900, 240, 1230, 440]
            }
            Rectangle {
                x: GooseMetrics.px(8); y: insetMap.height - height - GooseMetrics.px(6)
                width: insetTag.implicitWidth + GooseMetrics.px(12); height: GooseMetrics.px(18); radius: GooseMetrics.px(5); color: P.rgba("#0E1012", 0.85)
                Text { id: insetTag; anchors.centerIn: parent; text: "Europe · zoom"; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.weight: Font.DemiBold; font.letterSpacing: 1; font.capitalization: Font.AllUppercase }
            }
        }
        SmallLabel { text: "Visited" }
        Flow {
            width: parent.width; spacing: GooseMetrics.px(6)
            Repeater { model: wm.visited; delegate: FlagTile { required property var modelData; objectName: "flag_" + modelData.code; code: modelData.code } }
            Repeater { model: wm.visited.length === 0 ? 4 : 0; delegate: Rectangle {
                implicitWidth: GooseMetrics.px(36); implicitHeight: GooseMetrics.px(28)
                color: "transparent"; radius: GooseMetrics.px(8)
                DashedRect { anchors.fill: parent; radius: parent.radius }
                PIcon { anchors.centerIn: parent; name: "plus"; size: GooseMetrics.px(14); stroke: 2; color: P.disabled }
                MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: wm.fieldRequested("travel", "") }
            } }
        }
        SmallLabel { visible: wm.wish.length > 0; text: "Wish list" }
        Flow {
            visible: wm.wish.length > 0
            width: parent.width; spacing: GooseMetrics.px(6)
            Repeater { model: wm.wish; delegate: FlagTile { required property var modelData; objectName: "flag_" + modelData.code; code: modelData.code; dashed: true } }
        }
        AddChip {
            objectName: "add_country"
            visible: wm.sparse
            label: "Pick a country"; iconName: "globe"; hot: true; solid: true
            onClicked: wm.fieldRequested("travel", "")
        }
    }

    // hover name
    Rectangle {
        visible: wm.hoverCode.length > 0
        z: 20
        x: Math.max(0, Math.min(wm.width - width, wm.hoverAt.x + GooseMetrics.px(12)))
        y: Math.max(0, wm.hoverAt.y + GooseMetrics.px(14))
        width: hoverRow.implicitWidth + GooseMetrics.px(20); height: GooseMetrics.px(28); radius: GooseMetrics.px(8)
        color: "#1A1E21"; border.width: GooseMetrics.border; border.color: P.lineStrong
        objectName: "worldHover"
        Row {
            id: hoverRow
            anchors.centerIn: parent; spacing: GooseMetrics.px(7)
            Text { anchors.verticalCenter: parent.verticalCenter; text: wm.flagOf(wm.hoverCode); font.family: "Noto Color Emoji"; font.pixelSize: GooseMetrics.px(14) }
            Text { anchors.verticalCenter: parent.verticalCenter; text: wm.nameOf(wm.hoverCode); color: P.text; font.family: Style.font; font.pixelSize: GooseMetrics.px(12.5); font.weight: Font.DemiBold }
            Text { visible: wm.roles[wm.hoverCode] !== undefined; anchors.verticalCenter: parent.verticalCenter; text: wm.roleLabel(wm.roles[wm.hoverCode] || ""); color: wm.colorOf(wm.roles[wm.hoverCode] || ""); font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.weight: Font.Bold; font.letterSpacing: 0.8; font.capitalization: Font.AllUppercase }
        }
    }
}
