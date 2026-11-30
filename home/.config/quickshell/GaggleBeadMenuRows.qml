pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "goose-style"
import "GaggleBeads.js" as Beads

// The rows of a Messenger bubble's right-click menu (GaggleBeadMenu wraps them in a card of their own; the "+N" list shows them as a page of its
// card). Plain words, no icons, the dock's menu rows (GooseMenuItem):
//
//   Pop out                           (what a click on the bubble does)
//   Open in Messenger                    (the main window)
//   Mark as read                      (only when the bubble has news)
//   Snooze for 1 hour
//   Snooze until tomorrow morning
//   Turn notifications off / on       (a group's bell)
//   ---------------------------------
//   Close bubble
//   Close other bubbles               (only when there are others)
//   Close all bubbles                 (the same, so only when there are others)
//
// Which rows show, and when they are disabled, is GaggleBeads.menuEntries (tested without a window). With the core out of reach every row
// is disabled and a line says why. A row acts and closes the menu; closing a bubble never opens the chat. `titled` puts the bubble's name
// and a way back above the rows. The owner's key handlers call move() and activate(): Up and Down move the light over the rows that can
// act, Enter acts on the lit one.
ColumnLayout {
    id: rows
    required property var strip             // GaggleBeads: the actions
    property var item: null                 // the bubble the menu is for (GaggleBeads.normalizeItem)
    property bool reachable: true
    property int count: 1                   // how many bubbles there are in all
    property bool titled: false
    readonly property var entries: Beads.menuEntries(item, reachable, count)
    // The lit row (its id), moved by the pointer and by the arrow keys.
    property string current: ""
    signal closeRequested(bool animated)
    signal back()

    spacing: 0
    onItemChanged: current = ""

    function actions(): var {
        return entries.filter(entry => entry.id !== undefined && entry.enabled);
    }
    function move(step: int): void {
        const list = actions();
        if (list.length === 0)
            return;
        let at = -1;
        for (let i = 0; i < list.length; ++i)
            if (list[i].id === current)
                at = i;
        current = list[at < 0 ? (step > 0 ? 0 : list.length - 1) : (at + step + list.length) % list.length].id;
    }
    function pick(id: string): void {
        const target = item;
        rows.closeRequested(false);
        if (target !== null)
            rows.strip.menuAction(id, target);
    }
    function activate(): void {
        if (current !== "")
            pick(current);
    }

    RowLayout {
        visible: rows.titled
        Layout.fillWidth: true
        Layout.leftMargin: Theme.s1
        Layout.bottomMargin: Theme.s1
        spacing: Theme.s2
        GooseIconButton {
            objectName: "beadMenuBack"
            size: "sm"
            iconName: "chevron-left"
            hint: "Back to the list"
            onClicked: rows.back()
        }
        Text {
            Layout.fillWidth: true
            text: rows.item !== null ? rows.item.name : ""
            textFormat: Text.PlainText
            elide: Text.ElideRight
            color: Theme.text
            font.family: Theme.font
            font.pixelSize: Theme.fontBody
            font.weight: Theme.weightSemibold
        }
    }

    Repeater {
        model: rows.entries
        delegate: Loader {
            id: slot
            required property var modelData
            Layout.fillWidth: true
            sourceComponent: slot.modelData.separator ? hairline : slot.modelData.note ? line : action
            Component { id: hairline; GooseMenuSeparator {} }
            Component {
                id: line
                GooseMenuItem {
                    objectName: "beadMenuNote"
                    text: slot.modelData.text
                    iconName: ""
                    note: true
                }
            }
            Component {
                id: action
                GooseMenuItem {
                    objectName: "beadMenu_" + slot.modelData.id
                    text: slot.modelData.text
                    iconName: ""
                    enabled: slot.modelData.enabled
                    focusPolicy: Qt.NoFocus
                    highlighted: rows.current === slot.modelData.id
                    onHoveredChanged: if (hovered && enabled) rows.current = slot.modelData.id
                    onTriggered: rows.pick(slot.modelData.id)
                }
            }
        }
    }
}
