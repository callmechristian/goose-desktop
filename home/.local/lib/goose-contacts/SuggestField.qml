pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "GooseStyle.js" as Style

// A labeled text field with a list of suggestions behind a chevron: type anything, or pick one (the editor's Title and Suffix:
// Dr., Prof. Dr., ... / PhD, MD, ...). The text is free; the suggestions are only a shortcut.
ColumnLayout {
    id: field
    property string label: ""
    property alias text: input.text
    property alias placeholderText: input.placeholderText
    property alias input: input
    property var suggestions: []
    signal textEdited()
    signal picked(string value)
    spacing: GooseMetrics.px(5)

    function openSuggestions(): void { dropdown.open(); }
    // Tells the nearest ancestor that counts open popups (the editor) that one opened or closed.
    function bump(delta): void {
        let item = field.parent;
        while (item && item.popupCount === undefined) item = item.parent;
        if (item) item.popupCount += delta;
    }

    MonoLabel { text: field.label; visible: field.label.length > 0 }
    TextField {
        id: input
        Layout.fillWidth: true
        implicitHeight: GooseMetrics.px(38)
        rightPadding: GooseMetrics.px(34)
        color: Style.text
        font.family: Style.font
        font.pixelSize: GooseMetrics.fontBody
        placeholderTextColor: Style.subtle
        onTextEdited: field.textEdited()
        Keys.onDownPressed: dropdown.open()
        background: Rectangle {
            color: "#0E1012"
            radius: GooseMetrics.controlRadius
            border.width: GooseMetrics.border
            border.color: input.activeFocus || dropdown.visible ? Style.accent : Qt.rgba(0.933, 0.918, 0.894, 0.13)
        }
        AbstractButton {
            id: chevron
            objectName: "suggestChevron"
            anchors { right: parent.right; top: parent.top; bottom: parent.bottom }
            width: GooseMetrics.px(32)
            hoverEnabled: true
            focusPolicy: Qt.NoFocus
            Accessible.name: "Show suggestions for " + field.label
            onClicked: dropdown.visible ? dropdown.close() : dropdown.open()
            contentItem: GooseIcon {
                name: "chevron-down"
                size: GooseMetrics.px(12)
                stroke: 2
                color: chevron.hovered ? Style.text : Style.muted
            }
        }
    }
    Popup {
        id: dropdown
        objectName: "suggestPopup"
        parent: input
        y: input.height + GooseMetrics.px(4)
        width: Math.max(input.width, GooseMetrics.px(300))
        padding: GooseMetrics.px(10)
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        onOpened: field.bump(1)
        onClosed: field.bump(-1)
        background: Rectangle {
            radius: GooseMetrics.px(12)
            color: Style.overlay
            border.width: GooseMetrics.border
            border.color: Qt.rgba(0.933, 0.918, 0.894, 0.2)
        }
        contentItem: Flow {
            spacing: GooseMetrics.px(6)
            Repeater {
                model: field.suggestions
                delegate: ChipPill {
                    required property string modelData
                    label: modelData
                    clickable: true
                    onClicked: { input.text = modelData; field.picked(modelData); field.textEdited(); dropdown.close(); }
                }
            }
        }
    }
}
