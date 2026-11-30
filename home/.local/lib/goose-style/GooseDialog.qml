import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

// Modal confirm / alert on GoosePopup: title, body text, Cancel + one action.
// Return accepts; Escape, a scrim click or Cancel rejects (rejected() fires for
// every dismissal that is not an accept). tone "destructive" makes the action a
// danger button and never the default: Cancel takes the focus on open, so a
// reflexive Return dismisses; the action needs a click (or Tab, then Space or
// Return). Extra body content can follow the text as children.
//     GooseDialog {
//         title: "Delete this conversation?"
//         text: "It disappears from History on every device."
//         acceptText: "Delete"; tone: "destructive"
//         onAccepted: session.deleteThread(id)
//     }
GoosePopup {
    id: dialog

    property string text
    property string acceptText: "OK"
    property string rejectText: "Cancel"
    property string tone: "primary"         // primary | destructive
    property bool showReject: true
    property bool dismissable: true         // Escape and scrim clicks reject
    signal accepted()
    signal rejected()

    property bool acceptedOnClose: false

    function accept() {
        acceptedOnClose = true
        accepted()
        close()
    }
    function reject() {
        close()
    }

    modal: true
    placement: "center"
    showClose: false
    preferredWidth: GooseMetrics.px(400)
    closePolicy: dismissable ? Popup.CloseOnEscape | Popup.CloseOnPressOutside : Popup.NoAutoClose
    readonly property bool destructive: tone === "destructive"

    onAboutToShow: acceptedOnClose = false
    onOpened: {
        if (destructive && showReject)
            rejectButton.forceActiveFocus(Qt.OtherFocusReason)
    }
    onClosed: {
        if (!acceptedOnClose)
            rejected()
    }
    // A focused button consumes Return itself; this is Return anywhere else.
    onSubmitted: {
        if (!destructive)
            accept()
    }

    Text {
        Layout.fillWidth: true
        visible: dialog.text.length > 0
        text: dialog.text
        textFormat: Text.PlainText
        wrapMode: Text.Wrap
        lineHeight: 1.15
        color: Theme.textMuted
        font.family: Theme.font
        font.pixelSize: Theme.fontBody
    }

    footer: [
        GooseButton {
            id: rejectButton
            visible: dialog.showReject
            text: dialog.rejectText
            variant: "secondary"
            onClicked: dialog.reject()
        },
        GooseButton {
            text: dialog.acceptText
            variant: dialog.destructive ? "danger" : "primary"
            onClicked: dialog.accept()
        }
    ]
}
