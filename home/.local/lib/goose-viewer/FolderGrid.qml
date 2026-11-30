pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "Logic.js" as Logic
import "style"

// g: the folder as a grid (Grid.dc.html). A topBox with the folder, a sort control, the selection's
// count and actions (copy as files, move to Trash), the tile size and the way back; below it the
// tiles, each with its name. Click selects, Ctrl+click toggles, Shift+click selects a range, Enter
// or a double click opens. Keys come from Viewer.qml through the functions below.
// Send selected (a menu, SendMenu: Messenger conversation, your phone, new email) sits between the copy buttons and Trash.
Item {
    id: grid

    property var paths: []
    property var revisions: ({})            // path -> revision (Logic.fileUrl)
    property int current: 0                 // the photo the viewer showed: the cursor starts there
    property string folderTitle: ""
    property string sortId: "date"
    property bool sortable: true            // false when the list was handed over (open with several paths)
    property int tile: 160
    property var selected: []               // indices, ascending
    property int anchor: -1
    property int cursor: 0
    property bool tipShown: false
    // Where the Send menu opens: the button (shown while something is selected), else the bar's right end.
    readonly property Item sendAnchor: sendButton.visible ? sendButton : topBox
    readonly property int gap: Theme.s3
    readonly property int columns: Logic.gridColumns(view.width, tile, gap)
    readonly property real cell: view.width / columns

    signal openIndex(int index)
    signal action(string name)              // copySelection | copySelectionForFiles | trashSelection | tileBigger | tileSmaller | back | close
    signal sortPicked(string id)
    signal sendRequested(Item anchor)       // the Send selected button was pressed: the viewer opens the menu under it

    function begin() {
        selected = [];
        anchor = -1;
        cursor = Logic.clampIndex(current, paths.length);
        Qt.callLater(reveal);
    }
    function reveal() {
        if (paths.length > 0)
            view.positionViewAtIndex(Logic.clampIndex(cursor, paths.length), GridView.Contain);
    }
    function setCursor(index, extend) {
        const at = Logic.clampIndex(index, paths.length);
        if (extend) {
            const result = Logic.selectClick(selected, anchor < 0 ? cursor : anchor, at, false, true);
            selected = result.selected;
            anchor = result.anchor;
        }
        cursor = at;
        reveal();
    }
    function move(key, extend) {
        setCursor(Logic.gridMove(cursor, key, columns, paths.length), extend);
    }
    function toggleCursor() {
        const result = Logic.selectClick(selected, anchor, cursor, true, false);
        selected = result.selected;
        anchor = result.anchor;
    }
    function selectAll() {
        const all = [];
        for (let i = 0; i < paths.length; ++i)
            all.push(i);
        selected = all;
        anchor = 0;
    }
    function clearSelection() {
        selected = [];
        anchor = -1;
    }
    // The selection, or the tile under the cursor when nothing is selected.
    function targets() {
        return selected.length > 0 ? selected : (paths.length > 0 ? [cursor] : []);
    }
    function clicked(index, ctrl, shift) {
        const result = Logic.selectClick(selected, anchor, index, ctrl, shift);
        selected = result.selected;
        anchor = result.anchor;
        cursor = index;
    }

    readonly property bool anyTip: copyButton.tipShown || copyForFilesButton.tipShown || sendButton.tipShown || trashButton.tipShown || smallerButton.tipShown
                                   || biggerButton.tipShown || backButton.tipShown || closeButton.tipShown
    onAnyTipChanged: tipShown = anyTip

    Rectangle {
        anchors.fill: parent
        color: Theme.bg
    }

    Rectangle {
        id: topBox
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        height: Theme.controlLg + Theme.s4
        color: Theme.surface
        Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            height: Theme.hairline
            color: Theme.line
        }
        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: Theme.s5
            anchors.rightMargin: Theme.s3
            spacing: Theme.s2

            Text {
                Layout.maximumWidth: grid.width / 3
                text: grid.folderTitle
                textFormat: Text.PlainText
                elide: Text.ElideRight
                color: Theme.text
                font.family: Theme.font
                font.pixelSize: Theme.fontBody
                font.weight: Theme.weightMedium
            }
            Text {
                text: Logic.photosLabel(grid.paths.length)
                textFormat: Text.PlainText
                color: Theme.textSubtle
                font.family: Theme.font
                font.pixelSize: Theme.fontSmall
            }
            GooseDivider { orientation: Qt.Vertical; Layout.fillHeight: false; Layout.alignment: Qt.AlignVCenter; Layout.preferredHeight: Theme.iconLg; Layout.leftMargin: Theme.s1; Layout.rightMargin: Theme.s1; visible: grid.sortable }
            GooseSelect {
                visible: grid.sortable
                size: "sm"
                model: Logic.SORTS.map(sort => sort.label)
                currentIndex: Logic.sortIndex(grid.sortId)
                Accessible.name: "Sort photos by"
                onActivated: index => grid.sortPicked(Logic.SORTS[index].id)
            }
            Item { Layout.fillWidth: true }
            Text {
                visible: grid.selected.length > 0
                text: Logic.selectionLabel(grid.selected.length)
                textFormat: Text.PlainText
                color: Theme.accentText
                font.family: Theme.font
                font.pixelSize: Theme.fontSmall
                font.features: { "tnum": 1 }
                Layout.rightMargin: Theme.s1
            }
            ViewerButton {
                id: copyButton
                visible: grid.selected.length > 0
                iconName: "copy"
                label: "Copy selected as files: paste into chats and browsers"
                keys: Logic.KEYS.copyImage
                onClicked: grid.action("copySelection")
            }
            ViewerButton {
                id: copyForFilesButton
                visible: grid.selected.length > 0
                iconName: "folder"
                label: "Copy selected for Files: paste into a folder"
                onClicked: grid.action("copySelectionForFiles")
            }
            ViewerButton {
                id: sendButton
                visible: grid.selected.length > 0
                iconName: "send-horizontal"
                label: "Send selected: Gaggle, your phone or email"
                onClicked: grid.sendRequested(sendButton)
            }
            ViewerButton {
                id: trashButton
                visible: grid.selected.length > 0
                iconName: "trash"
                label: "Move selected to Trash"
                keys: Logic.KEYS.trash
                onClicked: grid.action("trashSelection")
            }
            GooseDivider { orientation: Qt.Vertical; Layout.fillHeight: false; Layout.alignment: Qt.AlignVCenter; Layout.preferredHeight: Theme.iconLg; Layout.leftMargin: Theme.s1; Layout.rightMargin: Theme.s1 }
            ViewerButton {
                id: smallerButton
                iconName: "minus"
                label: "Smaller tiles"
                keys: Logic.KEYS.zoomOut
                enabled: grid.tile > Logic.TILE_SIZES[0]
                onClicked: grid.action("tileSmaller")
            }
            ViewerButton {
                id: biggerButton
                iconName: "plus"
                label: "Bigger tiles"
                keys: Logic.KEYS.zoomIn
                enabled: grid.tile < Logic.TILE_SIZES[Logic.TILE_SIZES.length - 1]
                onClicked: grid.action("tileBigger")
            }
            ViewerButton {
                id: backButton
                iconName: "layout-grid"
                label: "Back to the photo"
                keys: "G"
                selected: true
                onClicked: grid.action("back")
            }
            ViewerButton {
                id: closeButton
                iconName: "x"
                label: "Close"
                keys: Logic.KEYS.escape
                onClicked: grid.action("close")
            }
        }
    }

    GridView {
        id: view
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: topBox.bottom
        anchors.bottom: parent.bottom
        anchors.leftMargin: Theme.s6
        anchors.rightMargin: Theme.s6
        anchors.topMargin: Theme.s4
        clip: true
        model: grid.paths
        cellWidth: grid.cell
        cellHeight: Math.round(grid.tile * 0.8) + Theme.s8 + Theme.s2
        cacheBuffer: cellHeight * 2
        boundsBehavior: Flickable.StopAtBounds
        activeFocusOnTab: false
        Accessible.role: Accessible.List
        Accessible.name: "Photos"

        delegate: Item {
            id: tile
            required property int index
            required property string modelData
            readonly property bool picked: grid.selected.indexOf(index) >= 0
            readonly property bool atCursor: index === grid.cursor
            width: view.cellWidth
            height: view.cellHeight
            Accessible.role: Accessible.Button
            Accessible.name: Logic.baseName(modelData) + (picked ? ", selected" : "")
            Accessible.selected: picked

            Item {
                id: frame
                x: 0
                y: 0
                width: tile.width - grid.gap
                height: Math.round(grid.tile * 0.8)

                Rectangle {
                    anchors.fill: parent
                    color: Theme.raised
                    radius: Theme.radiusMd
                }
                Image {
                    id: thumb
                    anchors.fill: parent
                    source: Logic.fileUrl(tile.modelData, grid.revisions[tile.modelData])
                    sourceSize: Qt.size(grid.tile * 2, grid.tile * 2)
                    fillMode: Image.PreserveAspectCrop
                    asynchronous: true
                    autoTransform: true
                    cache: true
                    opacity: area.containsMouse && !tile.picked ? 1 : 0.92
                }
                Rectangle {
                    anchors.fill: parent
                    anchors.margins: -Theme.s1 / 2
                    radius: Theme.radiusMd + Theme.s1 / 2
                    color: Theme.clear
                    border.width: tile.picked ? Theme.focusWidth : tile.atCursor ? Theme.hairline * 2 : 0
                    border.color: tile.picked ? Theme.accent : Theme.lineHoverStrong
                }
                Rectangle {
                    visible: tile.picked
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.margins: Theme.s2
                    width: Theme.s5 + Theme.hairline * 2
                    height: width
                    radius: width / 2
                    color: Theme.accent
                    GooseIcon {
                        anchors.centerIn: parent
                        name: "check"
                        size: Theme.iconXs
                        stroke: 2.5
                        color: Theme.textOnAccent
                    }
                }
            }
            Text {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.rightMargin: grid.gap
                anchors.top: frame.bottom
                anchors.topMargin: Theme.s1 + Theme.hairline * 2
                text: Logic.baseName(tile.modelData)
                textFormat: Text.PlainText
                elide: Text.ElideMiddle
                color: tile.index === grid.current ? Theme.text : Theme.textMuted
                font.family: Theme.font
                font.pixelSize: Theme.fontCaption
            }
            MouseArea {
                id: area
                anchors.fill: parent
                hoverEnabled: true
                onClicked: mouse => grid.clicked(tile.index, !!(mouse.modifiers & Qt.ControlModifier), !!(mouse.modifiers & Qt.ShiftModifier))
                onDoubleClicked: grid.openIndex(tile.index)
            }
        }
    }
}
