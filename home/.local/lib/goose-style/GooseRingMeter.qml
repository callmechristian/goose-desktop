import QtQuick
import QtQuick.Shapes

// Small ring gauge (e.g. context window usage). value is 0..1, drawn clockwise
// from 12 o'clock. tone "auto" stays neutral and turns warning at 75% and
// danger at 90%. centerText shows inside rings of 28px and up.
//     GooseRingMeter { value: 0.42; centerText: "42"; label: "Context used" }
Item {
    id: ring

    property real value: 0
    property string tone: "auto"            // auto | neutral | accent | success | warning | danger | info
    property real size: Theme.iconLg
    property real thickness: Math.max(2, Math.round(size / 9))
    property string centerText
    property string label: "Usage"

    readonly property real clamped: Math.max(0, Math.min(1, value))
    readonly property string resolvedTone: tone !== "auto" ? tone
                                           : clamped >= 0.9 ? "danger" : clamped >= 0.75 ? "warning" : "neutral"
    readonly property color ink: resolvedTone === "neutral" ? Theme.textMuted
                                : resolvedTone === "accent" ? Theme.accent : Theme.tone(resolvedTone)
    property real shown: clamped
    Behavior on shown {
        enabled: Theme.motion
        NumberAnimation { duration: Theme.durSlow; easing.type: Theme.easeStandard }
    }

    implicitWidth: size
    implicitHeight: size
    Accessible.role: Accessible.ProgressBar
    Accessible.name: label
    Accessible.description: Math.round(clamped * 100) + "%"

    Shape {
        anchors.fill: parent
        preferredRendererType: Shape.CurveRenderer

        ShapePath {
            strokeColor: Theme.lineStrong
            strokeWidth: ring.thickness
            fillColor: "transparent"
            PathAngleArc {
                centerX: ring.width / 2
                centerY: ring.height / 2
                radiusX: (Math.min(ring.width, ring.height) - ring.thickness) / 2
                radiusY: radiusX
                startAngle: 0
                sweepAngle: 360
            }
        }
        ShapePath {
            strokeColor: ring.shown > 0.002 ? ring.ink : "transparent"
            strokeWidth: ring.thickness
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            PathAngleArc {
                centerX: ring.width / 2
                centerY: ring.height / 2
                radiusX: (Math.min(ring.width, ring.height) - ring.thickness) / 2
                radiusY: radiusX
                startAngle: -90
                sweepAngle: 360 * ring.shown
            }
        }
    }

    Text {
        anchors.centerIn: parent
        visible: ring.centerText.length > 0 && ring.size >= Theme.controlSm
        text: ring.centerText
        textFormat: Text.PlainText
        color: Theme.text
        font.family: Theme.font
        font.pixelSize: ring.size >= Theme.controlLg ? Theme.fontCaption : Theme.fontMicro
        font.weight: Theme.weightMedium
        font.features: { "tnum": 1 }
    }
}
