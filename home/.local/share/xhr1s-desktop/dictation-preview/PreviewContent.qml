pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "GooseStyle.js" as Goose

Rectangle {
    id: content
    required property DictationPreviewModel model
    signal dismissRequested()
    color: Goose.surface
    radius: Goose.radius
    border { width: 1; color: Goose.border }
    Keys.onEscapePressed: content.dismissRequested()
    component ActionButton: Button {
        id: button
        property bool primary: false
        implicitHeight: 38
        padding: 12
        contentItem: Text {
            text: button.text
            textFormat: Text.PlainText
            font { family: Goose.font; pixelSize: 13; weight: button.primary ? Font.DemiBold : Font.Normal }
            color: button.enabled ? (button.primary ? Goose.background : Goose.text) : Goose.quiet
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
        }
        background: Rectangle {
            radius: Goose.controlRadius
            color: button.enabled && button.primary ? (button.hovered ? Goose.focus : Goose.accent)
                : button.hovered ? Goose.pressed : Goose.raised
            border.color: button.activeFocus ? Goose.keyboardFocus : Goose.border
        }
    }
    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 22
        spacing: 12
        RowLayout {
            Layout.fillWidth: true
            Text {
                text: content.model.mode === "agent" ? "Voice to GoOSe" : "Review dictation"
                textFormat: Text.PlainText
                color: Goose.text
                font { family: Goose.font; pixelSize: 22; bold: true }
                Layout.fillWidth: true
            }
            ActionButton { text: "Close"; onClicked: content.dismissRequested(); Accessible.name: "Close preview; keep voice draft" }
        }
        Text {
            Layout.fillWidth: true
            text: content.model.mode === "agent"
                ? "Transcribed on this laptop. Review this saved draft before sending it to GoOSe. Audio stays local."
                : "Transcribed on this laptop. Edit before pasting" + (content.model.targetLabel ? " into " + content.model.targetLabel : "") + "."
            textFormat: Text.PlainText
            color: Goose.muted
            font { family: Goose.font; pixelSize: 13 }
            wrapMode: Text.WordWrap
        }
        ScrollView {
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            background: Rectangle {
                color: Goose.background
                border { width: 1; color: editor.activeFocus ? Goose.focus : Goose.border }
                radius: Goose.controlRadius
            }
            TextArea {
                id: editor
                objectName: "dictationEditor"
                text: content.model.textBuffer
                onTextChanged: if (content.model.textBuffer !== text) content.model.textBuffer = text
                readOnly: !content.model.loaded || content.model.busy
                textFormat: TextEdit.PlainText
                wrapMode: TextEdit.Wrap
                color: Goose.text
                background: null
                selectionColor: Goose.pressed
                selectedTextColor: Goose.text
                placeholderTextColor: Goose.quiet
                font { family: Goose.font; pixelSize: 16 }
                padding: 14
                selectByMouse: true
                persistentSelection: true
                placeholderText: "No voice draft is available."
                Accessible.name: "Editable dictation transcript"
                Keys.onEscapePressed: content.dismissRequested()
                Component.onCompleted: forceActiveFocus()
            }
        }
        Text {
            Layout.fillWidth: true
            visible: content.model.mode === "dictation" && !content.model.pasteAvailable && content.model.loaded
            text: content.model.pasteReason || "Direct paste is unavailable for the original window. Use Copy, then paste where you want."
            textFormat: Text.PlainText
            color: Goose.focus
            font { family: Goose.font; pixelSize: 12 }
            wrapMode: Text.WordWrap
        }
        Text {
            Layout.fillWidth: true
            visible: content.model.message.length > 0 || content.model.textBuffer.length > 8000
            text: content.model.textBuffer.length > 8000 ? "Shorten this draft to 8,000 characters before sending." : content.model.message
            textFormat: Text.PlainText
            color: Goose.focus
            font { family: Goose.font; pixelSize: 12 }
            wrapMode: Text.WordWrap
        }
        RowLayout {
            Layout.fillWidth: true
            ActionButton { text: "Discard"; enabled: content.model.loaded && !content.model.busy; onClicked: content.model.deliver("discard") }
            Item { Layout.fillWidth: true }
            ActionButton { text: "Copy"; enabled: content.model.canDeliver; onClicked: content.model.deliver("copy") }
            ActionButton {
                primary: true
                text: content.model.mode === "agent" ? "Send to GoOSe" : "Paste to original app"
                enabled: content.model.canDeliver && (content.model.mode === "agent" || content.model.pasteAvailable)
                onClicked: content.model.deliver(content.model.mode === "agent" ? "agent" : "paste")
            }
        }
        Text {
            text: "Escape closes this preview. Your draft remains available for up to 10 minutes."
            textFormat: Text.PlainText
            color: Goose.quiet
            font { family: Goose.font; pixelSize: 11 }
        }
    }
}
