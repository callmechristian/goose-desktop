import QtQuick
import QtQuick.Controls
import Quickshell
import "goose-style"

// A uishot fixture (tests/test_notes_ui.py renders it; see DESIGN.md section 9): the Notes button in a piece of the
// status island, in its looks: no note open, one open, two open with one minimized, and more than three open (the
// count), with the island's neighbours for scale. The notes model runs in test mode with fake windows.
ApplicationWindow {
    id: win
    visible: true
    width: 1000
    height: 150
    color: Theme.bg

    readonly property var minimizedSpace: ({id: -98, name: "special:goose-minimized"})
    function note(address, title, workspace) {
        return {address: address, title: title, workspace: workspace,
                lastIpcObject: {class: "goose-notes", initialClass: "goose-notes", tags: [], workspace: workspace}};
    }
    readonly property var looks: [
        {caption: "Nothing open", windows: []},
        {caption: "One open", windows: [note("a1", "Shopping list · aaaaaa", {id: 2, name: "2"})]},
        {caption: "Two open, one minimized", windows: [note("a1", "Shopping list · aaaaaa", {id: 2, name: "2"}),
                                                        note("b2", "Plan · bbbbbb", minimizedSpace)]},
        {caption: "Five open", windows: [note("a1", "A · aaaaaa", {id: 2, name: "2"}), note("b2", "B · bbbbbb", {id: 2, name: "2"}),
                                         note("c3", "C · cccccc", {id: 3, name: "3"}), note("d4", "D · dddddd", {id: 3, name: "3"}),
                                         note("e5", "E · eeeeee", minimizedSpace)]}
    ]

    Item {
        id: stage
        anchors.fill: parent
        Row {
            anchors.centerIn: parent
            spacing: Theme.s5
            Repeater {
                model: win.looks
                Column {
                    id: look
                    required property var modelData
                    spacing: Theme.s3
                    property NotesModel feed: NotesModel {
                        testMode: true
                        windows: look.modelData.windows
                    }
                    // A piece of the status island: the desktop tools, the notes, the bell.
                    Item {
                        width: island.width
                        height: island.height
                        GooseShadow { anchors.fill: island; radius: Theme.radiusLg; level: 1 }
                        Rectangle {
                            id: island
                            width: row.implicitWidth + 2 * Theme.s1
                            height: Theme.controlLg + 2 * Theme.s1
                            radius: Theme.radiusLg
                            color: Theme.surface
                            Rectangle {
                                anchors.fill: parent
                                radius: parent.radius
                                color: "transparent"
                                border.width: Theme.hairline
                                border.color: Theme.line
                            }
                            Row {
                                id: row
                                anchors.centerIn: parent
                                spacing: Theme.s1
                                PanelButton { iconName: "layout-grid"; hint: "Desktop tools" }
                                NotesSlot { model: look.feed; workspace: ({id: 2, name: "2"}) }
                                PanelButton { iconName: "bell"; hint: "Notifications" }
                            }
                        }
                    }
                    Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        text: look.modelData.caption
                        color: Theme.textMuted
                        font.family: Theme.font
                        font.pixelSize: Theme.fontSmall
                    }
                }
            }
        }
    }
    ShotHelper { target: stage; scanRoot: stage; dest: DEST; delay: 1200 }
}
