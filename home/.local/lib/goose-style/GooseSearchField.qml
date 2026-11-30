import QtQuick
import QtQuick.Controls

// GooseTextField with a search icon and a clear button that appears once
// there is text. Escape clears; with nothing to clear it passes through, so
// an enclosing popup can close.
GooseTextField {
    id: field

    signal cleared()

    function clearSearch() {
        if (text.length === 0)
            return
        clear()
        cleared()
    }

    readonly property int clearInset: GooseMetrics.px(size === "sm" ? 3 : 4)

    leadingIconName: "search"
    placeholderText: "Search"
    inputMethodHints: Qt.ImhNoPredictiveText
    trailingWidth: clearButton.visible ? clearButton.width - sidePadding + 2 * clearInset : 0

    Keys.onEscapePressed: event => {
        if (text.length > 0 && !readOnly) {
            clearSearch()
            event.accepted = true
        } else {
            event.accepted = false
        }
    }

    GooseIconButton {
        id: clearButton
        visible: field.text.length > 0 && !field.readOnly && field.enabled
        width: field.controlHeight - 2 * field.clearInset
        height: width
        x: field.width - width - field.clearInset
        y: field.clearInset
        size: "sm"
        iconName: "x"
        iconSize: Theme.iconXs
        hint: "Clear search"
        focusPolicy: Qt.NoFocus
        onClicked: {
            field.clearSearch()
            field.forceActiveFocus()
        }
    }
}
