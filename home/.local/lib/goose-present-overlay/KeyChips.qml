import QtQuick
import "style"
import "KeyNames.js" as KeyNames

// The shortcut chips: the latest shortcuts in a row at the bottom centre, newest on the right. Each chip is a
// row of keycaps (control fill, so they stand up from the chip) on an overlay chip, sized to be read from the
// back of a room; the same shortcut pressed again
// soon counts on its chip ("×3"). A chip fades out KeyNames.LIFE_MS after its last press. Display only: it
// takes no input (its window is click-through). The keycaps sit Theme.s2 in from every edge, and the chip's
// corners are theirs plus that, so the two stay concentric.
Item {
    id: chips

    property var list: []          // KeyNames chips, oldest first
    property int nextId: 1

    readonly property int count: list.length
    readonly property int sideRoom: Math.ceil(measure.reachSide)
    readonly property int topRoom: Math.ceil(measure.reachTop)
    readonly property int bottomRoom: Math.ceil(measure.reachBottom)
    readonly property real capHeight: GooseMetrics.px(36)
    readonly property real capRadius: Theme.radiusMd
    readonly property real chipPadding: Theme.s2
    readonly property real chipHeight: capHeight + 2 * chipPadding
    readonly property real chipRadius: capRadius + chipPadding

    implicitHeight: chipHeight + topRoom + bottomRoom
    Accessible.role: Accessible.StaticText
    Accessible.name: list.map(chip => KeyNames.spoken(chip)).join("; ")

    // A shortcut from the compositor ({keys, text}, KeyNames.parse).
    function add(combo): void {
        if (!combo)
            return;
        list = KeyNames.press(KeyNames.prune(list, Date.now()), combo, Date.now(), nextId++);
        sync();
    }
    function clear(): void {
        list = [];
        sync();
    }
    // The ListModel follows `list` by chip id, so a chip that stays keeps its item (and its fade).
    function sync(): void {
        const wanted = {};
        list.forEach(chip => wanted[chip.id] = chip);
        for (let i = chipModel.count - 1; i >= 0; --i) {
            if (!wanted[chipModel.get(i).chipId])
                chipModel.remove(i);
        }
        for (const chip of list) {
            let at = -1;
            for (let i = 0; i < chipModel.count; ++i) {
                if (chipModel.get(i).chipId === chip.id) {
                    at = i;
                    break;
                }
            }
            if (at < 0)
                chipModel.append({chipId: chip.id, keyNames: chip.keys.join("\u001f"), count: chip.count, at: chip.at});
            else
                chipModel.set(at, {count: chip.count, at: chip.at});
        }
    }
    function expire(id): void {
        list = list.filter(chip => chip.id !== id);
        sync();
    }

    ListModel { id: chipModel }

    // Only measures the shadow's reach: the window keeps room for it.
    GooseShadow { id: measure; visible: false; level: 2 }

    Row {
        id: row
        anchors.horizontalCenter: parent.horizontalCenter
        y: chips.topRoom
        spacing: Theme.s3

        Repeater {
            model: chipModel
            Item {
                id: chip
                required property int chipId
                required property string keyNames
                required property int count
                required property real at
                readonly property var keys: keyNames.split("\u001f")

                width: pill.width
                height: chips.chipHeight
                opacity: 0
                Component.onCompleted: opacity = 1
                onAtChanged: {
                    fadeOut.stop();
                    opacity = 1;
                    life.restart();
                }
                Behavior on opacity {
                    enabled: Theme.motion && !fadeOut.running
                    NumberAnimation { duration: Theme.durBase; easing.type: Theme.easeStandard }
                }

                Timer {
                    id: life
                    running: true
                    interval: Math.max(0, KeyNames.LIFE_MS - Theme.durSlow)
                    onTriggered: fadeOut.start()
                }
                NumberAnimation {
                    id: fadeOut
                    target: chip
                    property: "opacity"
                    to: 0
                    duration: Theme.durSlow
                    easing.type: Theme.easeStandard
                    onFinished: chips.expire(chip.chipId)
                }

                GooseShadow {
                    anchors.fill: pill
                    radius: pill.radius
                    level: 2
                }
                Rectangle {
                    id: pill
                    objectName: "keyChip"
                    width: caps.width + 2 * chips.chipPadding
                    height: chips.chipHeight
                    radius: chips.chipRadius
                    color: Theme.overlay
                    Rectangle {
                        anchors.fill: parent
                        radius: parent.radius
                        color: Theme.clear
                        border.width: Theme.hairline
                        border.color: Theme.line
                    }
                    Row {
                        id: caps
                        x: chips.chipPadding
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: Theme.space(1.5)
                        Repeater {
                            model: chip.keys
                            Rectangle {
                                required property string modelData
                                objectName: "keyCap"
                                height: chips.capHeight
                                width: Math.max(height, Math.ceil(name.implicitWidth) + 2 * Theme.s3)
                                radius: chips.capRadius
                                color: Theme.control
                                border.width: Theme.hairline
                                border.color: Theme.lineStrong
                                Text {
                                    id: name
                                    anchors.centerIn: parent
                                    text: parent.modelData
                                    textFormat: Text.PlainText
                                    color: Theme.text
                                    font.family: Theme.font
                                    font.pixelSize: Theme.fontTitle
                                    font.weight: Theme.weightMedium
                                }
                            }
                        }
                        Text {
                            visible: chip.count > 1
                            anchors.verticalCenter: parent.verticalCenter
                            leftPadding: Theme.s1
                            rightPadding: Theme.s2
                            text: "×" + chip.count
                            textFormat: Text.PlainText
                            color: Theme.textMuted
                            font.family: Theme.font
                            font.pixelSize: Theme.fontHeading
                            font.weight: Theme.weightMedium
                            font.features: { "tnum": 1 }
                        }
                    }
                }
            }
        }
    }
}
