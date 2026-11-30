pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "TimelineLogic.js" as Logic

// The life timeline (CONTACTS-HUB.md 11.2): a horizontal track with four lanes -- Places, Study and work, Life, With you -- on
// a year axis. Spans are bars (a place they lived, a school, a job), moments are dots (a wedding, a birth, a met-up); labels
// stack below / above / on a second line and shorten before they would collide, and dots that sit too close to tell apart
// become one numbered dot that opens a list. The data is the backend's `timeline` op; positions are fractional years.
// "All" fits the whole axis; "5 y" shows the last five years and the track scrolls (wheel, drag). Hovering a mark shows its
// details, a click opens the picker of the field it came from. An empty lane is one dashed hint ("+ Where they lived").
Item {
    id: tl
    property var timeline: null
    property bool compact: false
    property string zoom: "all"          // "all" | "5y"
    property real nowMs: Date.now()
    signal fieldRequested(string key, string tab)

    readonly property bool zoomed: zoom === "5y"
    readonly property real axisStart: timeline ? timeline.start : 1995
    readonly property real axisYears: timeline ? Math.max(1, timeline.end - timeline.start) : 30
    readonly property real viewWidth: Math.max(120, width)
    readonly property real contentW: Logic.contentWidth(viewWidth, axisYears, zoomed ? 5.35 : axisYears)
    readonly property real ppy: contentW / axisYears
    readonly property int lanePad: 6
    readonly property var barPalette: ["#9AADB8", "#86B5AE", "#A8B99A", "#E9C75F", "#D79BE0", "#9CA8F2"]
    readonly property var kindColors: ({wedding: "#F2889B", kid: "#E9C75F", baby: "#E9C75F", moved: "#9AADB8", job: "#A8B99A", graduated: "#86B5AE",
                                         loss: "#B88FA0", health: "#F2889B", trip: "#86B5AE", born: "#D79BE0", date: "#E9C75F", other: "#9AADB8",
                                         origin: "#E9C75F", met: "#E8A477", first_contact: "#9AADB8", last_seen: "#E8A477"})
    property string hoverId: ""
    property var card: null              // {x, y, title, lines: [], hint}
    property var popover: null           // {x, y, items: [...]}
    implicitHeight: model.height + GooseMetrics.px(26)
    objectName: "lifeTimeline"

    function colorOf(kind, withLane) { return withLane ? P.accentText : (kindColors[kind] || "#9AADB8"); }
    function lineOf(item) { return item.when ? item.when + (item.sub ? " · " + item.sub : "") : item.sub || ""; }
    function spanText(span) {
        const years = span.from_label + " – " + span.to_label + (span.duration ? " · " + span.duration : "");
        return years;
    }
    function lanePlan(): var {
        const out = [];
        let y = 0;
        if (!timeline) return {lanes: out, height: 0};
        const clusterBy = {};
        for (const group of Logic.cluster(timeline.lanes.reduce((all, lane) => all.concat(lane.marks), []), Math.max(0.05, 24 / ppy), Math.max(0.01, 7 / ppy)))
            clusterBy[group.id] = group;
        const groups = Object.keys(clusterBy).map(key => clusterBy[key]);
        for (const lane of timeline.lanes) {
            const entry = {key: lane.key, label: lane.label, hint: lane.hint, field: lane.field, tab: lane.tab, y: y, empty: lane.empty};
            const own = groups.filter(group => group.lane === lane.key);
            if (lane.key === "places" || lane.key === "study") {
                entry.bars = lane.spans.slice().sort((a, b) => (a.from === null ? -1e9 : a.from) - (b.from === null ? -1e9 : b.from)).map((span, index) => Object.assign({paletteIndex: index}, span,
                    Logic.bar(Object.assign({}, span, {suffix: spanSuffix(span)}), axisStart, ppy, timeline.end)));
                entry.units = Logic.layoutMarks(lane.marks, own, axisStart, ppy, contentW);
                entry.content = lane.empty ? 34 : (lane.rows || 1) * 36 - 6;
                entry.above = 0;
            } else {
                entry.bars = lane.spans.filter(span => span.kind === "bond");
                entry.units = Logic.layoutMarks(lane.marks, own, axisStart, ppy, contentW);
                const use = Logic.slotUse(entry.units);
                entry.above = use.above ? 18 : 0;
                entry.below = use.below * 15;
                entry.content = lane.empty ? 34 : entry.above + 30 + (entry.below ? entry.below + 4 : 0);
            }
            entry.top = GooseMetrics.px(20);        // the lane's title row
            entry.height = entry.top + entry.content + GooseMetrics.px(10);
            out.push(entry);
            y += entry.height;
        }
        return {lanes: out, height: y};
    }
    // the quiet part after a span's name: how long they lived there, the role at a job or school
    function spanSuffix(span) {
        if (span.kind === "home" || span.kind === "origin") return span.duration && span.duration.indexOf("year") > 0 ? span.duration : "";
        return span.sub ? span.sub.toLowerCase() : "";
    }
    readonly property var model: lanePlan()

    property var cardOwner: null
    function showCard(item, title, lines, hint) {
        cardOwner = item;
        const spot = item.mapToItem(tl, item.width / 2, 0);
        card = {x: spot.x, y: spot.y, below: item.mapToItem(tl, 0, item.height).y, title: title, lines: lines, hint: hint || "Click to edit"};
    }
    function hideCard(item) { if (cardOwner === item) { card = null; cardOwner = null; } }
    function openMark(mark) { popover = null; fieldRequested(mark.field, mark.tab || ""); }
    function openCluster(unit, item) {
        const spot = item.mapToItem(tl, item.width / 2, item.height);
        card = null;
        popover = {x: spot.x, y: spot.y, id: unit.id, items: unit.items.slice().sort((a, b) => a.at - b.at)};
    }
    function dump(): var {
        return {zoom: zoom, ppy: ppy, contentW: contentW, axis: [axisStart, timeline ? timeline.end : 0], lanes: model.lanes.map(lane => ({
            key: lane.key, y: lane.y, h: lane.height, empty: lane.empty, bars: (lane.bars || []).length,
            units: (lane.units || []).map(unit => ({id: unit.id, kind: unit.kind, count: unit.count, slot: unit.slot, text: unit.text, x: Math.round(unit.x)}))})),
            popover: popover ? popover.id : "", card: card ? card.title : "", scroll: flick.contentX};
    }
    function scrollToNow(animate) {
        const target = Math.max(0, contentW - viewWidth);
        if (animate) { scrollAnim.to = zoomed ? target : 0; scrollAnim.restart(); } else flick.contentX = zoomed ? target : 0;
    }
    // the track keeps its right end (now) in view; run after the width bindings have settled
    onZoomChanged: { popover = null; card = null; Qt.callLater(() => tl.scrollToNow(true)); }
    onContentWChanged: if (!flick.moving) Qt.callLater(() => tl.scrollToNow(false))
    NumberAnimation { id: scrollAnim; target: flick; property: "contentX"; duration: 260; easing.type: Easing.OutCubic }

    // lane titles stay put while the track scrolls
    Item {
        id: titles
        z: 3
        width: parent.width
        y: GooseMetrics.px(24)
        height: tl.model.height
        Repeater {
            model: tl.model.lanes
            delegate: Text {
                required property var modelData
                y: modelData.y + GooseMetrics.px(4)
                text: modelData.label
                color: P.disabled
                font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.weight: Font.DemiBold; font.letterSpacing: 1.1
                font.capitalization: Font.AllUppercase
            }
        }
    }

    Flickable {
        id: flick
        objectName: "tlTrack"
        anchors { left: parent.left; right: parent.right; top: parent.top }
        height: tl.model.height + GooseMetrics.px(24)
        contentWidth: tl.contentW
        contentHeight: height
        clip: true
        interactive: tl.contentW > tl.width + 1
        flickableDirection: Flickable.HorizontalFlick
        boundsBehavior: Flickable.StopAtBounds
        WheelHandler {
            enabled: tl.zoomed
            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
            onWheel: event => { flick.contentX = Math.max(0, Math.min(flick.contentWidth - flick.width, flick.contentX - (event.angleDelta.x !== 0 ? event.angleDelta.x : event.angleDelta.y))); }
        }
        // year axis and grid
        Item {
            id: axis
            width: tl.contentW; height: parent.height
            Repeater {
                model: tl.timeline ? Logic.ticks(tl.axisStart, tl.timeline.now_at, tl.ppy, 90).filter(tick => Math.abs(tick.at - tl.timeline.now_at) * tl.ppy > 30) : []
                delegate: Item {
                    required property var modelData
                    x: Logic.x(modelData.at, tl.axisStart, tl.ppy)
                    Text {
                        x: Math.max(-parent.x, -width / 2); y: 0; text: parent.modelData.label; color: P.subtle
                        font.family: Style.mono; font.pixelSize: GooseMetrics.px(10); font.weight: Font.DemiBold; font.letterSpacing: 0.4
                    }
                    Rectangle { x: 0; y: GooseMetrics.px(18); width: GooseMetrics.border; height: tl.model.height + GooseMetrics.px(4); color: Qt.rgba(0.933, 0.918, 0.894, 0.06) }
                }
            }
            // now
            Item {
                visible: tl.timeline !== null
                x: tl.timeline ? Logic.x(tl.timeline.now_at, tl.axisStart, tl.ppy) : 0
                Rectangle { x: 0; y: GooseMetrics.px(18); width: 0; height: tl.model.height + GooseMetrics.px(4); border.width: 0; color: "transparent"
                    Repeater {
                        model: Math.ceil((tl.model.height + 4) / 7)
                        delegate: Rectangle { required property int index; x: -1; y: index * 7; width: 1.5; height: 3.5; color: P.accentLine }
                    }
                }
                Rectangle {
                    x: -nowText.width / 2 - 3; y: GooseMetrics.px(-1); width: nowText.width + 6; height: GooseMetrics.px(14); color: "#121517"
                    Text { id: nowText; anchors.centerIn: parent; text: "NOW"; color: P.accentText; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.weight: Font.Bold; font.letterSpacing: 1 }
                }
            }
        }
        // lanes
        Repeater {
            model: tl.model.lanes
            delegate: Item {
                id: lane
                required property var modelData
                readonly property bool withLane: modelData.key === "with"
                readonly property bool barLane: modelData.key === "places" || modelData.key === "study"
                x: 0
                y: GooseMetrics.px(24) + modelData.y
                width: tl.contentW
                height: modelData.height
                objectName: "tlLane_" + modelData.key
                // the dashed hint of an empty lane
                Item {
                    visible: lane.modelData.empty
                    x: 0; y: lane.modelData.top; width: tl.viewWidth; height: GooseMetrics.px(32)
                    objectName: "tlGhost_" + lane.modelData.key
                    DashedRect { anchors.fill: parent; radius: GooseMetrics.px(9); dash: ghostArea.containsMouse ? P.accentLine : Qt.rgba(0.933, 0.918, 0.894, 0.14); fill: ghostArea.containsMouse ? P.accentSoft : "transparent" }
                    Row {
                        anchors.centerIn: parent; spacing: GooseMetrics.px(6)
                        PIcon { anchors.verticalCenter: parent.verticalCenter; name: "plus"; size: GooseMetrics.px(13); stroke: 2.3; color: ghostArea.containsMouse ? P.accentText : P.disabled }
                        Text { anchors.verticalCenter: parent.verticalCenter; text: lane.modelData.hint; color: ghostArea.containsMouse ? P.accentText : P.disabled; font.family: Style.font; font.pixelSize: GooseMetrics.px(12.5); font.weight: Font.DemiBold }
                    }
                    MouseArea { id: ghostArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: tl.fieldRequested(lane.modelData.field, lane.modelData.tab) }
                }
                // spans
                Repeater {
                    model: lane.modelData.bars || []
                    delegate: Item {
                        id: bar
                        required property var modelData
                        readonly property bool line: modelData.kind === "bond"
                        readonly property color tone: lane.withLane ? P.accentText : lane.modelData.key === "places" ? (modelData.kind === "origin" ? "#E9C75F" : "#F2803A") : tl.barPalette[modelData.paletteIndex % tl.barPalette.length]
                        objectName: line ? "tlBond" : "tlBar_" + modelData.id
                        x: line ? Logic.x(modelData.from, tl.axisStart, tl.ppy) : modelData.left
                        y: lane.modelData.top + (line ? lane.modelData.above + 13 : modelData.row * 36)
                        width: line ? Logic.x(modelData.to, tl.axisStart, tl.ppy) - x : modelData.width
                        height: line ? GooseMetrics.px(3) : GooseMetrics.px(30)
                        Rectangle {
                            visible: bar.line
                            anchors.fill: parent; radius: height / 2
                            gradient: Gradient { orientation: Gradient.Horizontal; GradientStop { position: 0; color: P.rgba("#F2803A", 0.15) } GradientStop { position: 1; color: "#F2803A" } }
                        }
                        Rectangle {
                            visible: !bar.line
                            anchors.fill: parent; radius: GooseMetrics.px(9)
                            color: P.rgba(bar.tone, barArea.containsMouse ? 0.2 : 0.11)
                            border.width: GooseMetrics.border; border.color: P.rgba(bar.tone, 0.38)
                            Rectangle { visible: bar.modelData.open_start; x: 0; width: GooseMetrics.px(10); height: parent.height; radius: parent.radius; gradient: Gradient { orientation: Gradient.Horizontal; GradientStop { position: 0; color: "#121517" } GradientStop { position: 1; color: "transparent" } } }
                            Row {
                                id: barLabel
                                visible: !!bar.modelData.showLabel
                                // the name stays in view while a zoomed-in track scrolls past the start of the bar
                                x: Math.min(Math.max(GooseMetrics.px(9), flick.contentX - bar.x + GooseMetrics.px(9)), Math.max(GooseMetrics.px(9), bar.width - width - GooseMetrics.px(9)))
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: GooseMetrics.px(6)
                                Text { visible: !!bar.modelData.flag; anchors.verticalCenter: parent.verticalCenter; text: bar.modelData.flag || ""; font.family: "Noto Color Emoji"; font.pixelSize: GooseMetrics.px(14) }
                                PIcon { visible: !bar.modelData.flag && !!bar.modelData.icon; anchors.verticalCenter: parent.verticalCenter; name: bar.modelData.icon || "briefcase"; size: GooseMetrics.px(14); stroke: 1.9; color: bar.tone }
                                Text { anchors.verticalCenter: parent.verticalCenter; text: bar.modelData.text || ""; color: bar.tone; font.family: Style.font; font.pixelSize: GooseMetrics.px(12); font.weight: Font.DemiBold }
                            }
                        }
                        MouseArea {
                            id: barArea
                            enabled: !bar.line
                            anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                            onEntered: tl.showCard(bar, bar.modelData.label + (bar.modelData.sub && bar.modelData.kind !== "home" && bar.modelData.kind !== "origin" ? " · " + bar.modelData.sub : ""),
                                [tl.spanText(bar.modelData)].concat(bar.modelData.kind === "home" ? ["Lives in " + (bar.modelData.country_name || "")] : bar.modelData.kind === "origin" ? ["From " + (bar.modelData.country_name || "")] : []))
                            onExited: tl.hideCard(bar)
                            onClicked: tl.fieldRequested(bar.modelData.field, bar.modelData.tab || "")
                        }
                    }
                }
                // marks and clusters
                Repeater {
                    model: lane.modelData.units || []
                    delegate: Item {
                        id: unit
                        required property var modelData
                        readonly property var first: modelData.items[0]
                        readonly property bool group: modelData.kind === "cluster"
                        readonly property bool tick: !group && modelData.minor
                        readonly property color tone: tl.colorOf(first.kind, lane.withLane)
                        readonly property real dot: group ? GooseMetrics.px(modelData.minor ? 18 : 28) : tick ? GooseMetrics.px(8) : GooseMetrics.px(26)
                        x: modelData.x - width / 2
                        y: lane.modelData.top + lane.modelData.above + (lane.withLane ? 15 - dot / 2 : 0)
                        width: group || !tick ? dot : GooseMetrics.px(3)
                        height: tick ? GooseMetrics.px(8) : dot
                        objectName: group ? "tlCluster_" + modelData.id : "tlMark_" + first.id
                        Rectangle {
                            visible: unit.tick
                            anchors.fill: parent; radius: 2; color: P.accent; opacity: unitArea.containsMouse ? 1 : 0.55
                        }
                        Rectangle {
                            visible: !unit.tick
                            anchors.fill: parent; radius: width / 2
                            color: unit.group ? P.rgba(unit.tone, 0.18) : "#121517"
                            border.width: unit.group ? 2 : 1.5; border.color: unit.tone
                            scale: unitArea.containsMouse ? 1.1 : 1
                            Behavior on scale { NumberAnimation { duration: 90 } }
                            PIcon { visible: !unit.group; anchors.centerIn: parent; name: unit.first.icon || "star"; size: GooseMetrics.px(lane.withLane ? 14 : 15); stroke: 1.9; color: unit.tone }
                            Text { visible: unit.group; anchors.centerIn: parent; text: unit.modelData.count; color: unit.tone; font.family: Style.mono; font.pixelSize: GooseMetrics.px(unit.modelData.minor ? 9 : 11); font.weight: Font.Bold }
                        }
                        MouseArea {
                            id: unitArea
                            anchors.fill: parent; anchors.margins: -GooseMetrics.px(4)
                            hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                            onEntered: {
                                if (unit.group) tl.showCard(unit, unit.modelData.count + " entries", [unit.first.when + " – " + unit.modelData.items[unit.modelData.items.length - 1].when], "Click to list them");
                                else tl.showCard(unit, unit.first.label, [tl.lineOf(unit.first)]);
                            }
                            onExited: tl.hideCard(unit)
                            onClicked: unit.group ? tl.openCluster(unit.modelData, unit) : tl.openMark(unit.first)
                        }
                        // the label, below (0), above (1) or on a second line below (2) the dot
                        Text {
                            visible: unit.modelData.slot >= 0
                            x: unit.modelData.left - unit.x
                            y: unit.modelData.slot === 1 ? -GooseMetrics.px(16) : unit.dot + GooseMetrics.px(unit.modelData.slot === 2 ? 17 : 3)
                            width: unit.modelData.width
                            horizontalAlignment: Text.AlignHCenter
                            text: unit.modelData.text
                            color: lane.withLane ? P.accentText : P.muted
                            font.family: Style.mono; font.pixelSize: GooseMetrics.px(10); font.weight: Font.DemiBold; font.letterSpacing: 0.3
                            font.capitalization: Font.AllUppercase
                            elide: Text.ElideRight
                        }
                    }
                }
            }
        }
    }

    // hover card
    Rectangle {
        id: hoverCard
        visible: tl.card !== null && tl.popover === null
        z: 10
        readonly property real cw: Math.max(cardTitle.implicitWidth, cardLines.implicitWidth, cardHint.implicitWidth) + GooseMetrics.px(24)
        width: Math.min(tl.width - 8, cw)
        height: cardCol.implicitHeight + GooseMetrics.px(18)
        x: tl.card ? Math.max(4, Math.min(tl.width - width - 4, tl.card.x - width / 2)) : 0
        y: tl.card ? (tl.card.y - height - GooseMetrics.px(8) < 0 ? tl.card.below + GooseMetrics.px(8) : tl.card.y - height - GooseMetrics.px(8)) : 0
        radius: GooseMetrics.px(10); color: "#1A1E21"; border.width: GooseMetrics.border; border.color: P.lineStrong
        objectName: "tlCard"
        Column {
            id: cardCol
            x: GooseMetrics.px(12); y: GooseMetrics.px(9); width: parent.width - GooseMetrics.px(24); spacing: GooseMetrics.px(3)
            Text { id: cardTitle; width: parent.width; text: tl.card ? tl.card.title : ""; color: P.text; font.family: Style.font; font.pixelSize: GooseMetrics.px(13); font.weight: Font.DemiBold; elide: Text.ElideRight }
            Text { id: cardLines; width: parent.width; text: tl.card ? tl.card.lines.join("\n") : ""; color: P.muted; font.family: Style.font; font.pixelSize: GooseMetrics.px(12); wrapMode: Text.WordWrap }
            Text { id: cardHint; text: tl.card ? tl.card.hint : ""; color: P.accentText; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.letterSpacing: 0.8; font.capitalization: Font.AllUppercase }
        }
    }
    // cluster popover: the entries of one numbered dot
    Rectangle {
        id: pop
        visible: tl.popover !== null
        z: 11
        objectName: "tlPopover"
        width: Math.min(tl.width - 8, GooseMetrics.px(300))
        height: popCol.implicitHeight + GooseMetrics.px(16)
        x: tl.popover ? Math.max(4, Math.min(tl.width - width - 4, tl.popover.x - width / 2)) : 0
        y: tl.popover ? Math.min(tl.height - height, tl.popover.y + GooseMetrics.px(8)) : 0
        radius: GooseMetrics.px(12); color: "#1A1E21"; border.width: GooseMetrics.border; border.color: P.lineStrong
        Column {
            id: popCol
            x: GooseMetrics.px(6); y: GooseMetrics.px(8); width: parent.width - GooseMetrics.px(12); spacing: 0
            Repeater {
                model: tl.popover ? tl.popover.items : []
                delegate: Rectangle {
                    id: popRow
                    required property var modelData
                    width: popCol.width; height: GooseMetrics.px(34); radius: GooseMetrics.px(8)
                    color: rowArea.containsMouse ? P.controlHover : "transparent"
                    objectName: "tlPopItem_" + modelData.id
                    Row {
                        anchors { left: parent.left; leftMargin: GooseMetrics.px(8); right: parent.right; rightMargin: GooseMetrics.px(8); verticalCenter: parent.verticalCenter }
                        spacing: GooseMetrics.px(9)
                        PIcon { anchors.verticalCenter: parent.verticalCenter; name: popRow.modelData.icon || "star"; size: GooseMetrics.px(15); stroke: 1.9; color: tl.colorOf(popRow.modelData.kind, popRow.modelData.lane === "with") }
                        Text { anchors.verticalCenter: parent.verticalCenter; width: GooseMetrics.px(80); text: popRow.modelData.when; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(10) }
                        Text { anchors.verticalCenter: parent.verticalCenter; width: popRow.width - GooseMetrics.px(130); text: popRow.modelData.label; color: P.text; font.family: Style.font; font.pixelSize: GooseMetrics.px(12.5); elide: Text.ElideRight }
                    }
                    MouseArea { id: rowArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: tl.openMark(popRow.modelData) }
                }
            }
        }
    }
    // a click anywhere else closes the popover
    MouseArea { anchors.fill: parent; z: 5; visible: tl.popover !== null; onClicked: tl.popover = null }
    Keys.onEscapePressed: tl.popover = null
}
