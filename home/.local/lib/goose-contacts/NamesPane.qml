pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "Tier.js" as Tier

// Fix names (CONTACTS-HUB.md 9.7): names that break "Given Family", each with the name the model proposes. A row
// shows the saved name struck through, an arrow, the proposed name, the other names it was built from as evidence
// chips ("WhatsApp: Ana Popescu") and the words moved out of the name as a note chip. Enter accepts, E edits (given
// and family inline, Enter saves), S skips, the arrow keys move between rows. "Accept all confident" takes every
// proposal of at least 80% in one go, and "Undo last batch" puts the previous names and notes back.
// Decisions leave the list at once and are written by the store in small batches (one snapshot each).
Item {
    id: pane
    property var store: null
    property bool active: false
    property var tiers: []
    readonly property real confidentAt: 0.8
    readonly property var rows: {
        const hidden = pane.store ? pane.store.namesHidden : ({});
        return pane.store ? pane.store.namesItems.filter(entry => !hidden[entry.uid]) : [];
    }
    // "Accept all confident" never takes a proposal that replaces the saved name ("Mama" to "Ana Popescu"): each
    // of those needs its own Enter. The ones it leaves out are counted in the button.
    function isSure(entry) { return entry.proposal.confidence >= pane.confidentAt; }
    readonly property int confidentCount: rows.filter(entry => pane.isSure(entry) && !entry.keeps).length
    readonly property int checkCount: rows.filter(entry => pane.isSure(entry) && !!entry.keeps).length
    readonly property alias currentIndex: list.currentIndex
    readonly property bool listFocused: list.activeFocus
    property string editingUid: ""
    readonly property bool editing: editingUid.length > 0
    property int wantIndex: 0
    signal closeRequested()

    function currentEntry() { return list.currentIndex >= 0 && list.currentIndex < pane.rows.length ? pane.rows[list.currentIndex] : null; }
    function open(): void {
        pane.editingUid = "";
        pane.wantIndex = 0;
        if (pane.store) pane.store.refreshNames();
        Qt.callLater(() => pane.focusList());
    }
    function focusList(): void {
        list.forceActiveFocus();
        if (list.currentIndex < 0 && list.count > 0) list.currentIndex = 0;
    }
    onRowsChanged: {
        const keep = Math.min(pane.wantIndex, pane.rows.length - 1);
        Qt.callLater(() => { if (pane.rows.length) list.currentIndex = Math.max(0, keep); });
    }

    function itemOf(entry, skip) {
        if (skip) return {uid: entry.uid, skip: true};
        const found = {uid: entry.uid, given: entry.proposal.given, middle: entry.proposal.middle || "", family: entry.proposal.family};
        if (entry.proposal.prefix || entry.proposal.suffix) { found.prefix = entry.proposal.prefix || ""; found.suffix = entry.proposal.suffix || ""; }
        if (entry.proposal.note_add) found.note_add = entry.proposal.note_add;
        return found;
    }
    function accept(): void {
        const entry = pane.currentEntry();
        if (!entry || pane.editing) return;
        pane.wantIndex = list.currentIndex;
        pane.store.stageNames(pane.itemOf(entry, false));
    }
    function skip(): void {
        const entry = pane.currentEntry();
        if (!entry || pane.editing) return;
        pane.wantIndex = list.currentIndex;
        pane.store.stageNames(pane.itemOf(entry, true));
    }
    function startEdit(): void {
        const entry = pane.currentEntry();
        if (!entry || pane.editing) return;
        pane.editingUid = entry.uid;
    }
    function cancelEdit(): void {
        pane.editingUid = "";
        pane.focusList();
    }
    // Saves the edited name; false when it has no given name.
    function commitEdit(given, middle, family): bool {
        const entry = pane.currentEntry();
        const name = given.trim();
        if (!entry || !name.length || entry.uid !== pane.editingUid) return false;
        const last = family.trim();
        const item = {uid: entry.uid, given: name, middle: middle.trim(), family: last};
        if (entry.proposal.prefix || entry.proposal.suffix) { item.prefix = entry.proposal.prefix || ""; item.suffix = entry.proposal.suffix || ""; }
        if (entry.proposal.note_add) item.note_add = entry.proposal.note_add;
        pane.wantIndex = list.currentIndex;
        pane.editingUid = "";
        pane.store.stageNames(item);
        pane.focusList();
        return true;
    }
    function acceptConfident(): void {
        if (!pane.store || pane.editing) return;
        const items = pane.rows.filter(entry => pane.isSure(entry) && !entry.keeps).map(entry => pane.itemOf(entry, false));
        if (!items.length) return;
        pane.wantIndex = 0;
        pane.store.stageNamesMany(items);
        pane.focusList();
    }
    // Test hook for the IPC handler: accept, skip, edit, cancel, confident, undo, next, previous.
    function perform(action): bool {
        if (action === "accept") pane.accept();
        else if (action === "skip") pane.skip();
        else if (action === "edit") pane.startEdit();
        else if (action === "cancel") pane.cancelEdit();
        else if (action === "confident") pane.acceptConfident();
        else if (action === "undo") pane.store.undoNames();
        else if (action === "next") list.incrementCurrentIndex();
        else if (action === "previous") list.decrementCurrentIndex();
        else return false;
        return true;
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0
        Text {
            Layout.fillWidth: true
            Layout.leftMargin: GooseMetrics.px(16)
            Layout.rightMargin: GooseMetrics.px(16)
            Layout.bottomMargin: GooseMetrics.px(10)
            text: "These names don't read “Given Family”. Check each fix and accept it, edit it or skip it."
            color: Style.muted
            font.family: Style.font
            font.pixelSize: GooseMetrics.px(13.5)
            lineHeight: 1.15
            wrapMode: Text.WordWrap
        }
        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: GooseMetrics.px(12)
            Layout.rightMargin: GooseMetrics.px(12)
            Layout.bottomMargin: GooseMetrics.px(6)
            spacing: GooseMetrics.px(8)
            ContactButton {
                objectName: "namesAcceptConfident"
                primary: true
                iconName: "check"
                text: "Accept all confident (" + pane.confidentCount + ")" + (pane.checkCount > 0 ? " · " + pane.checkCount + " to check" : "")
                enabled: pane.confidentCount > 0 && !pane.editing
                Accessible.name: "Accept all " + pane.confidentCount + " confident name fixes, " + pane.checkCount + " to check one by one"
                onClicked: pane.acceptConfident()
            }
            ContactButton {
                objectName: "namesUndo"
                visible: pane.store && pane.store.namesUndoStack.length > 0
                iconName: "undo-2"
                text: "Undo last batch"
                Accessible.name: "Undo the last batch of name fixes"
                onClicked: pane.store.undoNames()
            }
            Item { Layout.fillWidth: true }
        }
        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: GooseMetrics.px(16)
            Layout.rightMargin: GooseMetrics.px(16)
            Layout.bottomMargin: GooseMetrics.px(4)
            spacing: GooseMetrics.px(8)
            MonoLabel {
                objectName: "namesCount"
                text: pane.rows.length + (pane.rows.length === 1 ? " name" : " names")
            }
            Text {
                objectName: "namesLine"
                Layout.fillWidth: true
                visible: pane.store && pane.store.namesLine.length > 0
                text: pane.store ? "· " + pane.store.namesLine : ""
                color: pane.store && pane.store.namesLineFailed ? Style.red : Style.subtle
                font.family: Style.font
                font.pixelSize: GooseMetrics.fontSmall
                elide: Text.ElideRight
            }
            Item { Layout.fillWidth: true; visible: !(pane.store && pane.store.namesLine.length > 0) }
        }
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true
            ListView {
                id: list
                objectName: "namesList"
                anchors.fill: parent
                clip: true
                model: pane.rows
                keyNavigationEnabled: true
                highlightFollowsCurrentItem: true
                boundsBehavior: Flickable.StopAtBounds
                spacing: GooseMetrics.px(2)
                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded; width: GooseMetrics.px(6) }
                Keys.onPressed: event => {
                    if (event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier)) return;
                    if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) pane.accept();
                    else if (event.key === Qt.Key_E) pane.startEdit();
                    else if (event.key === Qt.Key_S) pane.skip();
                    else return;
                    event.accepted = true;
                }
                delegate: Item {
                    id: row
                    required property var modelData
                    required property int index
                    readonly property bool current: ListView.isCurrentItem
                    readonly property bool editing: pane.editingUid === modelData.uid
                    readonly property var proposal: modelData.proposal
                    readonly property bool confident: proposal.confidence >= pane.confidentAt
                    // "Prof. Dr. → Title": the honorific the proposal puts in N's prefix / suffix.
                    readonly property string titleMove: {
                        const current = modelData.current;
                        const parts = [];
                        if (proposal.prefix && proposal.prefix !== (current.prefix || "")) parts.push(proposal.prefix + " → Title");
                        if (proposal.suffix && proposal.suffix !== (current.suffix || "")) parts.push(proposal.suffix + " → Suffix");
                        return parts.join(" · ");
                    }
                    width: ListView.view ? ListView.view.width : 0
                    height: body.implicitHeight + 2 * GooseMetrics.px(10)

                    Rectangle {
                        anchors { fill: parent; leftMargin: GooseMetrics.px(6); rightMargin: GooseMetrics.px(6) }
                        radius: GooseMetrics.cardRadius
                        color: row.current ? Qt.rgba(0.851, 0.545, 0.373, 0.07) : rowHover.hovered ? Qt.rgba(0.933, 0.918, 0.894, 0.04) : "transparent"
                        border.width: row.current ? GooseMetrics.border : 0
                        border.color: Qt.rgba(0.851, 0.545, 0.373, list.activeFocus || row.editing ? 0.55 : 0.25)
                    }
                    HoverHandler { id: rowHover }
                    TapHandler { onTapped: { list.currentIndex = row.index; if (!row.editing) list.forceActiveFocus(); } }

                    RowLayout {
                        id: body
                        anchors { left: parent.left; right: parent.right; top: parent.top; leftMargin: GooseMetrics.px(16); rightMargin: GooseMetrics.px(16); topMargin: GooseMetrics.px(10) }
                        spacing: GooseMetrics.px(12)
                        ContactMark {
                            Layout.alignment: Qt.AlignTop
                            name: row.proposal.fn
                            photo: row.modelData.contact.photo || ""
                            tier: row.modelData.contact.tier || ""
                            tiers: pane.tiers
                            size: GooseMetrics.px(42)
                        }
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: GooseMetrics.px(5)
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: GooseMetrics.px(8)
                                Text {
                                    objectName: "namesCurrent"
                                    Layout.fillWidth: true
                                    text: row.modelData.current.fn
                                    color: Style.subtle
                                    font.family: Style.font
                                    font.pixelSize: GooseMetrics.px(13.5)
                                    font.strikeout: true
                                    elide: Text.ElideRight
                                }
                                Text {
                                    objectName: "namesConfidence"
                                    text: Math.round(row.proposal.confidence * 100) + "%"
                                    color: row.confident ? Style.green : Style.subtle
                                    font.family: Style.mono
                                    font.pixelSize: GooseMetrics.px(11)
                                    font.weight: Font.DemiBold
                                }
                            }
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: GooseMetrics.px(7)
                                GooseIcon {
                                    Layout.alignment: Qt.AlignVCenter
                                    name: "arrow-right"
                                    size: GooseMetrics.px(16)
                                    stroke: 2
                                    color: Style.focus
                                }
                                Text {
                                    objectName: "namesProposed"
                                    visible: !row.editing
                                    Layout.fillWidth: true
                                    text: row.proposal.fn
                                    color: Style.text
                                    font.family: Style.font
                                    font.pixelSize: GooseMetrics.px(18)
                                    font.weight: Font.Bold
                                    font.letterSpacing: -0.3
                                    elide: Text.ElideRight
                                }
                                NameField {
                                    id: givenField
                                    objectName: "namesGiven"
                                    visible: row.editing
                                    Layout.fillWidth: true
                                    placeholderText: "Given name"
                                    text: row.proposal.given
                                    KeyNavigation.tab: middleField
                                    onAccepted: pane.commitEdit(givenField.text, middleField.text, familyField.text)
                                }
                                NameField {
                                    id: middleField
                                    objectName: "namesMiddle"
                                    visible: row.editing
                                    Layout.fillWidth: true
                                    placeholderText: "Middle name"
                                    text: row.proposal.middle || ""
                                    KeyNavigation.tab: familyField
                                    onAccepted: pane.commitEdit(givenField.text, middleField.text, familyField.text)
                                }
                                NameField {
                                    id: familyField
                                    objectName: "namesFamily"
                                    visible: row.editing
                                    Layout.fillWidth: true
                                    placeholderText: "Family name"
                                    text: row.proposal.family
                                    KeyNavigation.tab: givenField
                                    onAccepted: pane.commitEdit(givenField.text, middleField.text, familyField.text)
                                }
                            }
                            Flow {
                                objectName: "namesChips"
                                Layout.fillWidth: true
                                spacing: GooseMetrics.px(5)
                                visible: row.modelData.evidence.length > 0 || !!row.proposal.note_add || !!row.modelData.keeps || !!row.modelData.kinship || row.titleMove.length > 0
                                Chip {
                                    objectName: "namesTitleChip"
                                    visible: row.titleMove.length > 0
                                    note: true
                                    source: "Moves"
                                    label: row.titleMove
                                }
                                Repeater {
                                    model: row.modelData.evidence
                                    delegate: Chip {
                                        required property var modelData
                                        source: modelData.source
                                        label: modelData.name
                                    }
                                }
                                Chip {
                                    objectName: "namesKeepsChip"
                                    visible: !!row.modelData.keeps
                                    note: true
                                    colon: false
                                    source: "Keeps “" + (row.modelData.keeps || "") + "” as nickname"
                                }
                                Chip {
                                    objectName: "namesFamilyChip"
                                    visible: !!row.modelData.kinship
                                    hint: true
                                    colon: false
                                    source: "Family?"
                                }
                                Chip {
                                    objectName: "namesNoteChip"
                                    visible: !!row.proposal.note_add
                                    note: true
                                    source: "Note"
                                    label: row.proposal.note_add || ""
                                }
                            }
                            RowLayout {
                                objectName: "namesActions"
                                visible: row.current
                                Layout.topMargin: GooseMetrics.px(3)
                                spacing: GooseMetrics.px(6)
                                ActionButton {
                                    objectName: "namesAccept"
                                    visible: !row.editing
                                    primary: true
                                    text: "Accept"
                                    key: "Enter"
                                    onClicked: { list.currentIndex = row.index; pane.accept(); }
                                }
                                ActionButton {
                                    objectName: "namesSave"
                                    visible: row.editing
                                    primary: true
                                    text: "Save"
                                    key: "Enter"
                                    onClicked: pane.commitEdit(givenField.text, middleField.text, familyField.text)
                                }
                                ActionButton {
                                    objectName: "namesEdit"
                                    visible: !row.editing
                                    text: "Edit"
                                    key: "E"
                                    onClicked: { list.currentIndex = row.index; pane.startEdit(); }
                                }
                                ActionButton {
                                    objectName: "namesCancel"
                                    visible: row.editing
                                    text: "Cancel"
                                    key: "Esc"
                                    onClicked: pane.cancelEdit()
                                }
                                ActionButton {
                                    objectName: "namesSkip"
                                    visible: !row.editing
                                    text: "Skip"
                                    key: "S"
                                    onClicked: { list.currentIndex = row.index; pane.skip(); }
                                }
                                Item { Layout.fillWidth: true }
                            }
                        }
                    }
                    // Editing: focus the given-name field; Escape (the shell leaves it to us) cancels.
                    onEditingChanged: if (editing) Qt.callLater(() => { givenField.forceActiveFocus(); givenField.selectAll(); })
                }
            }
            Text {
                anchors.centerIn: parent
                width: parent.width - 2 * GooseMetrics.px(32)
                visible: pane.store && pane.store.namesLoaded && pane.rows.length === 0
                text: pane.store && pane.store.namesBusy ? "Saving…" : "No names need fixing."
                color: Style.muted
                font.family: Style.font
                font.pixelSize: GooseMetrics.fontBody
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
            }
        }
    }

    // ---- A little pill: "WhatsApp: Ana Popescu"; the note chip is Ember-tinted
    component Chip: Rectangle {
        id: chip
        property string source: ""
        property string label: ""
        property bool note: false
        property bool hint: false
        property bool colon: true
        implicitHeight: GooseMetrics.px(22)
        implicitWidth: Math.min(chipRow.implicitWidth + 2 * GooseMetrics.px(8), GooseMetrics.px(250))
        radius: height / 2
        color: chip.note ? Qt.rgba(0.851, 0.545, 0.373, 0.14) : chip.hint ? Qt.rgba(0.659, 0.725, 0.604, 0.14) : "#171B1D"
        border.width: GooseMetrics.border
        border.color: chip.note ? Qt.rgba(0.851, 0.545, 0.373, 0.5) : chip.hint ? Qt.rgba(0.659, 0.725, 0.604, 0.5) : Qt.rgba(0.933, 0.918, 0.894, 0.13)
        Row {
            id: chipRow
            anchors.verticalCenter: parent.verticalCenter
            x: GooseMetrics.px(8)
            spacing: GooseMetrics.px(4)
            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: chip.source + (chip.colon ? ":" : "")
                color: chip.note ? Style.focus : chip.hint ? Style.green : Style.subtle
                font.family: Style.font
                font.pixelSize: GooseMetrics.px(11.5)
                font.weight: Font.DemiBold
            }
            Text {
                anchors.verticalCenter: parent.verticalCenter
                width: Math.min(implicitWidth, GooseMetrics.px(250) - 2 * GooseMetrics.px(8) - GooseMetrics.px(4) - 60)
                visible: chip.label.length > 0
                text: chip.label
                color: chip.note ? Style.text : Style.muted
                font.family: Style.font
                font.pixelSize: GooseMetrics.px(11.5)
                elide: Text.ElideRight
            }
        }
    }

    // ---- The three row actions, each with its key
    component ActionButton: AbstractButton {
        id: act
        property bool primary: false
        property string key: ""
        implicitHeight: GooseMetrics.px(28)
        implicitWidth: actRow.implicitWidth + 2 * GooseMetrics.px(10)
        hoverEnabled: true
        focusPolicy: Qt.NoFocus
        Accessible.name: act.text + ", key " + act.key
        background: Rectangle {
            radius: GooseMetrics.px(7)
            color: act.primary ? (act.down ? "#C57A50" : act.hovered ? "#E49B70" : Style.accent) : act.down ? "#2C3135" : act.hovered ? "#262A2E" : "#1F2326"
            border.width: GooseMetrics.border
            border.color: act.primary ? "transparent" : Qt.rgba(0.933, 0.918, 0.894, 0.075)
        }
        contentItem: Item {
            Row {
                id: actRow
                anchors.centerIn: parent
                spacing: GooseMetrics.px(6)
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: act.text
                    color: act.primary ? "#1A0F08" : Style.text
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.px(12.5)
                    font.weight: act.primary ? Font.Bold : Font.DemiBold
                }
                KeyCap {
                    anchors.verticalCenter: parent.verticalCenter
                    label: act.key
                    onAccent: act.primary
                    implicitHeight: GooseMetrics.px(17)
                }
            }
        }
    }

    // ---- A name field of the inline edit
    component NameField: TextField {
        id: field
        implicitHeight: GooseMetrics.px(32)
        color: Style.text
        placeholderTextColor: Style.subtle
        font.family: Style.font
        font.pixelSize: GooseMetrics.px(15)
        font.weight: Font.DemiBold
        selectByMouse: true
        background: Rectangle {
            color: "#0E1012"
            radius: GooseMetrics.controlRadius
            border.width: GooseMetrics.border
            border.color: field.activeFocus ? Style.accent : Qt.rgba(0.933, 0.918, 0.894, 0.13)
        }
        Keys.onEscapePressed: pane.cancelEdit()
    }
}
