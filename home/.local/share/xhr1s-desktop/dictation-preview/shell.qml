//@ pragma AppId xhr1s-dictation-preview
pragma ComponentBehavior: Bound
import QtQuick
import Quickshell

ShellRoot {
    DictationPreviewModel { id: model; onCloseRequested: Qt.quit() }
    FloatingWindow {
        id: window
        title: "Review dictation"
        color: "transparent"
        implicitWidth: 760
        implicitHeight: 480
        minimumSize: Qt.size(640, 380)
        visible: model.privacyAllowed && !model.busy
        onClosed: Qt.quit()
        PreviewContent { anchors.fill: parent; model: model; onDismissRequested: Qt.quit() }
    }
}
