pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "Logic.js" as Logic
import "style"

// Send to Messenger: the in-window sheet over the photo. The photos being sent as a small strip with their count, a search
// field (focused: it filters by name, case and accents ignored), the recent conversations newest first (people and groups
// together: an initials disc, the name, the network and how long ago), one picked at a time, a message field, and
// Cancel / "Send to <name>" (disabled until one is picked).
//
// Up and Down move the pick from the search or message field; Enter sends when one is picked; Esc closes. This file is only
// the sheet: Viewer.qml loads the conversations (`helper gaggle-chats`) into `chats`, says whether they have `loaded` and
// the `error` if they could not be, and sends (`helper gaggle-send`) when the sheet raises sendTo(). Nothing here talks to
// Messenger.
GoosePopup {
    id: sheet

    // ---- In (Viewer sets them)
    property var chats: []                  // [{id, name, kind, networks, last_at, unread}], newest first
    property bool loaded: false             // the helper has answered
    property string error: ""               // why there is no list ("Gaggle isn't running."), "" when there is one
    property var sources: []                // the photos being sent
    property var revisions: ({})            // path -> revision (Logic.fileUrl)
    property double now: Date.now()         // the clock the "5 min" labels read

    // ---- State
    property string selected: ""            // the picked conversation's id, "" for none
    readonly property alias query: search.text
    readonly property alias message: messageField.text
    readonly property var shown: Logic.filterChats(chats, query)
    readonly property var picked: {
        for (let i = 0; i < chats.length; ++i)
            if (chats[i].id === selected)
                return chats[i];
        return null;
    }
    property bool sent: false               // Send was pressed: a Return that reaches both a field and the sheet sends once
    readonly property bool canSend: picked !== null && loaded && error.length === 0 && !sent

    signal sendTo(string id, string name, string text)

    // The photos in the sheet's own words ("3 photos"), shown by the strip.
    readonly property string countLabel: Logic.photosLabel(sources.length)

    function begin(paths) {
        sources = paths.slice();
        sent = false;
        selected = "";
        search.text = "";
        messageField.text = "";
    }
    function setQuery(text) {
        search.text = text;
    }
    function setMessage(text) {
        messageField.text = text;
    }
    // "ok" when `id` is a row of the list as it is filtered now.
    function select(id) {
        for (let i = 0; i < shown.length; ++i) {
            if (shown[i].id === id) {
                selected = id;
                list.positionViewAtIndex(i, ListView.Contain);
                return true;
            }
        }
        return false;
    }
    function move(delta) {
        const id = Logic.moveChat(shown, selected, delta);
        if (id.length > 0)
            select(id);
    }
    // Sends to the picked conversation: false when none is picked.
    function submit() {
        if (!canSend)
            return false;
        sent = true;
        sendTo(picked.id, picked.name, messageField.text.trim());
        return true;
    }

    // A conversation filtered out of the list is no longer picked.
    onShownChanged: {
        if (selected.length > 0 && !shown.some(chat => chat.id === selected))
            selected = "";
    }
    onAboutToShow: now = Date.now()
    // Nothing can be sent once it is closing, whatever reaches it during the fade-out (Cancel, Esc, a scripted act).
    onAboutToHide: {
        sent = true;
        selected = "";
    }
    onOpened: search.forceActiveFocus()
    onSubmitted: submit()

    title: "Send to Gaggle"
    iconName: "message-circle"
    modal: true
    placement: "center"
    preferredWidth: GooseMetrics.px(480)
    maxWidth: GooseMetrics.px(520)
    preferredHeight: GooseMetrics.px(620)
    maxHeight: GooseMetrics.px(680)
    scrollable: false
    bodySpacing: Theme.s3

    toolbar: [
        // The photos: up to six thumbnails and the count.
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.s2
            Accessible.role: Accessible.List
            Accessible.name: sheet.countLabel

            Repeater {
                model: sheet.sources.slice(0, 6)
                delegate: Rectangle {
                    id: thumb
                    required property string modelData
                    Layout.preferredWidth: Theme.controlLg
                    Layout.preferredHeight: Theme.controlLg
                    radius: Theme.radiusSm
                    color: Theme.raised
                    clip: true
                    Image {
                        anchors.fill: parent
                        source: Logic.fileUrl(thumb.modelData, sheet.revisions[thumb.modelData])
                        sourceSize: Qt.size(Theme.controlLg * 2, Theme.controlLg * 2)
                        fillMode: Image.PreserveAspectCrop
                        asynchronous: true
                        autoTransform: true
                        cache: true
                    }
                }
            }
            Text {
                visible: sheet.sources.length > 6
                text: "+" + (sheet.sources.length - 6)
                textFormat: Text.PlainText
                color: Theme.textMuted
                font.family: Theme.font
                font.pixelSize: Theme.fontSmall
            }
            Item { Layout.fillWidth: true }
            Text {
                text: sheet.countLabel
                textFormat: Text.PlainText
                color: Theme.textMuted
                font.family: Theme.font
                font.pixelSize: Theme.fontSmall
                font.features: { "tnum": 1 }
            }
        },
        GooseTextField {
            id: search
            Layout.fillWidth: true
            leadingIconName: "search"
            placeholderText: "Search conversations"
            inputMethodHints: Qt.ImhNoPredictiveText
            Accessible.name: "Search conversations"
            onAccepted: sheet.submit()
            Keys.onUpPressed: event => {
                sheet.move(-1);
                event.accepted = true;
            }
            Keys.onDownPressed: event => {
                sheet.move(1);
                event.accepted = true;
            }
        }
    ]

    // The list, or why there is none.
    Item {
        Layout.fillWidth: true
        Layout.fillHeight: true
        Layout.minimumHeight: GooseMetrics.px(160)

        ListView {
            id: list
            anchors.fill: parent
            visible: sheet.loaded && sheet.error.length === 0 && sheet.shown.length > 0
            clip: true
            model: sheet.shown
            boundsBehavior: Flickable.StopAtBounds
            spacing: Theme.space(0.5)
            activeFocusOnTab: false
            Accessible.role: Accessible.List
            Accessible.name: "Conversations"
            ScrollBar.vertical: GooseScrollBar {}

            delegate: Item {
                id: row
                required property var modelData
                readonly property bool picked: modelData.id === sheet.selected
                readonly property string when: Logic.relativeTime(modelData.last_at, new Date(sheet.now))
                width: ListView.view.width
                height: GooseMetrics.px(52)
                Accessible.role: Accessible.RadioButton
                Accessible.name: modelData.name + ", " + Logic.networksLabel(modelData.networks) + (when.length > 0 ? ", " + when : "")
                Accessible.checked: picked

                Rectangle {
                    anchors.fill: parent
                    radius: Theme.radiusMd
                    color: row.picked ? Theme.accentSoft : area.containsMouse ? Theme.hoverTint : Theme.clear
                    border.width: row.picked ? Theme.hairline : 0
                    border.color: Theme.accentLine
                }
                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: Theme.s3
                    anchors.rightMargin: Theme.s3
                    spacing: Theme.s3

                    Rectangle {
                        Layout.preferredWidth: Theme.controlLg
                        Layout.preferredHeight: Theme.controlLg
                        Layout.alignment: Qt.AlignVCenter
                        radius: width / 2
                        color: row.picked ? Theme.accent : Theme.control
                        Text {
                            anchors.centerIn: parent
                            text: Logic.initials(row.modelData.name)
                            textFormat: Text.PlainText
                            color: row.picked ? Theme.textOnAccent : Theme.textMuted
                            font.family: Theme.font
                            font.pixelSize: Theme.fontSmall
                            font.weight: Theme.weightSemibold
                        }
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.alignment: Qt.AlignVCenter
                        spacing: 0
                        Text {
                            Layout.fillWidth: true
                            text: row.modelData.name
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                            color: Theme.text
                            font.family: Theme.font
                            font.pixelSize: Theme.fontBody
                            font.weight: Theme.weightMedium
                        }
                        Text {
                            Layout.fillWidth: true
                            text: Logic.networksLabel(row.modelData.networks)
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                            color: Theme.textMuted
                            font.family: Theme.font
                            font.pixelSize: Theme.fontCaption
                        }
                    }
                    Text {
                        Layout.alignment: Qt.AlignVCenter
                        text: row.when
                        textFormat: Text.PlainText
                        color: Theme.textSubtle
                        font.family: Theme.font
                        font.pixelSize: Theme.fontCaption
                        font.features: { "tnum": 1 }
                    }
                }
                MouseArea {
                    id: area
                    anchors.fill: parent
                    hoverEnabled: true
                    onClicked: sheet.select(row.modelData.id)
                }
            }
        }

        GooseSpinner {
            anchors.centerIn: parent
            size: Theme.iconLg
            visible: !sheet.loaded
            running: visible
        }
        GooseEmptyState {
            anchors.centerIn: parent
            visible: sheet.loaded && !list.visible
            compact: true
            iconName: "message-circle"
            title: sheet.error.length > 0 ? sheet.error.replace(/\.$/, "")
                   : sheet.chats.length === 0 ? "No conversations yet" : "No conversation matches"
            body: sheet.error.length > 0 ? "Open Gaggle, then try again."
                  : sheet.chats.length === 0 ? "Start a chat in Gaggle first." : "Try another name."
        }
    }

    GooseTextField {
        id: messageField
        Layout.fillWidth: true
        placeholderText: "Add a message (optional)"
        Accessible.name: "Add a message (optional)"
        onAccepted: sheet.submit()
        Keys.onUpPressed: event => {
            sheet.move(-1);
            event.accepted = true;
        }
        Keys.onDownPressed: event => {
            sheet.move(1);
            event.accepted = true;
        }
    }

    footer: [
        GooseButton {
            text: "Cancel"
            variant: "secondary"
            onClicked: sheet.close()
        },
        GooseButton {
            text: sheet.picked ? "Send to " + (sheet.picked.name.length > 24 ? sheet.picked.name.slice(0, 23) + "\u2026" : sheet.picked.name) : "Send"
            variant: "primary"
            iconName: "send-horizontal"
            enabled: sheet.canSend
            onClicked: sheet.submit()
        }
    ]
}
