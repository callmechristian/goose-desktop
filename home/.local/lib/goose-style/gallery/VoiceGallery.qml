import QtQuick
import QtQuick.Layouts
import ".."
import "../Characters.js" as Characters

// Showcase of the voice components for design review: the talk indicator in every phase, the
// character cast as portraits, and the desktop indicator composition at 1x. Listening and
// speaking orbs follow a synthetic voice, so shots show them mid-utterance.
Rectangle {
    id: gallery

    readonly property int pad: Theme.s6

    implicitWidth: 1200
    implicitHeight: page.implicitHeight + 2 * pad
    color: Theme.bg

    // A synthetic voice: syllables at ~4.5 Hz, varying loudness and short gaps between words.
    property real clock: 0
    FrameAnimation {
        running: gallery.visible && Theme.motion
        onTriggered: gallery.clock += frameTime
    }
    function voiceAt(offset) {
        const t = clock + offset
        const ph = (t * (4.3 + 0.4 * Math.sin(offset))) % 1
        const inWord = Math.sin(t * 1.25 + offset * 2.0) > -0.55 ? 1 : 0
        const loud = 0.55 + 0.35 * Math.sin(t * 2.1 + offset) * Math.sin(t * 0.7 + offset * 3.0)
        return inWord * loud * Math.exp(-ph * 4.5) * Math.min(1, ph * 25)
    }

    component Caption: Text {
        Layout.fillWidth: true
        textFormat: Text.PlainText
        horizontalAlignment: Text.AlignHCenter
        elide: Text.ElideRight
        color: Theme.textSubtle
        font.family: Theme.font
        font.pixelSize: Theme.fontCaption
    }

    component PhaseTile: ColumnLayout {
        id: tile
        property string phase
        property string note
        property string characterId: Characters.DEFAULT_ID
        property real level: 0
        property real seed: 0
        property int orbSize: GooseMetrics.px(176)
        Layout.fillWidth: true
        spacing: Theme.s1

        VoiceOrb {
            Layout.alignment: Qt.AlignHCenter
            Layout.preferredWidth: tile.orbSize
            Layout.preferredHeight: tile.orbSize
            phase: tile.phase
            skin: Characters.skin(tile.characterId)
            level: tile.level
            seed: tile.seed
        }
        Text {
            Layout.fillWidth: true
            text: tile.phase.charAt(0).toUpperCase() + tile.phase.slice(1)
                  + (tile.characterId !== Characters.DEFAULT_ID ? " · " + Characters.get(tile.characterId).name : "")
            textFormat: Text.PlainText
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideRight
            color: Theme.text
            font.family: Theme.font
            font.pixelSize: Theme.fontBody
            font.weight: Theme.weightMedium
        }
        Caption { text: tile.note }
    }

    // The desktop talk indicator: the orb as the hero, overhanging a slim elevated capsule that
    // carries the phase and one line of detail. The orb's light, dial and rings play out around
    // it over the desktop; the text sits on the capsule, clear of the dial.
    component Indicator: Item {
        id: indicator
        property string phase
        property string title
        property string detail
        property string characterId: Characters.DEFAULT_ID
        property real level: 0
        property real seed: 0
        readonly property int orbSize: GooseMetrics.px(112)
        // Text clears the orb's listening dial (0.4 x its size from the center) plus a small gap.
        readonly property real textX: Math.round(0.95 * orbSize) + Theme.s1
        implicitWidth: textX + textColumn.implicitWidth + Theme.s5
        implicitHeight: orbSize

        // Layers: shadow, capsule, orb, then text above the orb's light.
        GooseShadow {
            anchors.fill: capsule
            radius: capsule.radius
            level: 2
        }
        Rectangle {
            id: capsule
            x: indicator.orbSize / 2
            anchors.verticalCenter: parent.verticalCenter
            width: indicator.implicitWidth - x
            height: GooseMetrics.px(48)
            radius: height / 2
            color: Theme.overlay
            // The hairline over the fill, as on kit panels (a translucent edge would show the shadow).
            Rectangle {
                anchors.fill: parent
                radius: parent.radius
                color: "transparent"
                border.width: Theme.hairline
                border.color: Theme.line
            }
        }
        VoiceOrb {
            width: indicator.orbSize
            height: indicator.orbSize
            phase: indicator.phase
            skin: Characters.skin(indicator.characterId)
            level: indicator.level
            seed: indicator.seed
        }
        Column {
            id: textColumn
            x: indicator.textX
            anchors.verticalCenter: parent.verticalCenter
            spacing: Theme.space(0.25)
            Text {
                text: indicator.title
                textFormat: Text.PlainText
                color: Theme.text
                font.family: Theme.font
                font.pixelSize: Theme.fontBody
                font.weight: Theme.weightMedium
            }
            Text {
                text: indicator.detail
                textFormat: Text.PlainText
                color: Theme.textMuted
                font.family: Theme.font
                font.pixelSize: Theme.fontCaption
                font.features: ({ "tnum": 1 })
            }
        }
    }

    ColumnLayout {
        id: page
        x: gallery.pad
        y: gallery.pad
        width: gallery.width - 2 * gallery.pad
        spacing: Theme.s8

        GooseSectionHeader {
            Layout.fillWidth: true
            style: "page"
            title: "Voice and characters"
            description: "The talk indicator, the cast and their portraits. Listening and speaking follow a synthetic voice."
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: Theme.s4
            GooseSectionHeader {
                Layout.fillWidth: true
                title: "Talk indicator"
                description: "One orb for every phase. Listening wears the pale \"you\" palette and the open-mic dial; "
                             + "speaking wears the character's skin, so the turn change always shows."
            }
            GridLayout {
                Layout.fillWidth: true
                uniformCellWidths: true
                columns: 5
                columnSpacing: Theme.s4
                rowSpacing: Theme.s6
                PhaseTile { phase: "idle"; note: "Dim ember, slow breath" }
                PhaseTile { phase: "listening"; note: "Dial reacts to your voice"; level: gallery.voiceAt(0.37); seed: 20 }
                PhaseTile { phase: "transcribing"; note: "Tightens, comet orbits"; seed: 40 }
                PhaseTile { phase: "thinking"; note: "Inner vortex churns"; seed: 47 }
                PhaseTile { phase: "speaking"; note: "Core flares, rings on syllables"; level: gallery.voiceAt(1.7); seed: 90 }
                PhaseTile { phase: "preparing"; note: "Same orbit, before speech"; seed: 122 }
                PhaseTile { phase: "sending"; note: "Same orbit, handing off"; seed: 164 }
                PhaseTile { phase: "paused"; note: "Desaturated and still"; seed: 200 }
                PhaseTile { phase: "error"; note: "Alarm red, double beat"; seed: 223 }
                PhaseTile {
                    phase: "speaking"
                    characterId: "honk"
                    note: "A character's own skin"
                    level: gallery.voiceAt(5.3)
                    seed: 281
                }
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: Theme.s4
            GooseSectionHeader {
                Layout.fillWidth: true
                title: "Cast"
                description: "Each character has a face, a voice and a way of talking. GoOSe is selected; GLaDOS is speaking."
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.s4
                Repeater {
                    model: Characters.list()
                    delegate: GooseCard {
                        id: card
                        required property var modelData
                        required property int index
                        Layout.fillWidth: true
                        Layout.preferredWidth: 1
                        padding: Theme.s4
                        spacing: Theme.s1
                        GooseAvatar {
                            Layout.alignment: Qt.AlignHCenter
                            Layout.bottomMargin: Theme.s2
                            characterId: card.modelData.id
                            size: GooseMetrics.px(96)
                            live: true
                            selected: card.modelData.id === Characters.DEFAULT_ID
                            speaking: card.modelData.id === "lab_ai"
                            level: speaking ? gallery.voiceAt(card.index * 0.77) : 0
                        }
                        Text {
                            Layout.fillWidth: true
                            text: card.modelData.name
                            textFormat: Text.PlainText
                            horizontalAlignment: Text.AlignHCenter
                            elide: Text.ElideRight
                            color: Theme.text
                            font.family: Theme.font
                            font.pixelSize: Theme.fontHeading
                            font.weight: Theme.weightSemibold
                        }
                        Text {
                            Layout.fillWidth: true
                            text: card.modelData.title
                            textFormat: Text.PlainText
                            horizontalAlignment: Text.AlignHCenter
                            elide: Text.ElideRight
                            color: Theme.textMuted
                            font.family: Theme.font
                            font.pixelSize: Theme.fontSmall
                        }
                        Caption {
                            text: card.modelData.traits.join(" · ")
                        }
                    }
                }
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: Theme.s4
            GooseSectionHeader {
                Layout.fillWidth: true
                title: "Portraits"
                description: "At rest an avatar is a still portrait: the live orb's first frame as one small image, "
                             + "with no orb behind it. It turns live while speaking, or with live: true."
            }
            GridLayout {
                columns: 6
                columnSpacing: Theme.s6
                rowSpacing: Theme.s3
                Repeater {
                    model: [
                        {label: "Still", live: false, speaking: false},
                        {label: "Live", live: true, speaking: false},
                        {label: "Speaking", live: false, speaking: true}
                    ]
                    delegate: Repeater {
                        id: portraitRow
                        required property var modelData
                        required property int index
                        model: [0, 24, 28, 40, 64, 96]
                        delegate: Item {
                            id: portraitCell
                            required property int modelData
                            required property int index
                            Layout.row: portraitRow.index
                            Layout.column: index
                            Layout.alignment: Qt.AlignVCenter
                            implicitWidth: index === 0 ? GooseMetrics.px(72) : GooseMetrics.px(modelData)
                            implicitHeight: GooseMetrics.px(96)
                            Text {
                                visible: portraitCell.index === 0
                                anchors.verticalCenter: parent.verticalCenter
                                text: portraitRow.modelData.label
                                textFormat: Text.PlainText
                                color: Theme.textMuted
                                font.family: Theme.font
                                font.pixelSize: Theme.fontSmall
                            }
                            GooseAvatar {
                                visible: portraitCell.index > 0
                                anchors.centerIn: parent
                                characterId: "honk"
                                size: GooseMetrics.px(Math.max(1, portraitCell.modelData))
                                live: portraitRow.modelData.live
                                speaking: portraitRow.modelData.speaking
                                level: speaking ? gallery.voiceAt(2.3 + portraitCell.index * 0.41) : 0
                            }
                        }
                    }
                }
                Item { Layout.row: 3; Layout.column: 0; implicitWidth: 1; implicitHeight: 1 }
                Repeater {
                    model: [24, 28, 40, 64, 96]
                    delegate: Caption {
                        required property int modelData
                        required property int index
                        Layout.row: 3
                        Layout.column: index + 1
                        Layout.fillWidth: false
                        Layout.preferredWidth: GooseMetrics.px(Math.max(modelData, 40))
                        text: modelData + " px"
                    }
                }
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: Theme.s4
            GooseSectionHeader {
                Layout.fillWidth: true
                title: "Desktop indicator"
                description: "The bottom-right overlay at 1x. The orb is the hero; a slim capsule carries the phase and one line of detail."
            }
            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: indicators.implicitHeight + 2 * Theme.s6
                radius: Theme.radiusLg
                color: Theme.sunken
                border.width: Theme.hairline
                border.color: Theme.line
                Row {
                    id: indicators
                    anchors.right: parent.right
                    anchors.rightMargin: Theme.s6
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Theme.s6
                    Indicator {
                        phase: "listening"; title: "Listening"; detail: "To GoOSe · 0:07"
                        level: gallery.voiceAt(6.1); seed: 433
                    }
                    Indicator { phase: "transcribing"; title: "Transcribing"; detail: "Dictation"; seed: 512 }
                    Indicator {
                        phase: "speaking"; title: "Speaking"; detail: "GoOSe · voice output"
                        level: gallery.voiceAt(7.4); seed: 525
                    }
                    Indicator {
                        phase: "error"; title: "Couldn't transcribe"; detail: "Microphone unavailable"
                        seed: 610
                    }
                }
            }
        }
    }
}
