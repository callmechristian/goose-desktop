pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "Tier.js" as Tier

// The archive (CONTACTS-HUB.md 9.1/9.3): contacts marked don't know, spam, temporary or automated, newest
// first, each with its reason and date and a Restore button. Searchable.
Item {
    id: pane
    property var archived: []
    property bool loaded: false
    property var tiers: []
    property alias filter: search.text
    property real nowMs: Date.now()
    readonly property var shown: {
        const needle = filter.trim().toLowerCase();
        if (!needle.length) return archived;
        return archived.filter(entry =>
            String(entry.fn).toLowerCase().indexOf(needle) >= 0
            || String(entry.org).toLowerCase().indexOf(needle) >= 0
            || String(entry.email).toLowerCase().indexOf(needle) >= 0
            || Tier.archiveLabel(entry.archive_reason).toLowerCase().indexOf(needle) >= 0);
    }
    signal restoreRequested(string uid)

    function reset() {
        search.text = "";
        list.currentIndex = -1;
        nowMs = Date.now();
    }
    function focusSearch() { search.forceActiveFocus(); }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0
        Text {
            Layout.fillWidth: true
            Layout.leftMargin: GooseMetrics.px(16)
            Layout.rightMargin: GooseMetrics.px(16)
            Layout.bottomMargin: GooseMetrics.px(10)
            text: "Contacts you archived stay out of your list and triage, and come back with one tap."
            color: Style.muted
            font.family: Style.font
            font.pixelSize: GooseMetrics.px(13.5)
            lineHeight: 1.15
            wrapMode: Text.WordWrap
        }
        TextField {
            id: search
            objectName: "archiveSearch"
            Layout.fillWidth: true
            Layout.leftMargin: GooseMetrics.px(12)
            Layout.rightMargin: GooseMetrics.px(12)
            Layout.bottomMargin: GooseMetrics.px(6)
            implicitHeight: GooseMetrics.px(38)
            leftPadding: GooseMetrics.px(36)
            placeholderText: "Search the archive"
            placeholderTextColor: Style.subtle
            color: Style.text
            font.family: Style.font
            font.pixelSize: GooseMetrics.fontBody
            Accessible.name: "Search the archive"
            Keys.onDownPressed: { list.forceActiveFocus(); if (list.currentIndex < 0 && list.count > 0) list.currentIndex = 0; }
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
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true
            ListView {
                id: list
                objectName: "archiveList"
                anchors.fill: parent
                clip: true
                model: pane.shown
                keyNavigationEnabled: true
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded; width: GooseMetrics.px(6) }
                Keys.onReturnPressed: if (currentIndex >= 0 && currentIndex < pane.shown.length) pane.restoreRequested(pane.shown[currentIndex].uid)
                delegate: AbstractButton {
                    id: row
                    required property var modelData
                    required property int index
                    width: ListView.view ? ListView.view.width : 0
                    height: GooseMetrics.px(58)
                    hoverEnabled: true
                    Accessible.name: modelData.fn + ", " + Tier.archiveLabel(modelData.archive_reason)
                    onClicked: ListView.view.currentIndex = index
                    background: Rectangle {
                        anchors { fill: parent; leftMargin: GooseMetrics.px(6); rightMargin: GooseMetrics.px(6) }
                        radius: GooseMetrics.controlRadius
                        color: row.hovered ? Qt.rgba(0.933, 0.918, 0.894, 0.05) : "transparent"
                        border.width: list.currentIndex === row.index && list.activeFocus ? GooseMetrics.border : 0
                        border.color: Qt.rgba(0.851, 0.545, 0.373, 0.5)
                    }
                    contentItem: RowLayout {
                        spacing: GooseMetrics.px(13)
                        ContactMark {
                            name: row.modelData.fn
                            photo: row.modelData.photo || ""
                            size: GooseMetrics.px(46)
                            forceDashed: true
                            dim: true
                            Layout.leftMargin: GooseMetrics.px(10)
                        }
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: GooseMetrics.px(2)
                            Text {
                                Layout.fillWidth: true
                                text: row.modelData.fn
                                color: Style.muted
                                font.family: Style.font
                                font.pixelSize: GooseMetrics.px(17)
                                font.weight: Font.DemiBold
                                font.letterSpacing: -0.25
                                elide: Text.ElideRight
                            }
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: GooseMetrics.px(6)
                                Text {
                                    text: Tier.archiveLabel(row.modelData.archive_reason)
                                    color: row.modelData.archive_reason === "spam" ? Style.red : Style.subtle
                                    font.family: Style.font
                                    font.pixelSize: GooseMetrics.px(10.5)
                                    font.weight: Font.Bold
                                    font.letterSpacing: 0.5
                                    font.capitalization: Font.AllUppercase
                                }
                                Text {
                                    Layout.fillWidth: true
                                    text: "· " + Tier.archivedAgo(row.modelData.archived_at, pane.nowMs)
                                    color: Style.subtle
                                    font.family: Style.font
                                    font.pixelSize: GooseMetrics.fontSmall
                                    elide: Text.ElideRight
                                }
                            }
                        }
                        AbstractButton {
                            id: restore
                            objectName: "restoreButton"
                            Layout.rightMargin: GooseMetrics.px(14)
                            hoverEnabled: true
                            implicitHeight: GooseMetrics.px(26)
                            implicitWidth: restoreRow.implicitWidth + GooseMetrics.px(22)
                            Accessible.name: "Restore " + row.modelData.fn
                            onClicked: pane.restoreRequested(row.modelData.uid)
                            background: Rectangle {
                                radius: height / 2
                                color: restore.down ? Qt.rgba(0.851, 0.545, 0.373, 0.28) : restore.hovered ? Qt.rgba(0.851, 0.545, 0.373, 0.2) : Qt.rgba(0.851, 0.545, 0.373, 0.14)
                                border.width: GooseMetrics.border
                                border.color: restore.visualFocus ? Style.text : Qt.rgba(0.851, 0.545, 0.373, 0.5)
                            }
                            contentItem: Item {
                                Row {
                                    id: restoreRow
                                    anchors.centerIn: parent
                                    spacing: GooseMetrics.px(6)
                                    GooseIcon { anchors.verticalCenter: parent.verticalCenter; name: "rotate-ccw"; size: GooseMetrics.px(13); stroke: 2.2; color: Style.focus }
                                    Text {
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: "Restore"
                                        color: Style.focus
                                        font.family: Style.font
                                        font.pixelSize: GooseMetrics.px(12.5)
                                        font.weight: Font.DemiBold
                                    }
                                }
                            }
                        }
                    }
                }
            }
            Text {
                anchors.centerIn: parent
                width: parent.width - 2 * GooseMetrics.px(32)
                visible: pane.loaded && list.count === 0
                text: pane.filter.trim().length ? "Nothing in the archive matches this search." : "The archive is empty."
                color: Style.muted
                font.family: Style.font
                font.pixelSize: GooseMetrics.fontBody
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
            }
        }
    }
}
