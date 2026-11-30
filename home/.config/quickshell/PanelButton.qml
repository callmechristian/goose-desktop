pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import "goose-style"

// The dock's button: a 40px square (a pill with a label) with hover and press
// tints, an optional mark under the icon, and a tooltip.
//   selected  toggled on: accentSoft fill, accentText ink (active workspace, keep awake)
//   toggles   it is an on/off control: screen readers hear `selected` as checked
//   held      its popup is open: pressTint fill, text ink
//   active    the focused app: an Ember bar under the icon
//   running   neutral dots under the icon, one per window (count); with `active` the
//             bar stands for the focused window and the dots for the others. Past
//             three windows a small count sits in the top-right corner.
//   minimizedCount  how many of those windows are minimized: a hollow ring each
//             where a dot would be (the bar first, then dots, then rings; three
//             marks at most), and textSubtle ink once all of them are (hover,
//             press, held, active and selected still win). Not `dimmed`: a
//             minimized window is one click away, not unavailable.
//   contentOpacity  fades the icon and label, not the fill or the marks (a minimized
//             window's button in the dock's minimized slot)
//   badgeIcon  a glyph in the corner pill where the window count sits (the minimize
//             glyph on a minimized window's button), shown with or without marks; a
//             button with a label too ("+3") sets the label a little lower, under the pill
//   tone      a live chip: soft tone fill and tone ink ("danger" while recording)
//   segment   one part of a split pill: "start" (the chip), "middle" (another
//             action, such as Mute) or "end" (its stop), square inner corners;
//             the caller leaves a 2px gap between the parts
//   stopMark  a filled square stop glyph instead of an icon
//   dimmed    an unavailable state (offline): textSubtle ink
//   liveDot   a solid dot before the label (recording)
AbstractButton {
    id: control

    property string label: ""
    property string hint: label
    property bool selected: false
    property bool toggles: false
    property bool held: false
    property bool active: false
    property string tone: ""
    property string segment: ""             // "" | "start" | "middle" | "end"
    property bool stopMark: false
    property bool dimmed: false
    property bool liveDot: false            // a filled dot in the ink colour before the label
    property bool brand: false
    property bool monospaced: false
    property url iconSource: ""
    property string iconName: ""
    property string appId: ""
    property bool applicationIcon: false
    property int iconSize: applicationIcon ? Theme.iconXl : Theme.iconLg
    property int labelSize: Theme.fontSmall
    property int labelWeight: Theme.weightMedium
    property real cornerRadius: Theme.radiusMd
    property int count: 0
    property int minimizedCount: 0
    property real contentOpacity: 1
    property string badgeIcon: ""
    property bool running: false
    property bool showIndicator: true      // the active bar / running dots
    property int textAlignment: Text.AlignHCenter
    property string previewState: ""        // "" | "hover" | "pressed" | "focus" (fixtures)
    readonly property bool hasIcon: iconSource.toString().length > 0 || iconName.length > 0 || appId.length > 0 || stopMark
    readonly property bool hoverActive: enabled && (hovered || previewState === "hover")
    readonly property bool pressActive: enabled && (down || previewState === "pressed")
    readonly property bool marked: showIndicator && (active || running)
    readonly property bool allMinimized: count > 0 && minimizedCount >= count
    readonly property int sidePadding: tone.length > 0 ? GooseMetrics.px(10) : Theme.s3
    readonly property int stopSize: GooseMetrics.px(10)
    readonly property int glyphSize: stopMark ? stopSize : iconSize
    // Split pills: the joined corners step down to radiusXs.
    readonly property real innerRadius: Math.min(cornerRadius, Theme.radiusXs)
    readonly property bool joinedStart: segment === "middle" || segment === "end"
    readonly property bool joinedEnd: segment === "start" || segment === "middle"
    property color foreground: tone.length > 0 ? (tone === "accent" ? Theme.accentText : Theme.tone(tone))
        : selected ? Theme.accentText
        : hoverActive || pressActive || held || active || brand ? Theme.text
        : dimmed || allMinimized ? Theme.textSubtle : Theme.textMuted

    // Natural content width from implicit sizes only (the caption's width depends on ours).
    readonly property real naturalContentWidth: (liveDot ? Theme.s2 + content.spacing : 0)
        + (hasIcon ? glyphSize + (label.length > 0 ? content.spacing : 0) : 0)
        + (label.length > 0 ? caption.implicitWidth : 0)
    implicitWidth: label.length > 0
        ? Math.max(Theme.controlLg, Math.ceil(naturalContentWidth) + 2 * sidePadding)
        : Theme.controlLg
    implicitHeight: Theme.controlLg
    padding: 0
    hoverEnabled: true
    focusPolicy: Qt.TabFocus
    opacity: enabled ? 1 : Theme.disabledOpacity
    text: label

    Accessible.role: Accessible.Button
    Accessible.name: hint.length > 0 ? hint : label
    Accessible.checkable: toggles
    Accessible.checked: toggles && selected
    Accessible.onPressAction: control.clicked()
    Keys.onReturnPressed: if (enabled) clicked()
    Keys.onEnterPressed: if (enabled) clicked()

    background: Rectangle {
        radius: control.cornerRadius
        topLeftRadius: control.joinedStart ? control.innerRadius : control.cornerRadius
        bottomLeftRadius: control.joinedStart ? control.innerRadius : control.cornerRadius
        topRightRadius: control.joinedEnd ? control.innerRadius : control.cornerRadius
        bottomRightRadius: control.joinedEnd ? control.innerRadius : control.cornerRadius
        color: control.tone.length > 0 ? Theme.toneSoft(control.tone)
            : control.selected ? Theme.accentSoft
            : control.pressActive || control.held ? Theme.pressTint
            : control.hoverActive ? Theme.hoverTint : Theme.clear
        Behavior on color {
            enabled: Theme.motion
            ColorAnimation { duration: Theme.durFast }
        }
        // Hover and press over a tinted (selected or live) fill.
        Rectangle {
            anchors.fill: parent
            radius: parent.radius
            topLeftRadius: parent.topLeftRadius
            bottomLeftRadius: parent.bottomLeftRadius
            topRightRadius: parent.topRightRadius
            bottomRightRadius: parent.bottomRightRadius
            visible: control.tone.length > 0 || control.selected
            color: control.pressActive ? Theme.pressTint : control.hoverActive ? Theme.hoverTint : Theme.clear
            Behavior on color {
                enabled: Theme.motion
                ColorAnimation { duration: Theme.durFast }
            }
        }
    }

    contentItem: Item {
        implicitWidth: control.naturalContentWidth
        implicitHeight: Theme.controlLg
        Row {
            id: content
            anchors.verticalCenter: parent.verticalCenter
            // A label under the corner badge ("+3" and the minimize glyph) drops below the pill, so the digit stays whole.
            anchors.verticalCenterOffset: control.label.length > 0 && control.badgeIcon.length > 0 ? GooseMetrics.px(5) : 0
            opacity: control.contentOpacity
            x: control.textAlignment === Text.AlignLeft ? control.sidePadding : Math.round((parent.width - width) / 2)
            spacing: GooseMetrics.px(6)
            // Icons press in a little, a tactile cue that never moves the layout.
            scale: control.pressActive && control.label.length === 0 ? 0.92 : 1
            Behavior on scale {
                enabled: Theme.motion
                NumberAnimation { duration: Theme.durFast; easing.type: Theme.easeStandard }
            }
            Rectangle {
                visible: control.liveDot
                anchors.verticalCenter: parent.verticalCenter
                width: Theme.s2
                height: width
                radius: width / 2
                color: control.foreground
            }
            // Stop: a filled square in the ink colour (never a record-like ring).
            Rectangle {
                visible: control.stopMark
                anchors.verticalCenter: parent.verticalCenter
                width: control.stopSize
                height: width
                radius: GooseMetrics.px(2)
                color: control.foreground
            }
            Image {
                width: control.iconSize
                height: width
                anchors.verticalCenter: parent.verticalCenter
                source: control.iconSource
                sourceSize: Qt.size(width, height)
                visible: source.toString().length > 0
            }
            GooseIcon {
                name: control.iconName
                color: control.foreground
                size: control.iconSize
                stroke: Theme.iconStroke
                anchors.verticalCenter: parent.verticalCenter
                visible: control.iconName.length > 0 && !control.stopMark && !control.applicationIcon
                    && control.iconSource.toString().length === 0
            }
            AppIcon {
                appId: control.appId
                iconName: control.iconName
                fallbackColor: control.foreground
                size: control.iconSize
                anchors.verticalCenter: parent.verticalCenter
                visible: control.applicationIcon && !control.stopMark && control.iconSource.toString().length === 0
            }
            // Elides only when the button is narrower than its label needs; a short
            // label in a square ("+3") may use the whole width.
            Text {
                id: caption
                width: Math.min(implicitWidth, Math.max(0, control.width - 2 * Theme.s1
                    - (control.hasIcon ? control.glyphSize + content.spacing : 0)
                    - (control.liveDot ? Theme.s2 + content.spacing : 0)))
                anchors.verticalCenter: parent.verticalCenter
                text: control.label
                visible: text.length > 0
                textFormat: Text.PlainText
                color: control.foreground
                font.family: Theme.font
                font.pixelSize: control.labelSize
                font.weight: control.selected || control.brand ? Theme.weightSemibold : control.labelWeight
                font.features: control.monospaced ? ({ "tnum": 1 }) : ({})
                elide: Text.ElideRight
            }
        }
    }

    // Window marks under the icon: the focused window is a short Ember bar, every
    // other window a neutral dot and a minimized one a hollow ring, so the count
    // survives focus and the minimized state is a shape, not only a fainter ink.
    Row {
        id: marks
        readonly property int shown: Math.min(3, Math.max(1, control.count))
        readonly property int slots: shown - (control.active ? 1 : 0)
        // The open windows' dots come before the rings when there are more windows than marks.
        readonly property int rings: control.running ? Math.min(Math.max(0, control.minimizedCount),
            Math.max(0, slots - Math.max(0, control.count - control.minimizedCount - (control.active ? 1 : 0)))) : 0
        readonly property int dots: control.running ? Math.max(0, slots - rings) : 0
        visible: control.marked
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: GooseMetrics.px(2)
        spacing: GooseMetrics.px(3)
        Rectangle {
            visible: control.active
            width: Theme.space(3.5)
            height: GooseMetrics.px(3)
            radius: height / 2
            color: Theme.accent
        }
        Repeater {
            model: marks.dots
            Rectangle {
                width: GooseMetrics.px(3)
                height: width
                radius: width / 2
                color: Theme.textMuted
            }
        }
        Repeater {
            model: marks.rings
            Rectangle {
                width: GooseMetrics.px(3)
                height: width
                radius: width / 2
                color: "transparent"
                border.width: GooseMetrics.px(1)
                border.color: Theme.textSubtle
            }
        }
    }
    // More than three windows: the number (or the badge glyph), tucked into the top-right
    // corner and cut out of the icon by a ring in the island's colour.
    Rectangle {
        visible: control.badgeIcon.length > 0 || (control.marked && control.count > 3)
        readonly property int cut: GooseMetrics.px(2)
        height: GooseMetrics.px(14) + 2 * cut
        width: control.badgeIcon.length > 0 ? height : Math.max(height, countLabel.implicitWidth + GooseMetrics.px(8) + 2 * cut)
        radius: height / 2
        x: control.width - width - GooseMetrics.px(1)
        y: GooseMetrics.px(1)
        z: 2
        color: control.pressActive || control.held ? Theme.mix(Theme.surface, Theme.text, 0.09)
            : control.hoverActive ? Theme.mix(Theme.surface, Theme.text, 0.05) : Theme.surface
        Accessible.ignored: true
        Rectangle {
            anchors.fill: parent
            anchors.margins: parent.cut
            radius: height / 2
            color: Theme.controlPressed
            GooseIcon {
                visible: control.badgeIcon.length > 0
                anchors.centerIn: parent
                name: control.badgeIcon
                size: GooseMetrics.px(10)
                stroke: Theme.iconStroke
                color: Theme.text
            }
            Text {
                id: countLabel
                visible: control.badgeIcon.length === 0
                anchors.centerIn: parent
                text: control.count > 9 ? "9+" : String(control.count)
                textFormat: Text.PlainText
                color: Theme.text
                font.family: Theme.font
                font.pixelSize: Theme.fontMicro
                font.weight: Theme.weightSemibold
                font.features: { "tnum": 1 }
            }
        }
    }

    HoverHandler { cursorShape: Qt.PointingHandCursor }
    GooseToolTip {
        visible: control.hovered && !control.down && !control.held && control.hint.length > 0
        text: control.hint
    }
    // Inset: dock rows clip, and an outer ring would touch the island edge.
    GooseFocusRing {
        target: control
        radius: control.cornerRadius
        offset: -Theme.focusWidth
        shown: control.visualFocus || control.previewState === "focus"
    }
}
