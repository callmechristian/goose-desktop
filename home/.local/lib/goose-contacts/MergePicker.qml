pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "Tier.js" as Tier

// "Merge with…" (CONTACTS-HUB.md 9.9): a search over the contacts where the user adds the people who are the same as
// the open one, then continues to the merge sheet. Enter on a result adds it; Enter on an empty search continues.
Item {
    id: picker
    objectName: "mergePicker"
    property var contacts: []
    property var tiers: []
    property string baseUid: ""
    property string baseName: ""
    property var added: []
    property alias query: search.text
    visible: false
    z: 30
    signal chosen(var uids)
    signal cancelled()

    readonly property var results: {
        const needle = search.text.trim().toLowerCase();
        const found = contacts.filter(entry => {
            if (entry.uid === picker.baseUid) return false;
            if (!needle.length) return true;
            return String(entry.fn).toLowerCase().indexOf(needle) >= 0
                || String(entry.nickname).toLowerCase().indexOf(needle) >= 0
                || String(entry.org).toLowerCase().indexOf(needle) >= 0
                || String(entry.email).toLowerCase().indexOf(needle) >= 0;
        });
        return found.slice().sort((left, right) => {
            const a = String(left.fn).toLowerCase(), b = String(right.fn).toLowerCase();
            return a < b ? -1 : a > b ? 1 : 0;
        }).slice(0, 80);
    }
    function nameOf(uid): string {
        const found = contacts.find(entry => entry.uid === uid);
        return found ? found.fn : uid;
    }
    function open(uid, name): void {
        baseUid = uid;
        baseName = name;
        added = [];
        search.text = "";
        list.currentIndex = 0;
        visible = true;
        search.forceActiveFocus();
    }
    function close(): void { visible = false; }
    function cancel(): void { close(); cancelled(); }
    function isAdded(uid): bool { return added.indexOf(uid) >= 0; }
    function toggle(uid): void {
        added = isAdded(uid) ? added.filter(item => item !== uid) : added.concat([uid]);
    }
    function proceed(): void {
        if (added.length < 1) return;
        const uids = [baseUid].concat(added);
        close();
        chosen(uids);
    }
    // Enter: add the highlighted result while searching, continue when the search is empty.
    function accept(): void {
        if (search.text.trim().length && results.length) {
            const at = Math.max(0, list.currentIndex);
            const uid = results[at].uid;
            if (!isAdded(uid)) toggle(uid);
            search.text = "";
            list.currentIndex = 0;
        } else {
            proceed();
        }
    }

    MouseArea { anchors.fill: parent; onClicked: picker.cancel() }
    Rectangle { anchors.fill: parent; color: Qt.rgba(0.04, 0.05, 0.055, 0.7) }
    MouseArea { anchors.fill: parent; onClicked: picker.cancel() }

    FocusScope {
        id: panel
        anchors.centerIn: parent
        width: Math.min(GooseMetrics.px(372), parent.width - 2 * GooseMetrics.px(16))
        height: Math.min(GooseMetrics.px(620), parent.height - 2 * GooseMetrics.px(40))
        Rectangle {
            anchors.fill: parent
            radius: GooseMetrics.cardRadius
            color: Style.overlay
            border.width: GooseMetrics.border
            border.color: Qt.rgba(0.933, 0.918, 0.894, 0.2)
        }
        MouseArea { anchors.fill: parent }
        ColumnLayout {
            anchors { fill: parent; margins: GooseMetrics.px(14) }
            spacing: GooseMetrics.px(10)
            ColumnLayout {
                Layout.fillWidth: true
                spacing: GooseMetrics.px(2)
                MonoLabel { text: "Merge" }
                Text {
                    objectName: "mergePickerTitle"
                    Layout.fillWidth: true
                    text: "Merge " + picker.baseName + " with…"
                    color: Style.text
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.px(18)
                    font.weight: Font.Bold
                    font.letterSpacing: -0.3
                    elide: Text.ElideRight
                }
                Text {
                    Layout.fillWidth: true
                    text: "Add everyone who is the same person."
                    color: Style.muted
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.fontSmall
                }
            }
            Flow {
                objectName: "mergePickerChips"
                Layout.fillWidth: true
                visible: picker.added.length > 0
                spacing: GooseMetrics.px(6)
                Repeater {
                    model: picker.added
                    delegate: AbstractButton {
                        id: chip
                        required property string modelData
                        hoverEnabled: true
                        implicitHeight: GooseMetrics.px(28)
                        implicitWidth: chipRow.implicitWidth + 2 * GooseMetrics.px(10)
                        Accessible.name: "Remove " + picker.nameOf(modelData)
                        onClicked: picker.toggle(modelData)
                        background: Rectangle {
                            radius: height / 2
                            color: chip.hovered ? Qt.rgba(0.851, 0.545, 0.373, 0.26) : Qt.rgba(0.851, 0.545, 0.373, 0.14)
                            border.width: GooseMetrics.border
                            border.color: Qt.rgba(0.851, 0.545, 0.373, 0.5)
                        }
                        contentItem: Row {
                            id: chipRow
                            spacing: GooseMetrics.px(6)
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: picker.nameOf(chip.modelData)
                                color: Style.focus
                                font.family: Style.font
                                font.pixelSize: GooseMetrics.px(12.5)
                                font.weight: Font.DemiBold
                            }
                            GooseIcon { anchors.verticalCenter: parent.verticalCenter; name: "x"; size: GooseMetrics.px(12); stroke: 2.4; color: Style.focus }
                        }
                    }
                }
            }
            TextField {
                id: search
                objectName: "mergePickerSearch"
                Layout.fillWidth: true
                implicitHeight: GooseMetrics.px(38)
                leftPadding: GooseMetrics.px(36)
                placeholderText: "Search contacts"
                placeholderTextColor: Style.subtle
                color: Style.text
                font.family: Style.font
                font.pixelSize: GooseMetrics.fontBody
                Accessible.name: "Search for contacts to merge"
                onTextChanged: list.currentIndex = 0
                Keys.onDownPressed: list.incrementCurrentIndex()
                Keys.onUpPressed: list.decrementCurrentIndex()
                Keys.onReturnPressed: picker.accept()
                Keys.onEnterPressed: picker.accept()
                background: Rectangle {
                    color: "#0E1012"
                    radius: GooseMetrics.controlRadius
                    border.width: GooseMetrics.border
                    border.color: search.activeFocus ? Style.accent : Qt.rgba(0.933, 0.918, 0.894, 0.13)
                }
                GooseIcon {
                    name: "search"
                    size: GooseMetrics.iconSmall
                    stroke: 1.75
                    color: Style.subtle
                    anchors { left: parent.left; leftMargin: GooseMetrics.px(12); verticalCenter: parent.verticalCenter }
                }
            }
            ListView {
                id: list
                objectName: "mergePickerList"
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                model: picker.results
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded; width: GooseMetrics.px(6) }
                delegate: AbstractButton {
                    id: row
                    required property var modelData
                    required property int index
                    readonly property bool on: picker.isAdded(modelData.uid)
                    width: ListView.view ? ListView.view.width : 0
                    height: GooseMetrics.px(50)
                    hoverEnabled: true
                    Accessible.name: modelData.fn
                    onClicked: { list.currentIndex = row.index; picker.toggle(modelData.uid); search.forceActiveFocus(); }
                    background: Rectangle {
                        radius: GooseMetrics.controlRadius
                        color: row.on ? Qt.rgba(0.851, 0.545, 0.373, 0.14)
                             : row.hovered || list.currentIndex === row.index ? Qt.rgba(0.933, 0.918, 0.894, 0.06) : "transparent"
                        border.width: row.on || list.currentIndex === row.index ? GooseMetrics.border : 0
                        border.color: Qt.rgba(0.851, 0.545, 0.373, row.on ? 0.6 : 0.35)
                    }
                    contentItem: RowLayout {
                        spacing: GooseMetrics.px(10)
                        ContactMark {
                            name: row.modelData.fn
                            photo: row.modelData.photo || ""
                            kind: row.modelData.kind || "person"
                            tier: row.modelData.tier || ""
                            tiers: picker.tiers
                            size: GooseMetrics.px(36)
                            Layout.leftMargin: GooseMetrics.px(8)
                        }
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 0
                            Text {
                                Layout.fillWidth: true
                                text: row.modelData.fn
                                color: Style.text
                                font.family: Style.font
                                font.pixelSize: GooseMetrics.px(14.5)
                                font.weight: Font.DemiBold
                                elide: Text.ElideRight
                            }
                            Text {
                                Layout.fillWidth: true
                                visible: text.length > 0
                                text: row.modelData.email || row.modelData.org || ""
                                color: Style.subtle
                                font.family: Style.font
                                font.pixelSize: GooseMetrics.fontCaption
                                elide: Text.ElideRight
                            }
                        }
                        GooseIcon {
                            visible: row.on
                            name: "check"
                            size: GooseMetrics.px(16)
                            stroke: 2.4
                            color: Style.focus
                            Layout.rightMargin: GooseMetrics.px(10)
                        }
                    }
                }
                Text {
                    anchors.centerIn: parent
                    visible: list.count === 0
                    text: "Nobody matches."
                    color: Style.muted
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.fontBody
                }
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: GooseMetrics.px(8)
                ContactButton {
                    objectName: "mergePickerCancel"
                    text: "Cancel (Esc)"
                    onClicked: picker.cancel()
                }
                Item { Layout.fillWidth: true }
                ContactButton {
                    objectName: "mergePickerContinue"
                    text: picker.added.length ? "Merge " + (picker.added.length + 1) + " (Enter)" : "Add someone"
                    iconName: "users"
                    primary: true
                    enabled: picker.added.length > 0
                    onClicked: picker.proceed()
                }
            }
        }
    }
}
