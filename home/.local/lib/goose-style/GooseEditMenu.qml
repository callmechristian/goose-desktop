import QtQuick
import QtQuick.Controls

// Right-click / Shift+F10 / Menu-key edit menu for a text editor.
//     TextArea { Desktop.GooseEditMenu { editor: parent } }
// Only right-button input is intercepted. Native left-click selection,
// dragging, IME, undo and normal editing shortcuts remain with the editor.
// enabled: false turns off the pointer and the shortcuts too. GooseTextField
// and GooseTextArea include one already.
Item {
    id: surface
    required property var editor
    readonly property bool isGooseEditMenu: true
    anchors.fill: parent
    readonly property var menu: menuLoader.item
    readonly property bool writable: editor.enabled && !editor.readOnly
    readonly property bool protectedInput: editor.echoMode !== undefined && editor.echoMode !== TextInput.Normal
    readonly property bool selected: editor.selectionStart !== editor.selectionEnd

    function edit(command) {
        editor.forceActiveFocus()
        command()
    }
    function ensureMenu() {
        menuLoader.active = true
        return menuLoader.item
    }
    function openAt(x, y) {
        ensureMenu().popup(surface, x, y)
    }
    function openAtCursor() {
        const r = editor.cursorRectangle
        openAt(Math.max(0, Math.min(width, r.x)), Math.max(0, Math.min(height, r.y + r.height)))
    }

    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.RightButton
        // This overlay owns the pointer even though it accepts only right
        // clicks. Preserve the editor's text cursor without taking left input.
        cursorShape: Qt.IBeamCursor
        onPressed: event => {
            surface.editor.forceActiveFocus()
            surface.openAt(event.x, event.y)
        }
    }
    // Shortcuts are QObjects, so they do not inherit `enabled` from this Item.
    Shortcut {
        sequence: "Shift+F10"
        enabled: surface.enabled && surface.editor.activeFocus
        onActivated: surface.openAtCursor()
    }
    Shortcut {
        sequence: "Menu"
        enabled: surface.enabled && surface.editor.activeFocus
        onActivated: surface.openAtCursor()
    }

    Loader {
        id: menuLoader
        active: false
        sourceComponent: GooseMenu {
            id: editMenu
            objectName: "gooseEditMenu"

            GooseMenuItem {
                text: "Undo"
                iconName: "undo-2"
                shortcutText: "Ctrl+Z"
                visible: surface.writable
                enabled: surface.writable && surface.editor.canUndo
                onTriggered: surface.edit(() => surface.editor.undo())
            }
            GooseMenuItem {
                text: "Redo"
                iconName: "redo-2"
                shortcutText: "Ctrl+Shift+Z"
                visible: surface.writable
                enabled: surface.writable && surface.editor.canRedo
                onTriggered: surface.edit(() => surface.editor.redo())
            }
            GooseMenuSeparator { visible: surface.writable }
            GooseMenuItem {
                text: "Cut"
                iconName: "scissors"
                shortcutText: "Ctrl+X"
                visible: surface.writable
                enabled: surface.writable && surface.selected && !surface.protectedInput
                onTriggered: surface.edit(() => surface.editor.cut())
            }
            GooseMenuItem {
                text: "Copy"
                iconName: "copy"
                shortcutText: "Ctrl+C"
                enabled: surface.selected && !surface.protectedInput
                onTriggered: surface.edit(() => surface.editor.copy())
            }
            GooseMenuItem {
                text: "Paste"
                iconName: "clipboard-paste"
                shortcutText: "Ctrl+V"
                visible: surface.writable
                enabled: surface.writable && (surface.editor.canPaste || surface.editor.canPasteAttachment === true)
                onTriggered: surface.edit(() => surface.editor.pasteContent ? surface.editor.pasteContent()
                                                                            : surface.editor.paste())
            }
            GooseMenuItem {
                text: "Delete"
                iconName: "trash"
                visible: surface.writable
                enabled: surface.writable && surface.selected
                onTriggered: surface.edit(() => surface.editor.remove(surface.editor.selectionStart,
                                                                      surface.editor.selectionEnd))
            }
            GooseMenuSeparator {}
            GooseMenuItem {
                text: "Select all"
                iconName: "list-checks"
                shortcutText: "Ctrl+A"
                enabled: surface.editor.length > 0
                onTriggered: surface.edit(() => surface.editor.selectAll())
            }
        }
    }
}
