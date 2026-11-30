import QtQuick
import Quickshell
ShellRoot {
    Window {
        visible: true
        width: 1280
        height: 720
        Image {
            id: artwork
            anchors.fill: parent
            source: "file:///home/xhr1s/desktop-staging/backgrounds/assets/dark-aurora.svg"
            sourceSize.width: 1280
            sourceSize.height: 720
            Timer {
                interval: 300
                running: true
                onTriggered: artwork.grabToImage(result => { result.saveToFile("/home/xhr1s/desktop-staging/backgrounds/aurora-preview.png"); Qt.quit(); })
            }
        }
    }
}
