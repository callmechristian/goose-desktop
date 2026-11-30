import QtQuick
import QtQuick.Shapes

// A legend key for a GooseHistoryGraph series: a short line drawn the way the graph draws it (the same
// stroke, caps and dash), so a figure or a name beside it says which line it belongs to.
//     GooseChartKey { tone: "accent" }                              // the live series: solid Ember
//     GooseChartKey { tone: "neutral"; dashed: true; label: "Write" } // the shared second series
// tone: "accent" (Ember) | "neutral" (textMuted), as the series' tone. dashed: the graph dashes a
//   neutral series that shares the graph; pass the same value so the key matches its line.
// label: optional text after the mark in fontSmall textMuted. Without one the key is just the mark,
//   to lead a hero value that already carries the name.
// It sizes itself for an inline key (the mark is 16 stroke widths wide, three dashes and two gaps of
// the graph's dash, and the height one text line); purely presentational, a StaticText whose name is
// the label, or "Solid line" / "Dashed line".
Item {
    id: key

    property string tone: "neutral"        // neutral | accent
    property bool dashed: false
    property string label: ""

    readonly property color ink: tone === "accent" ? Theme.accent : Theme.textMuted
    readonly property real markWidth: 16 * stroke   // three dashes and two gaps of the graph's [3, 3] dash: never a stub
    readonly property real stroke: Theme.iconStroke

    implicitWidth: markWidth + (label.length > 0 ? Theme.s2 + text.implicitWidth : 0)
    implicitHeight: Math.max(Theme.s4, text.implicitHeight)
    Accessible.role: Accessible.StaticText
    Accessible.name: label.length > 0 ? label : (dashed ? "Dashed line" : "Solid line")

    Shape {
        id: mark
        x: 0
        y: Math.round(key.height / 2 - key.stroke / 2)
        width: key.markWidth
        height: key.stroke
        preferredRendererType: Shape.CurveRenderer

        ShapePath {
            strokeColor: key.ink
            strokeWidth: key.stroke
            fillColor: Theme.clear
            capStyle: ShapePath.RoundCap
            strokeStyle: key.dashed ? ShapePath.DashLine : ShapePath.SolidLine
            dashPattern: [3, 3]
            startX: key.stroke / 2
            startY: key.stroke / 2
            PathLine { x: key.markWidth - key.stroke / 2; y: key.stroke / 2 }
        }
    }
    Text {
        id: text
        visible: key.label.length > 0
        x: key.markWidth + Theme.s2
        anchors.verticalCenter: parent.verticalCenter
        text: key.label
        textFormat: Text.PlainText
        elide: Text.ElideRight
        width: Math.min(implicitWidth, Math.max(0, key.width - x))
        color: Theme.textMuted
        font.family: Theme.font
        font.pixelSize: Theme.fontSmall
    }
}
