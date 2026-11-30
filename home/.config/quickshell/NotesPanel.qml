pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "goose-style"
import "Notes.js" as Notes

// The Notes browser's card (NotesSlot puts it in its PopupWindow), kept apart from the window so a fixture can
// render it:
//
//   Notes                                                         [x]
//   12 notes · 2 open
//   [search] Search notes
//   Shopping list                                              [* On screen]
//   milk · eggs · bread                                  Edited 5 min ago
//   Plan for Monday                                [layers 3] [Minimized]
//   Taxes                                                  [layers Workspace 5]
//   call the shop · book the room                         Edited 3 h ago
//   Old recipe (muted: closed)                            Edited Sep 26
//   Unreadable note (muted: nothing to open)
//   Too large, not plain text, or no access               Edited Aug 2
//   ------------------------------------------------------------------
//   [Up Down] Navigate  [Enter] Open               [All notes] [New note]
//
// Every note, the most recently edited first, with the state of its window (Notes.entries): on screen, on
// another workspace (a badge with its number, no "On screen"), minimized, or closed, which reads muted. The list
// is a ListModel kept in step with the entries note by note (syncRows), so an autosave or a window that moves
// changes the rows it concerns and leaves the scroll position, the hover and the other rows alone. Typing filters by title and
// preview. The search keeps the keyboard: Up and Down move the one cursor (the pill and Ember bar of a `current`
// row; the pointer only tints), Enter opens the cursor's note, Esc clears the search and then closes. A note with
// a window is shown by the dock (windowRequested: the shell restores a minimized window and focuses any other,
// switching workspace if it must); a closed one is opened by the Notes app where the focus is (launchRequested). A
// note the app cannot read (over 1 MiB, not text) is listed, muted, with the reason in place of a preview; clicking
// it or pressing Enter on it does nothing, as the app has nothing to open.
FocusScope {
    id: panel
    required property var feed              // NotesModel
    property var workspace: null            // the workspace this dock is on (a window "here" is on it)
    property bool shown: false              // the popover is open: the list is built and the ages tick
    property real screenWidth: GooseMetrics.px(1280)
    // The dock popovers share GoosePopup's width.
    readonly property int popoverWidth: GooseMetrics.px(400)
    // The list reaches into the card's padding by an inset row's padding, so the rows' tint has room
    // while their text stays on the card's content edge.
    readonly property int listInset: Theme.s3
    readonly property int rowHeight: GooseMetrics.px(56)
    // Taller than this many rows and the list scrolls.
    readonly property int listRows: 5
    // The clock the ages read from: refreshed every 30 s while the popover is open, never when it is closed.
    property double now: Date.now()

    property string query: ""               // what the search holds
    property string currentName: ""         // the note the keyboard cursor is on; the first one while unset or gone
    readonly property var allEntries: shown && feed ? Notes.entries(feed.notes, feed.noteList, workspace) : []
    readonly property var shownEntries: Notes.search(allEntries, query)
    readonly property bool searching: query.trim().length > 0
    readonly property int openCount: allEntries.filter(entry => entry.state !== "closed").length
    readonly property int currentIndex: {
        const at = shownEntries.findIndex(entry => entry.name === currentName);
        return at >= 0 ? at : shownEntries.length > 0 ? 0 : -1;
    }
    readonly property bool failed: !!feed && feed.error !== ""
    // The empty state: no note to list (none at all, or none matching the search), nothing on its way and no notice instead.
    readonly property bool showEmpty: shownEntries.length === 0 && !waiting && !(failed && !feed.loaded)
    // What the list shows, row by row: noteName, noteTitle, notePreview, noteReadable, noteEdited, noteState, noteBadge, notePlace.
    readonly property alias rows: noteRows
    readonly property alias listView: list
    readonly property alias searchField: field
    signal closeRequested(bool animated)
    signal windowRequested(var window)
    signal launchRequested(var command)

    width: card.width
    height: card.height
    focus: true
    Keys.onEscapePressed: panel.closeRequested(true)

    ListModel { id: noteRows }
    onShownEntriesChanged: syncRows(shownEntries)
    Component.onCompleted: syncRows(shownEntries)

    // Brings `noteRows` to `entries`: a row that is already there is changed only in what differs, a note that moved is
    // moved, a new one inserted and the rest dropped, so the list never resets under the pointer.
    function syncRows(entries): void {
        const fields = {noteTitle: "title", notePreview: "preview", noteReadable: "readable", noteEdited: "edited",
                        noteState: "state", noteBadge: "badge", notePlace: "place"};
        for (let i = 0; i < entries.length; i++) {
            const entry = entries[i];
            if (i >= noteRows.count || noteRows.get(i).noteName !== entry.name) {
                let from = -1;
                for (let j = i + 1; j < noteRows.count && from < 0; j++) {
                    if (noteRows.get(j).noteName === entry.name)
                        from = j;
                }
                if (from >= 0)
                    noteRows.move(from, i, 1);
                else
                    noteRows.insert(i, {noteName: entry.name, noteTitle: entry.title, notePreview: entry.preview,
                                        noteReadable: entry.readable, noteEdited: entry.edited, noteState: entry.state, noteBadge: entry.badge,
                                        notePlace: entry.place});
            }
            for (const role in fields) {
                const value = entry[fields[role]];
                if (noteRows.get(i)[role] !== value)
                    noteRows.setProperty(i, role, value);
            }
        }
        if (noteRows.count > entries.length)
            noteRows.remove(entries.length, noteRows.count - entries.length);
    }
    function entryNamed(name): var {
        return shownEntries.find(entry => entry.name === name) || null;
    }

    // A fresh look each time it opens: nothing typed, the cursor on the first note, the keyboard in the search.
    function reset(): void {
        field.text = "";
        currentName = "";
        list.positionViewAtBeginning();
        field.forceActiveFocus();
    }
    function move(delta: int): void {
        if (shownEntries.length === 0)
            return;
        const next = Math.max(0, Math.min(shownEntries.length - 1, currentIndex + delta));
        currentName = shownEntries[next].name;
        list.positionViewAtIndex(next, ListView.Contain);
    }
    function activateEntry(entry): void {
        const action = Notes.activate(entry);
        if (action === null)
            return;
        if (action.kind === "window")
            windowRequested(action.window);
        else
            launchRequested(action.command);
    }
    function activateCurrent(): void {
        if (currentIndex >= 0)
            activateEntry(shownEntries[currentIndex]);
    }
    // "Edited 5 min ago": the Notes app's own wording (notes_core.edited_text), here kept current by `now`.
    function editedText(edited): string {
        const ago = GooseStyle.relativeTime(edited, panel.now, {ago: true});
        return ago.length > 0 ? "Edited " + GooseStyle.midSentence(ago) : "";
    }

    Timer {
        interval: 30000
        repeat: true
        running: panel.shown
        triggeredOnStart: true
        onTriggered: panel.now = Date.now()
    }
    // Nothing has been read yet. The skeleton waits a moment, so a quick read goes straight to the list.
    readonly property bool waiting: shown && !!feed && !feed.loaded && feed.error === ""
    onWaitingChanged: {
        skeletonDelay.elapsed = false;
        if (waiting)
            skeletonDelay.restart();
        else
            skeletonDelay.stop();
    }
    Timer {
        id: skeletonDelay
        property bool elapsed: false
        interval: 200
        onTriggered: elapsed = true
    }

    GooseCard {
        id: card
        Accessible.name: "Notes"
        width: Math.min(panel.popoverWidth, panel.screenWidth - 2 * GooseMetrics.gap)
        height: implicitHeight
        fill: Theme.overlay
        elevation: 2
        padding: Theme.s4
        spacing: 0

        // Header (GoosePopup anatomy): the title with what there is below it, and the close X.
        RowLayout {
            Layout.fillWidth: true
            Layout.bottomMargin: Theme.s3
            spacing: Theme.s2
            ColumnLayout {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignTop
                spacing: Theme.space(0.5)
                Text {
                    id: title
                    Layout.fillWidth: true
                    text: "Notes"
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    color: Theme.text
                    font.family: Theme.font
                    font.pixelSize: Theme.fontTitle
                    font.weight: Theme.weightSemibold
                    font.letterSpacing: Theme.trackingTight
                }
                Text {
                    objectName: "notesSummary"
                    Layout.fillWidth: true
                    visible: text.length > 0
                    text: Notes.summary(panel.allEntries.length, panel.shownEntries.length, panel.openCount, panel.searching)
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    color: Theme.textMuted
                    font.family: Theme.font
                    font.pixelSize: Theme.fontSmall
                }
            }
            // On the title's line without growing it; the X's ink ends on the content edge.
            Item {
                Layout.alignment: Qt.AlignTop
                Layout.preferredWidth: closeButton.implicitWidth
                Layout.preferredHeight: title.implicitHeight
                Layout.rightMargin: -Theme.space(1.5)
                GooseIconButton {
                    id: closeButton
                    objectName: "notesClose"
                    anchors.verticalCenter: parent.verticalCenter
                    size: "sm"
                    iconName: "x"
                    hint: "Close"
                    onClicked: panel.closeRequested(true)
                }
            }
        }

        GooseSearchField {
            id: field
            objectName: "notesSearch"
            Layout.fillWidth: true
            Layout.bottomMargin: Theme.s2
            placeholderText: "Search notes"
            focus: true
            Accessible.name: "Search notes"
            // The cursor goes back to the first match whenever the words change.
            onTextChanged: {
                panel.currentName = "";
                panel.query = text;
                Qt.callLater(list.positionViewAtBeginning);
            }
            Keys.onUpPressed: panel.move(-1)
            Keys.onDownPressed: panel.move(1)
            Keys.onReturnPressed: panel.activateCurrent()
            Keys.onEnterPressed: panel.activateCurrent()
        }

        // An error that keeps the surface usable: what happened, then Try again.
        GooseNotice {
            objectName: "notesError"
            Layout.fillWidth: true
            Layout.topMargin: Theme.s1
            Layout.bottomMargin: Theme.s2
            visible: panel.failed
            tone: "danger"
            heading: "Can't read your notes"
            text: panel.feed ? panel.feed.error : ""
            maximumLines: 3
            actionText: "Try again"
            actionIconName: "refresh-cw"
            onActionTriggered: panel.feed.refresh()
        }

        // The list keeps one height while the search narrows it, so the card never jumps under the pointer:
        // the room the whole list needs (five rows at most, and enough for the empty state a search can end
        // in) or, with no notes, the room of whatever stands in for them.
        Item {
            id: listArea
            Layout.fillWidth: true
            Layout.leftMargin: -panel.listInset
            Layout.rightMargin: -panel.listInset
            Layout.preferredHeight: panel.allEntries.length > 0
                ? Math.max(Math.min(panel.allEntries.length, panel.listRows) * panel.rowHeight, emptyState.implicitHeight)
                : panel.showEmpty ? emptyState.implicitHeight : panel.waiting ? skeleton.implicitHeight + 2 * Theme.s2 : 0
            ListView {
                id: list
                objectName: "notesList"
                anchors.fill: parent
                visible: panel.shownEntries.length > 0
                clip: true
                spacing: 0
                boundsBehavior: Flickable.StopAtBounds
                model: noteRows
                ScrollBar.vertical: GooseScrollBar {}
                delegate: noteRow
            }
            // More below: the list fades into the card's bottom edge.
            Rectangle {
                anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
                height: Theme.s6
                visible: list.visible && list.contentHeight > list.height && !list.atYEnd
                gradient: Gradient {
                    GradientStop { position: 0; color: Theme.alpha(Theme.overlay, 0) }
                    GradientStop { position: 1; color: Theme.overlay }
                }
            }
            // Loading: shaped like the list it stands in for (a title, a line of preview).
            Column {
                id: skeleton
                objectName: "notesSkeleton"
                anchors { left: parent.left; right: parent.right; top: parent.top }
                anchors { leftMargin: panel.listInset; rightMargin: panel.listInset; topMargin: Theme.s2 }
                visible: panel.waiting && skeletonDelay.elapsed
                spacing: Theme.s4
                Repeater {
                    model: 3
                    Column {
                        width: parent.width
                        spacing: Theme.s2
                        GooseSkeleton { width: parent.width * 0.5; height: Theme.s3 }
                        GooseSkeleton { width: parent.width * 0.8; height: Theme.s3 }
                    }
                }
            }
            GooseEmptyState {
                id: emptyState
                objectName: "notesEmpty"
                anchors.centerIn: parent
                width: Math.min(parent.width, implicitWidth)
                visible: panel.showEmpty
                compact: true
                iconName: panel.searching ? "search" : "notebook-pen"
                title: panel.searching ? "No matching notes" : "No notes yet"
                body: panel.searching ? "Try another word." : "Start one with New note or Super+Shift+N."
            }
        }

        GooseDivider {
            Layout.topMargin: Theme.s2
            Layout.bottomMargin: Theme.s2
        }
        // The two ways on from here, the primary one last, then the keys under them: the card is too narrow
        // for both on one line. The rows never ask the card for more width than it has.
        RowLayout {
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            spacing: Theme.s2
            GooseButton {
                objectName: "notesAll"
                size: "sm"
                variant: "ghost"
                flushStart: true
                iconName: "list-checks"
                text: "All notes"
                hint: "Browse every note in a window"
                onClicked: panel.launchRequested(Notes.listCommand())
            }
            Item { Layout.fillWidth: true }
            GooseButton {
                objectName: "notesNew"
                size: "sm"
                variant: "secondary"
                iconName: "plus"
                text: "New note"
                hint: "Start a note \u00b7 Super+Shift+N"
                onClicked: panel.launchRequested(Notes.newCommand())
            }
        }
        // The key legend, s3 apart in this tight popover: navigation, then what Enter does, then Esc.
        RowLayout {
            objectName: "notesLegend"
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            Layout.topMargin: Theme.s2
            Layout.bottomMargin: Theme.s1
            spacing: Theme.s3
            // Nothing to move through or open while there is no row.
            GooseKeyHint { visible: panel.shownEntries.length > 0; keys: "Up+Down"; label: "Navigate" }
            GooseKeyHint { visible: panel.shownEntries.length > 0; keys: "Enter"; label: "Open" }
            GooseKeyHint { keys: "Esc"; label: "Close" }
            Item { Layout.fillWidth: true }
        }
    }

    // One note: a quiet row when it is closed. The state sits on the right edge with the age under it.
    Component {
        id: noteRow
        GooseRow {
            id: row
            required property int index
            required property string noteName
            required property string noteTitle
            required property string notePreview
            required property bool noteReadable
            required property real noteEdited
            required property string noteState
            required property int noteBadge
            required property string notePlace
            objectName: "notesRow-" + noteName
            width: ListView.view ? ListView.view.width : 0
            height: panel.rowHeight
            inset: true
            // A note that cannot be opened has nothing to click, unless a window is there to show.
            clickable: noteReadable || noteState !== "closed"
            chevron: false
            focusPolicy: Qt.NoFocus
            current: panel.currentIndex === index
            muted: noteState === "closed" || !noteReadable
            first: index === 0
            last: index === noteRows.count - 1
            title: noteTitle
            subtitle: noteReadable ? notePreview : Notes.UNREADABLE
            subtitleLines: 1
            readonly property string edited: panel.editedText(noteEdited)
            Accessible.name: noteTitle
            Accessible.description: [Notes.stateText({state: noteState, badge: noteBadge, place: notePlace}), edited, noteReadable ? notePreview : Notes.UNREADABLE]
                .filter(part => part.length > 0).map(part => /[.!?…]$/.test(part) ? part : part + ".").join(" ")
            onClicked: panel.activateEntry(panel.entryNamed(noteName))
            trailing: ColumnLayout {
                spacing: Theme.space(0.5)
                RowLayout {
                    Layout.alignment: Qt.AlignRight
                    visible: row.noteState !== "closed"
                    spacing: Theme.s1
                    // Where the window is when that is not here: a minimized one says where it goes back to, one
                    // on another workspace says which (and is not "on screen": it is not on this one).
                    GooseBadge {
                        objectName: "notesWorkspace"
                        visible: row.noteState === "elsewhere" || (row.noteState === "minimized" && row.noteBadge > 0)
                        size: "sm"
                        iconName: "layers"
                        text: row.noteState === "elsewhere" ? row.notePlace : String(row.noteBadge)
                        Accessible.name: row.noteState === "elsewhere" ? row.notePlace : "Workspace " + row.noteBadge
                    }
                    GooseBadge {
                        objectName: "notesMinimized"
                        visible: row.noteState === "minimized"
                        size: "sm"
                        iconName: "minimize-2"
                        text: "Minimized"
                    }
                    GooseBadge {
                        objectName: "notesOnScreen"
                        visible: row.noteState === "here"
                        size: "sm"
                        dot: true
                        text: "On screen"
                    }
                }
                Text {
                    Layout.alignment: Qt.AlignRight
                    visible: text.length > 0
                    text: row.edited
                    textFormat: Text.PlainText
                    color: Theme.textSubtle
                    font.family: Theme.font
                    font.pixelSize: Theme.fontCaption
                    font.features: { "tnum": 1 }
                }
            }
        }
    }
}
