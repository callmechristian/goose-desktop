import QtQuick
import QtQuick.Controls

// Drop-down choice that looks like a secondary control (or a ghost one in
// toolbars) with a chevrons-up-down indicator. A secondary select keeps the
// width of its widest option; a ghost select hugs its current label, so the
// chevron stays beside it. The list opens styled like GooseMenu (overlay fill,
// radiusLg, hairline, GooseShadow level 2, 6px inner padding, 32px rows, same
// enter/exit), with a check on the current row and row text aligned with the
// control's text. It flips/shrinks to stay inside the window (12px margin,
// like every overlay).
//   size: "sm" 28 | "md" 34 | "lg" 40; variant: "secondary" | "ghost"
//   model/textRole/valueRole/currentIndex/currentValue/activated: ComboBox API
//   placeholder shows (textSubtle) while nothing is chosen; iconName adds a
//   leading icon; maxVisibleRows caps the list height before it scrolls;
//   emptyText is the list's row when the model is empty.
ComboBox {
    id: control

    property string size: "md"
    property string variant: "secondary"
    property string iconName: ""
    property string placeholder: "Choose"
    property string emptyText: "Nothing to choose"
    property int maxVisibleRows: 8
    property string previewState: ""        // "" | "hover" | "pressed" | "focus"

    readonly property bool hoverActive: enabled && (hovered || previewState === "hover")
    readonly property bool pressActive: enabled && (pressed || popup.visible || previewState === "pressed")
    readonly property bool focusActive: visualFocus || previewState === "focus"
    readonly property bool hasChoice: currentIndex >= 0 && displayText.length > 0
    readonly property int controlHeight: Theme.controlHeight(size)
    readonly property int cornerRadius: Theme.controlRadius(size)
    readonly property int sidePadding: size === "sm" ? GooseMetrics.px(10) : Theme.s3
    readonly property int iconSize: Theme.controlIcon(size)
    readonly property int rowHeight: size === "sm" ? Theme.controlSm : GooseMetrics.compactRow
    readonly property int listPadding: Theme.space(1.5)    // = GooseMenu padding: row radius + padding = radiusLg
    // Row text starts where the control's text starts (after its icon, if any).
    readonly property int rowTextInset: leftPadding - listPadding
    readonly property int indicatorGap: size === "sm" ? GooseMetrics.px(6) : Theme.s2   // = GooseButton spacing

    // ComboBox's widest-text policy ignores a Text contentItem, so measure here.
    // Reading metrics.font re-measures when the interface size changes.
    readonly property real widestText: {
        metrics.font
        model
        let widest = metrics.advanceWidth(placeholder)
        for (let i = 0; i < count; i++)
            widest = Math.max(widest, metrics.advanceWidth(textAt(i)))
        return Math.ceil(widest)
    }
    readonly property real shownTextWidth: {
        metrics.font
        return Math.ceil(metrics.advanceWidth(hasChoice ? displayText : placeholder))
    }

    implicitWidth: variant === "ghost" ? shownTextWidth + leftPadding + rightPadding
                                       : Math.max(2 * controlHeight, widestText + leftPadding + rightPadding)
    implicitHeight: controlHeight
    leftPadding: iconName.length ? sidePadding - GooseMetrics.px(2) + iconSize + Theme.s2 : sidePadding
    rightPadding: sidePadding - GooseMetrics.px(2) + iconSize + indicatorGap
    topPadding: 0
    bottomPadding: 0
    hoverEnabled: true
    opacity: enabled ? 1 : Theme.disabledOpacity
    font.family: Theme.font
    font.pixelSize: Theme.controlFont(size)

    Accessible.description: hasChoice ? "" : placeholder

    FontMetrics {
        id: metrics
        font: control.font
    }

    contentItem: Text {
        text: control.hasChoice ? control.displayText : control.placeholder
        textFormat: Text.PlainText
        font: control.font
        color: control.hasChoice ? Theme.text : Theme.textSubtle
        verticalAlignment: Text.AlignVCenter
        elide: Text.ElideRight
    }

    indicator: GooseIcon {
        readonly property real edgeX: control.width - width - control.sidePadding + GooseMetrics.px(2)
        x: control.variant === "ghost"
           ? Math.min(edgeX, control.leftPadding + Math.min(control.shownTextWidth, control.availableWidth)
                             + control.indicatorGap)
           : edgeX
        y: Math.round((control.height - height) / 2)
        name: "chevrons-up-down"
        size: control.iconSize
        stroke: Theme.iconStroke
        color: control.hoverActive || control.pressActive ? Theme.text : Theme.textMuted
    }

    GooseIcon {
        visible: control.iconName.length > 0
        x: control.sidePadding - GooseMetrics.px(2)
        y: Math.round((control.height - height) / 2)
        name: control.iconName
        size: control.iconSize
        stroke: Theme.iconStroke
        color: Theme.textMuted
    }

    background: Rectangle {
        implicitWidth: GooseMetrics.px(120)
        implicitHeight: control.controlHeight
        radius: control.cornerRadius
        color: control.variant === "ghost"
               ? (control.pressActive ? Theme.pressTint
                  : control.hoverActive ? Theme.hoverTint : Theme.clear)
               : (control.pressActive ? Theme.controlPressed
                  : control.hoverActive ? Theme.controlHover : Theme.control)

        Behavior on color {
            enabled: Theme.motion
            ColorAnimation { duration: Theme.durFast }
        }
    }

    delegate: ItemDelegate {
        id: row
        required property int index
        readonly property bool current: index === control.currentIndex

        width: ListView.view ? ListView.view.width : implicitWidth
        height: control.rowHeight
        text: control.textAt(index)
        highlighted: control.highlightedIndex === index
        hoverEnabled: true
        padding: 0
        leftPadding: control.rowTextInset
        rightPadding: Theme.s2
        font: control.font

        Accessible.name: text
        Accessible.selected: current

        contentItem: Item {
            Text {
                width: parent.width - check.width - Theme.s2
                height: parent.height
                text: row.text
                textFormat: Text.PlainText
                font: row.font
                color: Theme.text
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideRight
            }
            GooseIcon {
                id: check
                x: parent.width - width
                y: Math.round((parent.height - height) / 2)
                visible: row.current
                name: "check"
                size: control.iconSize
                stroke: Theme.iconStroke
                color: Theme.accentText
            }
        }

        // One highlight, as in GooseMenu: ComboBox moves highlightedIndex with the pointer
        // and with the arrow keys, so a row under a resting pointer goes dark once the keys
        // move on, and Enter picks the lit row.
        background: Rectangle {
            radius: Theme.radiusSm
            color: row.down ? Theme.pressTint : row.highlighted ? Theme.hoverTint : Theme.clear
        }
    }

    popup: Popup {
        id: menu

        y: control.height + Theme.s1
        width: Math.max(control.width, control.widestText + 2 * control.listPadding + control.rowTextInset
                        + Theme.s2 + control.iconSize + Theme.s2)
        implicitHeight: Math.min(Math.max(list.contentHeight, control.count === 0 ? control.rowHeight : 0),
                                 control.maxVisibleRows * control.rowHeight) + topPadding + bottomPadding
        padding: control.listPadding
        margins: Theme.s3
        // The background reaches past the panel by the shadow's extent, so the
        // shadow is part of the popup's own layer (see GoosePopup).
        leftInset: -Math.ceil(dropShadow.reachSide)
        rightInset: -Math.ceil(dropShadow.reachSide)
        topInset: -Math.ceil(dropShadow.reachTop)
        bottomInset: -Math.ceil(dropShadow.reachBottom)
        transformOrigin: y < 0 ? Item.Bottom : Item.Top     // flipped above: grow from the control
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutsideParent

        enter: Transition {
            NumberAnimation { property: "opacity"; from: 0; to: 1; duration: Theme.durFast; easing.type: Theme.easeStandard }
            NumberAnimation { property: "scale"; from: 0.97; to: 1; duration: Theme.durBase; easing.type: Theme.easeStandard }
        }
        exit: null                          // closes at once, like GooseMenu

        contentItem: ListView {
            id: list
            clip: true
            implicitHeight: contentHeight
            model: control.popup.visible ? control.delegateModel : null
            currentIndex: control.highlightedIndex
            highlightMoveDuration: 0
            boundsBehavior: Flickable.StopAtBounds
            Text {
                visible: control.count === 0
                x: control.rowTextInset
                width: parent.width - x
                height: control.rowHeight
                text: control.emptyText
                textFormat: Text.PlainText
                font: control.font
                color: Theme.textSubtle
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideRight
            }
            ScrollIndicator.vertical: ScrollIndicator {
                id: indicator
                contentItem: Rectangle {
                    implicitWidth: GooseMetrics.px(3)
                    radius: width / 2
                    color: Theme.lineStrong
                    visible: indicator.size < 1
                }
            }
        }

        background: Item {
            GooseShadow {
                id: dropShadow
                anchors.fill: panel
                radius: Theme.radiusLg
                level: 2
            }
            Rectangle {
                id: panel
                anchors.fill: parent
                anchors.leftMargin: -menu.leftInset
                anchors.rightMargin: -menu.rightInset
                anchors.topMargin: -menu.topInset
                anchors.bottomMargin: -menu.bottomInset
                radius: Theme.radiusLg
                color: Theme.overlay
                // Hairline over the fill, as GooseMenu: the same edge over any window behind the list.
                Rectangle {
                    anchors.fill: parent
                    radius: parent.radius
                    color: "transparent"
                    border.width: Theme.hairline
                    border.color: Theme.line
                }
            }
        }
    }

    GooseFocusRing {
        target: control
        radius: control.cornerRadius
        shown: control.focusActive
    }
}
