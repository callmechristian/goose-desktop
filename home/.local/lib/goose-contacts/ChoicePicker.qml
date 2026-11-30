pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "ProfileLogic.js" as Profile

// A searchable choice overlay for the editor's pickers (CONTACTS-HUB.md 10.4): a country (one at a time, flag and name), the
// spoken languages (several: rows toggle and stay), or another contact for a relation (tier ring, with a way to type free
// text instead). Same look and keys as MergePicker: type to search, Up and Down move, Enter chooses, Esc closes.
Item {
    id: picker
    objectName: "choicePicker"
    property string title: ""
    property string hint: ""
    property string placeholder: "Search"
    property var rows: []               // [{key, label, flag?, sub?, uid?, tier?, kind?}]
    property var selected: []           // keys that are already chosen (multi: shown ticked)
    property bool multi: false
    property bool allowFree: false      // Enter on text that matches nothing (or the last row) chooses it as free text
    property string freeLabel: "Use as plain text"
    property var tiers: []
    property alias query: search.text
    readonly property var results: Profile.filterRows(rows, search.text).slice(0, 120)
    readonly property string freeText: Profile.squash(search.text)
    visible: false
    z: 40
    signal chosen(var row)
    signal freeChosen(string text)
    signal closed()

    function open(): void {
        search.text = "";
        list.currentIndex = 0;
        visible = true;
        search.forceActiveFocus();
    }
    function focusSearch(): void { if (visible) search.forceActiveFocus(); }
    function close(): void {
        visible = false;
        closed();
    }
    function isSelected(key): bool { return selected.indexOf(key) >= 0; }
    function choose(row): void {
        chosen(row);
        if (!multi) visible = false;
        else { search.forceActiveFocus(); }
    }
    function accept(): void {
        if (results.length && list.currentIndex >= 0 && list.currentIndex < results.length) choose(results[list.currentIndex]);
        else if (allowFree && freeText.length) { freeChosen(freeText); visible = false; }
    }

    MouseArea { anchors.fill: parent; onClicked: picker.close() }
    Rectangle { anchors.fill: parent; color: Qt.rgba(0.04, 0.05, 0.055, 0.7) }
    MouseArea { anchors.fill: parent; onClicked: picker.close() }

    FocusScope {
        anchors.centerIn: parent
        width: Math.min(GooseMetrics.px(372), parent.width - 2 * GooseMetrics.px(16))
        height: Math.min(GooseMetrics.px(560), parent.height - 2 * GooseMetrics.px(40))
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
                Text {
                    objectName: "choiceTitle"
                    Layout.fillWidth: true
                    text: picker.title
                    color: Style.text
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.px(18)
                    font.weight: Font.Bold
                    font.letterSpacing: -0.3
                    elide: Text.ElideRight
                }
                Text {
                    Layout.fillWidth: true
                    visible: picker.hint.length > 0
                    text: picker.hint
                    color: Style.muted
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.fontSmall
                    wrapMode: Text.WordWrap
                }
            }
            TextField {
                id: search
                objectName: "choiceSearch"
                Layout.fillWidth: true
                implicitHeight: GooseMetrics.px(38)
                leftPadding: GooseMetrics.px(36)
                placeholderText: picker.placeholder
                placeholderTextColor: Style.subtle
                color: Style.text
                font.family: Style.font
                font.pixelSize: GooseMetrics.fontBody
                Accessible.name: picker.title
                onTextChanged: list.currentIndex = 0
                Keys.onDownPressed: list.incrementCurrentIndex()
                Keys.onUpPressed: list.decrementCurrentIndex()
                Keys.onReturnPressed: picker.accept()
                Keys.onEnterPressed: picker.accept()
                Keys.onEscapePressed: picker.close()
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
                objectName: "choiceList"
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
                    readonly property bool on: picker.isSelected(modelData.key)
                    width: ListView.view ? ListView.view.width : 0
                    height: modelData.uid !== undefined ? GooseMetrics.px(50) : GooseMetrics.px(40)
                    hoverEnabled: true
                    Accessible.name: modelData.label
                    onClicked: { list.currentIndex = row.index; picker.choose(row.modelData); }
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
                            visible: row.modelData.uid !== undefined
                            name: row.modelData.label
                            kind: row.modelData.kind || "person"
                            tier: row.modelData.tier || ""
                            tiers: picker.tiers
                            size: GooseMetrics.px(36)
                            Layout.leftMargin: GooseMetrics.px(8)
                        }
                        Text {
                            visible: row.modelData.uid === undefined
                            Layout.leftMargin: GooseMetrics.px(10)
                            Layout.preferredWidth: GooseMetrics.px(26)
                            horizontalAlignment: Text.AlignHCenter
                            text: row.modelData.flag || ""
                            font.pixelSize: GooseMetrics.px(20)
                            font.family: "Noto Color Emoji"
                        }
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 0
                            Text {
                                Layout.fillWidth: true
                                text: row.modelData.label
                                color: Style.text
                                font.family: Style.font
                                font.pixelSize: GooseMetrics.px(14.5)
                                font.weight: Font.DemiBold
                                elide: Text.ElideRight
                            }
                            Text {
                                Layout.fillWidth: true
                                visible: text.length > 0
                                text: row.modelData.sub || ""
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
                    text: picker.allowFree && picker.freeText.length ? "Nobody matches." : "Nothing matches."
                    color: Style.muted
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.fontBody
                }
            }
            ContactButton {
                objectName: "choiceFree"
                Layout.fillWidth: true
                visible: picker.allowFree && picker.freeText.length > 0
                text: picker.freeLabel + ": “" + picker.freeText + "”"
                iconName: "pen-line"
                onClicked: { picker.freeChosen(picker.freeText); picker.visible = false; }
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: GooseMetrics.px(8)
                ContactButton {
                    objectName: "choiceCancel"
                    text: picker.multi ? "Done (Esc)" : "Cancel (Esc)"
                    primary: picker.multi
                    onClicked: picker.close()
                }
            }
        }
    }
}
