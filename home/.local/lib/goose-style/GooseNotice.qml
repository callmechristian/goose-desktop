import QtQuick
import QtQuick.Layouts

// Inline status: a tone icon (or a spinner while busy), an optional heading,
// wrapped text and optional actions. The icon carries the tone; text stays in
// text tokens.
//   style "banner" (default): a soft tone fill, radiusMd, 12px padding. For a
//     message about the surface it sits on: "Can't load your agenda", "Disconnected".
//   style "inline": no fill and no padding, a quiet line in a form, card or toolbar.
//     GooseNotice {
//         tone: "danger"; heading: "Can't load your agenda"; text: model.error
//         actionText: "Try again"; actionIconName: "refresh-cw"; onActionTriggered: model.retry()
//     }
//     GooseNotice { style: "inline"; iconName: "timer"; text: "You can switch models when this turn finishes." }
// Actions sit under the text when there is a heading (actionsBelow), otherwise
// at the trailing edge, centred on the text (one line of text centres on them).
// The icon always centres on the first line. size "sm" is the dense variant
// (12px text, 14px icon) for cards and lists. In a ColumnLayout it fills the width.
// Dismiss: after another action, a ghost x at the end of `actions`
// (GooseIconButton { size: "sm"; iconName: "x"; hint: "Dismiss" }); as the only
// action, a quiet text button (GooseButton { size: "sm"; variant: "subtle"; text: "Dismiss" }).
Item {
    id: notice

    property string tone: "neutral"         // neutral | accent | success | warning | danger | info
    property string style: "banner"         // banner | inline
    property string size: "md"              // md | sm
    property string iconName: tone === "success" ? "circle-check"
                              : tone === "warning" ? "triangle-alert"
                              : tone === "danger" ? "circle-alert" : "info"     // "" for none
    property bool busy: false               // a spinner in place of the icon
    property string heading
    property string text
    property int maximumLines: 0            // 0: unlimited; otherwise the text elides after this many lines
    property string actionText
    property string actionIconName
    property string actionVariant: "secondary"
    property bool actionsBelow: heading.length > 0
    property alias actions: extraActions.data       // more buttons after the action
    property bool alert: tone === "danger" || tone === "warning"
    signal actionTriggered()

    readonly property bool banner: style !== "inline"
    readonly property bool small: size === "sm"
    readonly property bool hasIcon: busy || iconName.length > 0
    readonly property bool hasActions: actionText.length > 0 || extraActions.implicitWidth > 0
    readonly property int iconSize: small ? Theme.iconXs : Theme.iconSm
    readonly property color ink: tone === "neutral" ? Theme.textMuted
                                 : tone === "accent" ? Theme.accentText : Theme.tone(tone)
    readonly property int padH: banner ? Theme.s3 : 0
    readonly property int padV: !banner ? 0 : small ? Theme.s2 : Theme.s3
    // Trailing actions taller than the text (one line beside sm buttons) set the row's
    // height: the text moves down to their centre, and the icon with it, so the icon, the
    // first line and the buttons share one centre. Taller text sets the row instead, and
    // the actions centre on it. With no text yet, the line it would have stands in, so
    // the icon still centres on the buttons and the notice keeps its one-line height.
    readonly property int textLead: actionsBelow || !hasActions ? 0
        : Math.max(0, Math.round((actionRow.implicitHeight
                                  - (textColumn.implicitHeight > 0 ? textColumn.implicitHeight : firstLine.height)) / 2))

    Layout.fillWidth: true
    implicitWidth: grid.implicitWidth + 2 * padH
    implicitHeight: grid.implicitHeight + 2 * padV

    Accessible.role: alert ? Accessible.AlertMessage : Accessible.StaticText
    Accessible.name: heading.length > 0 ? heading : text
    Accessible.description: heading.length > 0 ? text : ""

    Rectangle {
        anchors.fill: parent
        visible: notice.banner
        radius: Theme.radiusMd
        color: Theme.toneSoft(notice.tone)
        // A neutral fill is a faint tint, so it takes the card hairline too.
        border.width: notice.tone === "neutral" ? Theme.hairline : 0
        border.color: Theme.line
    }

    FontMetrics {
        id: firstLine
        font: notice.heading.length > 0 ? headingText.font : bodyText.font
    }

    GridLayout {
        id: grid
        x: notice.padH
        y: notice.padV
        width: notice.width - 2 * notice.padH
        columns: 3
        rowSpacing: 0
        columnSpacing: 0

        // The icon centres on the first line of text, wherever that line sits.
        Item {
            visible: notice.hasIcon
            Layout.row: 0
            Layout.column: 0
            Layout.alignment: Qt.AlignTop | Qt.AlignLeft
            Layout.topMargin: notice.textLead + Math.max(0, Math.round((firstLine.height - notice.iconSize) / 2))
            Layout.rightMargin: notice.small ? Theme.s2 : Theme.space(2.5)
            implicitWidth: notice.iconSize
            implicitHeight: notice.iconSize
            GooseIcon {
                anchors.fill: parent
                visible: !notice.busy
                name: notice.iconName.length > 0 ? notice.iconName : "info"
                size: notice.iconSize
                stroke: Theme.iconStroke
                color: notice.ink
            }
            Loader {
                anchors.centerIn: parent
                active: notice.busy
                sourceComponent: GooseSpinner {
                    size: notice.iconSize
                    color: notice.ink
                    running: notice.visible
                }
            }
        }

        ColumnLayout {
            id: textColumn
            Layout.row: 0
            Layout.column: 1
            Layout.fillWidth: true
            Layout.alignment: Qt.AlignTop
            Layout.topMargin: notice.textLead
            spacing: Theme.space(0.5)
            Text {
                id: headingText
                Layout.fillWidth: true
                visible: text.length > 0
                text: notice.heading
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                color: Theme.text
                font.family: Theme.font
                font.pixelSize: notice.small ? Theme.fontCaption : Theme.fontSmall
                font.weight: Theme.weightMedium
            }
            Text {
                id: bodyText
                Layout.fillWidth: true
                visible: text.length > 0
                text: notice.text
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                maximumLineCount: notice.maximumLines > 0 ? notice.maximumLines : 1000
                elide: Text.ElideRight
                // The message itself reads in full contrast; under a heading, or as a
                // quiet line, it is muted (errors and warnings stay in full contrast).
                color: notice.heading.length > 0 ? Theme.textMuted
                     : notice.banner || notice.alert ? Theme.text : Theme.textMuted
                font.family: Theme.font
                font.pixelSize: notice.small ? Theme.fontCaption : Theme.fontSmall
            }
        }

        // Always present, so an action that shows later finds its place; it
        // collapses (no gap) while it has nothing visible.
        RowLayout {
            id: actionRow
            Layout.row: notice.actionsBelow ? 1 : 0
            Layout.column: notice.actionsBelow ? 1 : 2
            Layout.fillWidth: false
            Layout.alignment: notice.actionsBelow ? Qt.AlignLeft | Qt.AlignTop : Qt.AlignRight | Qt.AlignVCenter
            Layout.topMargin: notice.actionsBelow && notice.hasActions ? Theme.s2 : 0
            Layout.leftMargin: !notice.actionsBelow && notice.hasActions ? Theme.s3 : 0
            spacing: 0
            GooseButton {
                id: mainAction
                visible: notice.actionText.length > 0
                size: "sm"
                text: notice.actionText
                iconName: notice.actionIconName
                variant: notice.actionVariant
                onClicked: notice.actionTriggered()
            }
            RowLayout {
                id: extraActions
                Layout.fillWidth: false
                Layout.leftMargin: mainAction.visible && implicitWidth > 0 ? Theme.s2 : 0
                spacing: Theme.s2
            }
        }
    }
}
