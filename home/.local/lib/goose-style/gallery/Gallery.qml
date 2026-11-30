import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import ".."
import "../Characters.js" as Characters

// The goose-style showcase: the kit composed the way surfaces use it, not a
// catalog. A Settings window, the Voice & personality panel over a chat, a
// form, a status list, empty / loading / error states, the cast and the three
// talk indicator styles. Rendered by uishot for design review (1280 wide);
// below 760 px it reflows into one column the way real surfaces do: an
// icon-rail sidebar, selects in place of segmented controls, stacked states.
// `popups` lists the overlays it opens; grab the window root to include them
// (DESIGN.md, "Screenshots").
Rectangle {
    id: gallery

    readonly property bool narrow: width < GooseMetrics.px(760)
    readonly property int pad: narrow ? Theme.s4 : Theme.s8
    readonly property int gutter: Theme.s6
    readonly property real contentWidth: Math.max(0, width - 2 * pad)
    readonly property real column: (contentWidth - 11 * gutter) / 12
    // The two windows of the first row share one height: the taller of the Settings
    // page and the chat window whose panel shows all of its content.
    readonly property int windowHeight: Math.ceil(Math.max(GooseMetrics.px(728), settingsWindow.implicitHeight,
                                                           agent.implicitHeight))
    readonly property var popups: [agent.popup]

    // Width of n columns of the 12-column grid; the full width when narrow.
    function span(n) { return narrow ? contentWidth : Math.floor(n * column + (n - 1) * gutter) }
    // Short descriptive lines keep their last two words together, so a wrap never
    // leaves one word alone on the last line.
    function nb(text) { return String(text || "").replace(/ (\S+)$/, "\u00a0$1") }

    implicitWidth: 1280
    implicitHeight: page.implicitHeight + 2 * pad
    color: Theme.bg

    // Open the panel once the layouts have placed its anchor.
    Timer {
        interval: 250
        running: true
        onTriggered: agent.popup.open()
    }

    // A synthetic voice for the orbs: syllables at ~4.5 Hz with pauses between words.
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

    // ---- Building blocks of the page (not part of the kit)

    // One showcase block: a caption naming the pattern and the parts it is made of.
    component Sample: ColumnLayout {
        id: sample
        property string title
        property string parts
        default property alias content: body.data
        Layout.alignment: Qt.AlignTop
        spacing: Theme.s3

        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.s2
            Text {
                Layout.alignment: Qt.AlignBaseline
                text: sample.title
                textFormat: Text.PlainText
                color: Theme.text
                font.family: Theme.font
                font.pixelSize: Theme.fontSmall
                font.weight: Theme.weightMedium
            }
            Text {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignBaseline
                text: sample.parts
                textFormat: Text.PlainText
                elide: Text.ElideRight
                color: Theme.textSubtle
                font.family: Theme.font
                font.pixelSize: Theme.fontCaption
            }
        }
        ColumnLayout {
            id: body
            Layout.fillWidth: true
            spacing: Theme.s3
        }
    }

    // A stand-in application window: bg canvas, compositor rounding, hairline edge.
    component Window: Rectangle {
        radius: Theme.radiusWindow
        color: Theme.bg
        border.width: Theme.hairline
        border.color: Theme.line
    }

    // ---- Settings: sidebar navigation + a page of row groups
    component SettingsWindow: Window {
        id: settings

        // Below ~560 px the sidebar becomes an icon rail and segmented choices become selects.
        readonly property bool rail: width < GooseMetrics.px(560)
        readonly property var pages: [
            {icon: "grid-2x2", label: "Desktop"},
            {icon: "sliders-horizontal", label: "Hardware"},
            {icon: "monitor", label: "Displays"},
            {icon: "mic", label: "Capture & voice"},
            {icon: "folder", label: "Apps & files"},
            {icon: "message-square", label: "Agent", badge: "2"},
            {icon: "circle-question-mark", label: "Help"},
            {icon: "lock-keyhole", label: "Session"}
        ]
        readonly property var sizes: ["90%", "100%", "110%", "125%"]
        readonly property var motions: [
            {id: "subtle", label: "Subtle"}, {id: "reduced", label: "Reduced"}, {id: "off", label: "Off"}
        ]
        // Stacked choices share one width, so their edges line up: segmented
        // controls when wide, the selects GooseChoice turns them into in the rail.
        readonly property int choiceWidth: GooseMetrics.px(232)
        readonly property real selectWidth: Math.max(sizeChoice.implicitWidth, motionChoice.implicitWidth,
                                                     dockSelect.implicitWidth)

        implicitHeight: Math.max(sidebarColumn.implicitHeight + 2 * Theme.s3, pageColumn.implicitHeight + 2 * Theme.s5)

        Rectangle {
            id: sidebar
            x: Theme.hairline
            y: Theme.hairline
            width: settings.rail ? Theme.controlMd + 2 * Theme.s2 : GooseMetrics.px(208)
            height: parent.height - 2 * Theme.hairline
            topLeftRadius: Theme.radiusWindow - Theme.hairline
            bottomLeftRadius: Theme.radiusWindow - Theme.hairline
            color: Theme.surface

            ColumnLayout {
                id: sidebarColumn
                anchors.fill: parent
                anchors.margins: settings.rail ? Theme.s2 : Theme.s3
                spacing: Theme.space(0.5)

                // The goose mark lines up with the navigation icons below it.
                Item {
                    Layout.fillWidth: true
                    Layout.preferredHeight: Theme.controlMd
                    Layout.bottomMargin: Theme.s3
                    Row {
                        x: settings.rail ? Math.round((parent.width - width) / 2) : Theme.s3 - GooseMetrics.px(2)
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: Theme.s2
                        GooseIcon {
                            anchors.verticalCenter: parent.verticalCenter
                            name: "goose"
                            size: Theme.iconMd
                            stroke: Theme.iconStroke
                            color: Theme.accentText
                        }
                        GooseWordmark {
                            visible: !settings.rail
                            anchors.verticalCenter: parent.verticalCenter
                            font.pixelSize: Theme.fontHeading
                        }
                    }
                }
                Repeater {
                    model: settings.pages
                    delegate: GooseNavItem {
                        required property var modelData
                        required property int index
                        Layout.fillWidth: true
                        compact: settings.rail
                        iconName: modelData.icon
                        text: modelData.label
                        badge: modelData.badge || ""
                        selected: index === 0
                    }
                }
                Item { Layout.fillHeight: true }
                RowLayout {
                    visible: !settings.rail
                    Layout.leftMargin: Theme.s3 - GooseMetrics.px(2)
                    spacing: Theme.s2
                    Text {
                        text: "Open with"
                        textFormat: Text.PlainText
                        color: Theme.textSubtle
                        font.family: Theme.font
                        font.pixelSize: Theme.fontCaption
                    }
                    GooseKbd { text: "Super+,"; size: "sm" }
                }
            }
        }

        Item {
            id: content
            readonly property int side: settings.rail ? Theme.s4 : Theme.s6
            x: sidebar.x + sidebar.width
            width: parent.width - x - Theme.hairline
            height: parent.height

            ColumnLayout {
                id: pageColumn
                x: content.side
                y: Theme.s5
                width: content.width - 2 * content.side
                spacing: Theme.s6

                GooseSectionHeader {
                    Layout.fillWidth: true
                    style: "page"
                    title: "Desktop"
                    description: "A quieter space. Everything within reach."
                }

                GooseRowGroup {
                    Layout.fillWidth: true
                    title: "Appearance"
                    GooseRow { iconName: "palette"; title: "Theme"; value: "Ember"; clickable: true }
                    GooseRow {
                        iconName: "zoom-in"
                        title: "Interface size"
                        trailing: GooseChoice {
                            id: sizeChoice
                            Layout.preferredWidth: settings.rail ? settings.selectWidth : settings.choiceWidth
                            size: "sm"
                            compact: settings.rail
                            model: settings.sizes
                            currentId: "100%"
                            Accessible.name: "Interface size"
                        }
                    }
                    GooseRow {
                        iconName: "sparkles"
                        title: "Animations"
                        trailing: GooseChoice {
                            id: motionChoice
                            Layout.preferredWidth: settings.rail ? settings.selectWidth : settings.choiceWidth
                            size: "sm"
                            compact: settings.rail
                            model: settings.motions
                            currentId: "subtle"
                            Accessible.name: "Animations"
                        }
                    }
                    GooseRow { iconName: "image"; title: "Backgrounds"; subtitle: "Opens the wallpaper picker"; external: true }
                }

                GooseRowGroup {
                    Layout.fillWidth: true
                    title: "Dock"
                    description: "Choose when the bottom bar takes space."
                    GooseRow {
                        iconName: "eye-off"
                        title: "Smart hide"
                        subtitle: "Slides in at the bottom edge"
                        trailing: GooseSwitch { checked: true; Accessible.name: "Smart hide" }
                    }
                    GooseRow {
                        iconName: "move"
                        title: "Position"
                        trailing: GooseSelect {
                            id: dockSelect
                            Layout.preferredWidth: settings.rail ? settings.selectWidth : implicitWidth
                            size: "sm"
                            model: ["Bottom", "Left", "Right"]
                            Accessible.name: "Dock position"
                        }
                    }
                    GooseRow { iconName: "pin"; title: "Pinned apps"; value: "8 apps"; clickable: true }
                }

                GooseRowGroup {
                    Layout.fillWidth: true
                    title: "Workspaces"
                    GooseRow {
                        iconName: "layers"
                        title: "Workspaces"
                        subtitle: "Shown on the dock"
                        trailing: GooseStepper {
                            size: "sm"
                            from: 1
                            to: 9
                            value: 4
                            Accessible.name: "Workspaces"
                        }
                    }
                    GooseRow {
                        iconName: "rotate-ccw"
                        title: "Restore saved layout"
                        subtitle: "No layout saved yet"
                        clickable: true
                        enabled: false
                    }
                }

                // A level that is kept but silent: the muted slider stays at full opacity.
                GooseRowGroup {
                    Layout.fillWidth: true
                    title: "Notifications"
                    GooseRow {
                        iconName: "bell-off"
                        title: "Do not disturb"
                        subtitle: gallery.nb("Banners wait in the notification center")
                        trailing: GooseSwitch { checked: true; Accessible.name: "Do not disturb" }
                    }
                    GooseRow {
                        iconName: "volume-2"
                        title: "Alert volume"
                        subtitle: "Muted by Do\u00a0not\u00a0disturb"     // the setting's name never breaks
                        trailing: GooseSlider {
                            Layout.preferredWidth: settings.rail ? GooseMetrics.px(96) : GooseMetrics.px(160)
                            from: 0
                            to: 100
                            value: 60
                            muted: true
                            Accessible.name: "Alert volume"
                        }
                    }
                }
            }
        }
    }

    // ---- Agent: a chat window with the Voice & personality panel over its chat column
    component AgentWindow: Window {
        id: chat
        property alias popup: panel
        // A character with a voice of its own: picking it switched the voice.
        property string current: "spongebob"
        readonly property var character: Characters.get(current)
        readonly property var sample: character.samples[0]
        readonly property var levels: Characters.roleplayLevels()
        readonly property var levelIcons: ({light: "sparkle", playful: "sparkles", full: "drama"})
        readonly property bool compactPanel: panel.width < GooseMetrics.px(420)

        // Tall enough for the panel to show all of its content without scrolling.
        implicitHeight: header.height + panel.naturalHeight + 2 * panel.edgeMargin + composer.height + Theme.s3

        RowLayout {
            id: header
            x: Theme.s4
            width: parent.width - Theme.s4 - Theme.s2
            height: GooseMetrics.px(48)
            spacing: Theme.s1
            Text {
                Layout.fillWidth: true
                text: "Tidy the Downloads folder"
                textFormat: Text.PlainText
                elide: Text.ElideRight
                color: Theme.text
                font.family: Theme.font
                font.pixelSize: Theme.fontBody
                font.weight: Theme.weightMedium
            }
            GooseIconButton { iconName: "square-pen"; hint: "New chat"; size: "sm" }
            GooseIconButton { iconName: "ellipsis"; hint: "More"; size: "sm" }
        }

        // The chat column between the header and the composer: large panels cover it
        // (inside the window's hairline, which the compositor would draw).
        Item {
            id: chatColumn
            x: Theme.hairline
            y: header.height
            width: parent.width - 2 * Theme.hairline
            height: composer.y - y
        }

        ColumnLayout {
            id: transcript
            x: Theme.s5
            y: header.height + Theme.s3
            width: parent.width - 2 * Theme.s5
            spacing: Theme.s4

            Rectangle {
                Layout.alignment: Qt.AlignRight
                readonly property int maxWidth: Math.round(transcript.width * 0.82)
                implicitWidth: Math.min(maxWidth, userText.implicitWidth + 2 * Theme.s3)
                implicitHeight: userText.implicitHeight + 2 * Theme.s2
                radius: Theme.radiusLg
                color: Theme.raised
                Text {
                    id: userText
                    x: Theme.s3
                    y: Theme.s2
                    width: parent.width - 2 * Theme.s3
                    text: "Sort my Downloads by type and clear out installers older than a month."
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    color: Theme.text
                    font.family: Theme.font
                    font.pixelSize: Theme.fontLarge
                }
            }
            Text {
                Layout.fillWidth: true
                text: "Done. I moved 214 files into Documents, Images, Archives and Installers, and deleted "
                      + "9 installers older than a month (1.8 GB). Nothing outside Downloads was touched."
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                lineHeight: 1.2
                color: Theme.text
                font.family: Theme.font
                font.pixelSize: Theme.fontLarge
            }
        }

        Rectangle {
            id: composer
            x: Theme.s3
            y: parent.height - height - Theme.s3
            width: parent.width - 2 * Theme.s3
            height: GooseMetrics.px(92)
            radius: Theme.radiusLg
            color: Theme.surface
            border.width: Theme.hairline
            border.color: Theme.line

            Text {
                x: Theme.s4
                y: Theme.s3
                text: "Ask " + chat.character.name + "…"
                textFormat: Text.PlainText
                color: Theme.textSubtle
                font.family: Theme.font
                font.pixelSize: Theme.fontLarge
            }
            RowLayout {
                x: Theme.s2
                y: parent.height - height - Theme.s2
                width: parent.width - 2 * Theme.s2
                spacing: Theme.s1
                // The character's face: a still portrait (it opens Voice & personality).
                GooseAvatar {
                    Layout.leftMargin: Theme.space(1.5)
                    Layout.rightMargin: Theme.s1
                    characterId: chat.current
                    size: Theme.controlSm
                    wellColor: Theme.raised
                }
                GooseIconButton { iconName: "plus"; hint: "Attach"; size: "sm" }
                // The model trigger opens a picker popup (DESIGN: Toolbars).
                GooseButton {
                    size: "sm"
                    variant: "ghost"
                    text: "Opus 5.5"
                    trailingIconName: "chevrons-up-down"
                    Accessible.description: "Model"
                }
                Item { Layout.fillWidth: true }
                GooseIconButton { iconName: "mic"; hint: "Talk"; size: "sm" }
                // Round, and primary only when it can send: the composer is empty.
                GooseIconButton { iconName: "arrow-up"; hint: "Send"; round: true; variant: "secondary"; enabled: false }
            }
        }

        GoosePopup {
            id: panel
            // A large panel: it covers the chat column, its edges on the composer's edges.
            anchorItem: chatColumn
            placement: "fill"
            compact: chat.compactPanel
            title: "Voice & personality"
            subtitle: compact ? "" : "Who answers, and how it sounds."
            bodySpacing: Theme.s4
            // A heavy panel builds its header actions, tabs and save bar on the first open
            // (the *Component slots), like its body would; closed, it costs little.
            headerActionsComponent: GooseIconButton { iconName: "ellipsis"; hint: "More"; size: "sm" }

            toolbarComponent: GooseTabs {
                Layout.fillWidth: true
                model: ["Character", "Voice", "Indicator", "Corrections"]
            }

            // The cast: one portrait card each. The chosen one breathes; the rest are still portraits.
            Item {
                id: cast
                readonly property int count: Characters.list().length
                // Not floored: a whole pixel less would elide "SpongeBob" in the narrowest strip.
                readonly property real cardWidth: Math.min(GooseMetrics.px(120), width / count)
                Layout.fillWidth: true
                // Cards have no fill at rest, so their labels may use the side padding.
                Layout.leftMargin: chat.compactPanel ? -Theme.s3 : -Theme.s2
                Layout.rightMargin: chat.compactPanel ? -Theme.s3 : -Theme.s2
                implicitHeight: castRow.implicitHeight
                Accessible.role: Accessible.Grouping
                Accessible.name: "Cast"
                Row {
                    id: castRow
                    x: Math.round((cast.width - cast.cardWidth * cast.count) / 2)
                    Repeater {
                        model: Characters.list()
                        delegate: GooseCharacterCard {
                            required property var modelData
                            width: cast.cardWidth
                            characterId: modelData.id
                            avatarSize: chat.compactPanel ? GooseMetrics.px(40) : GooseMetrics.px(44)
                            showTitle: false
                            selected: modelData.id === chat.current
                            animated: selected
                            onClicked: chat.current = modelData.id
                        }
                    }
                }
            }

            // Roleplay strength: a segmented choice with room, a select when narrow.
            ColumnLayout {
                Layout.fillWidth: true
                spacing: Theme.s1
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.s3
                    Text {
                        Layout.fillWidth: true
                        text: "Roleplay strength"
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        color: Theme.text
                        font.family: Theme.font
                        font.pixelSize: Theme.fontBody
                        font.weight: Theme.weightMedium
                    }
                    GooseSegmented {
                        visible: !chat.compactPanel
                        size: "sm"
                        model: chat.levels.map(level => ({id: level.id, label: level.label,
                                                          iconName: chat.levelIcons[level.id]}))
                        currentId: "playful"
                        Accessible.name: "Roleplay strength"
                    }
                    GooseSelect {
                        visible: chat.compactPanel
                        size: "sm"
                        model: chat.levels.map(level => level.label)
                        currentIndex: 1
                        Accessible.name: "Roleplay strength"
                    }
                }
                Text {
                    Layout.fillWidth: true
                    text: gallery.nb(chat.levels[1].description)
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    color: Theme.textMuted
                    font.family: Theme.font
                    font.pixelSize: Theme.fontSmall
                }
            }

            // The stage: the chosen character up close, with a sample of how it talks.
            GooseCard {
                id: stage
                readonly property int orbSize: chat.compactPanel ? GooseMetrics.px(64) : GooseMetrics.px(80)
                Layout.fillWidth: true
                level: 1
                padding: chat.compactPanel ? Theme.s3 : Theme.s4
                spacing: Theme.s3

                RowLayout {
                    Layout.fillWidth: true
                    spacing: chat.compactPanel ? Theme.s3 : Theme.s4
                    Item {
                        Layout.alignment: Qt.AlignTop
                        implicitWidth: stage.orbSize
                        implicitHeight: stage.orbSize
                        VoiceOrb {
                            anchors.fill: parent
                            // A little beyond the box, so the glow is never cut by the layout.
                            anchors.margins: -Theme.s2
                            bodyScale: 1.15
                            skin: chat.character.skin
                            phase: "speaking"
                            level: gallery.voiceAt(3.1)
                            seed: 97.3
                            label: chat.character.name + ", speaking"
                        }
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.alignment: Qt.AlignVCenter
                        spacing: Theme.space(0.5)
                        Text {
                            Layout.fillWidth: true
                            text: chat.character.name
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                            color: Theme.text
                            font.family: Theme.font
                            font.pixelSize: Theme.fontTitle
                            font.weight: Theme.weightSemibold
                            font.letterSpacing: Theme.trackingTight
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.space(1.5)
                            GooseIcon {
                                name: chat.character.emblem
                                size: Theme.iconXs
                                stroke: Theme.iconStroke
                                color: Theme.textMuted
                            }
                            Text {
                                Layout.fillWidth: true
                                text: chat.character.title
                                textFormat: Text.PlainText
                                elide: Text.ElideRight
                                color: Theme.textMuted
                                font.family: Theme.font
                                font.pixelSize: Theme.fontSmall
                                font.weight: Theme.weightMedium
                            }
                        }
                        Text {
                            Layout.fillWidth: true
                            Layout.topMargin: Theme.space(0.5)
                            text: gallery.nb(chat.character.tagline)
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                            color: Theme.textMuted
                            font.family: Theme.font
                            font.pixelSize: Theme.fontSmall
                        }
                        Flow {
                            Layout.fillWidth: true
                            Layout.topMargin: Theme.s1
                            spacing: Theme.s1
                            Repeater {
                                model: chat.character.traits
                                delegate: GooseBadge { required property string modelData; text: modelData; size: "sm" }
                            }
                        }
                    }
                }

                // Picking a character with a voice of its own switched to it, with a way back.
                GooseNotice {
                    style: "inline"
                    iconName: "audio-lines"
                    text: gallery.nb("Switched to " + chat.character.name + "'s own voice.")
                    actions: GooseButton {
                        size: "sm"
                        variant: "ghost"
                        iconName: "undo-2"
                        text: chat.compactPanel ? "Undo" : "Keep Kristin"
                        Accessible.name: "Keep my current voice"
                    }
                }

                // A sample chat in the transcript's look: the prompt in a bubble, the reply as reading text.
                Rectangle {
                    Layout.alignment: Qt.AlignRight
                    Layout.topMargin: Theme.s1
                    Layout.maximumWidth: Math.round(parent.width * 0.85)
                    implicitWidth: Math.ceil(promptText.implicitWidth) + 2 * Theme.s3
                    implicitHeight: promptText.implicitHeight + 2 * Theme.s2
                    radius: Theme.radiusLg
                    color: Theme.control
                    Text {
                        id: promptText
                        x: Theme.s3
                        y: Theme.s2
                        width: parent.width - 2 * Theme.s3
                        text: chat.sample.prompt
                        textFormat: Text.PlainText
                        wrapMode: Text.Wrap
                        color: Theme.text
                        font.family: Theme.font
                        font.pixelSize: Theme.fontLarge
                    }
                }
                Text {
                    Layout.fillWidth: true
                    text: chat.sample.reply
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    lineHeight: 1.15
                    color: Theme.text
                    font.family: Theme.font
                    font.pixelSize: Theme.fontLarge
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.s2
                    GooseButton { size: "sm"; iconName: "play"; text: "Listen" }
                    Text {
                        Layout.fillWidth: true
                        text: "In " + chat.character.name + "'s own voice"
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        color: Theme.textSubtle
                        font.family: Theme.font
                        font.pixelSize: Theme.fontCaption
                    }
                }
            }

            // The save bar, shown while there is something to save (footerVisible).
            footerLeadingComponent: RowLayout {
                spacing: Theme.s2
                GooseIcon {
                    name: "pencil"
                    size: Theme.iconXs
                    stroke: Theme.iconStroke
                    color: Theme.textMuted
                }
                Text {
                    text: "Unsaved changes"
                    textFormat: Text.PlainText
                    color: Theme.textMuted
                    font.family: Theme.font
                    font.pixelSize: Theme.fontSmall
                }
            }
            footerComponent: RowLayout {
                spacing: Theme.s2
                // Compact, the secondary action collapses to its icon (the label becomes its tooltip).
                GooseButton {
                    text: "Revert"
                    iconName: "undo-2"
                    variant: "ghost"
                    display: chat.compactPanel ? AbstractButton.IconOnly : AbstractButton.TextOnly
                }
                GooseButton { text: "Save changes"; variant: "primary" }
            }
        }
    }

    // ---- The desktop talk indicator, in its three styles (the shell's VoiceIndicator).

    // Pulse: the orb overhangs a slim elevated capsule with the phase and one line of detail.
    component TalkIndicator: Item {
        id: indicator
        property string phase
        property string title
        property string detail
        property real level: 0
        property real seed: 0
        property var skin: Characters.skin(Characters.DEFAULT_ID)
        readonly property int orbSize: GooseMetrics.px(112)
        // The text clears the listening dial (0.4 x the orb size from its centre).
        readonly property real textX: Math.round(0.95 * orbSize) + Theme.s1
        implicitWidth: textX + Math.ceil(textColumn.implicitWidth) + Theme.s5
        implicitHeight: orbSize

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
            // The hairline over the fill, as on kit panels.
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
            level: indicator.level
            seed: indicator.seed
            skin: indicator.skin
            label: indicator.title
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
                font.features: { "tnum": 1 }
            }
        }
    }

    // The capsule's waveform: the voice's recent history flows out of the orb, newest first.
    component Wave: Item {
        id: wave
        property color tone: Theme.accent
        property real offset: 0             // which stretch of the synthetic voice
        readonly property int bars: 16
        readonly property real barWidth: GooseMetrics.px(3)
        readonly property real step: GooseMetrics.px(6)
        implicitWidth: bars * step - (step - barWidth)
        implicitHeight: GooseMetrics.px(24)
        Accessible.ignored: true

        // The envelope the shell's wave follows: a fast attack and a ~140 ms release, so the
        // bars dip between syllables instead of dropping to dots.
        function envelopeAt(t) {
            let e = 0
            for (let k = 0; k < 8; ++k)
                e = Math.max(e, gallery.voiceAt(t - k * 0.025) * Math.exp(-k * 0.025 / 0.14))
            return e
        }

        Repeater {
            model: wave.bars
            delegate: Rectangle {
                required property int index
                readonly property real amount: Math.pow(Math.max(0, Math.min(1, wave.envelopeAt(wave.offset - index * 0.075))), 0.7)
                readonly property real age: index / wave.bars
                x: index * wave.step
                width: wave.barWidth
                height: Math.max(width, Math.round(width + amount * (wave.height - width)))
                y: Math.round((wave.height - height) / 2)
                radius: width / 2
                color: wave.tone
                opacity: (0.3 + 0.7 * Math.pow(1 - age, 0.8)) * (0.55 + 0.45 * Math.min(1, amount * 2.5))
            }
        }
    }

    // Capsule: a compact pill with a mini orb, the waveform and a one-word label.
    component TalkCapsule: Item {
        id: pill
        property string phase: "speaking"
        property string label
        property var skin: Characters.skin(Characters.DEFAULT_ID)
        property real level: 0
        property real offset: 0
        property real seed: 0
        readonly property bool strong: phase === "listening" || phase === "error"
        readonly property int orbSize: GooseMetrics.px(36)
        readonly property real inset: Math.round((height - orbSize) / 2)
        implicitWidth: inset + orbSize + Theme.s2 + wave.implicitWidth + Theme.s3 + Math.ceil(labelText.implicitWidth) + Theme.s4
        implicitHeight: GooseMetrics.px(44)

        GooseShadow {
            anchors.fill: parent
            radius: height / 2
            level: 2
        }
        Rectangle {
            anchors.fill: parent
            radius: height / 2
            color: Theme.overlay
            Rectangle {
                anchors.fill: parent
                radius: parent.radius
                color: "transparent"
                border.width: Theme.hairline
                border.color: Theme.line
            }
        }
        VoiceOrb {
            x: pill.inset
            y: pill.inset
            width: pill.orbSize
            height: pill.orbSize
            phase: pill.phase
            level: pill.level
            seed: pill.seed
            skin: pill.skin
            label: pill.label
        }
        Wave {
            id: wave
            x: pill.inset + pill.orbSize + Theme.s2
            anchors.verticalCenter: parent.verticalCenter
            tone: pill.skin.colorCore
            offset: pill.offset
        }
        Text {
            id: labelText
            x: wave.x + wave.width + Theme.s3
            anchors.verticalCenter: parent.verticalCenter
            text: pill.label
            textFormat: Text.PlainText
            color: pill.strong ? Theme.text : Theme.textMuted
            font.family: Theme.font
            font.pixelSize: Theme.fontSmall
            font.weight: pill.strong ? Theme.weightMedium : Theme.weightRegular
            font.features: { "tnum": 1 }
        }
    }

    // Bloom: just the orb, larger; its phase is its accessible name.
    component TalkBloom: VoiceOrb {
        implicitWidth: GooseMetrics.px(136)
        implicitHeight: implicitWidth
    }

    // One indicator style on the stage: the composition, its name and the picker's copy.
    component StyleCell: ColumnLayout {
        id: cell
        property string name
        property string copy
        default property alias composition: stageBox.data
        Layout.fillWidth: true
        Layout.preferredWidth: 1
        Layout.alignment: Qt.AlignTop
        spacing: Theme.s1

        // Side by side, the cells share one stage height; stacked, each fits its composition.
        Item {
            id: stageBox
            Layout.fillWidth: true
            Layout.preferredHeight: gallery.narrow ? Math.ceil(childrenRect.height) + 2 * Theme.s2
                                                   : GooseMetrics.px(148)
        }
        Text {
            Layout.fillWidth: true
            text: cell.name
            textFormat: Text.PlainText
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideRight
            color: Theme.text
            font.family: Theme.font
            font.pixelSize: Theme.fontSmall
            font.weight: Theme.weightMedium
        }
        Text {
            Layout.fillWidth: true
            text: gallery.nb(cell.copy)
            textFormat: Text.PlainText
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            color: Theme.textMuted
            font.family: Theme.font
            font.pixelSize: Theme.fontCaption
        }
    }

    // ---- The page
    ColumnLayout {
        id: page
        x: gallery.pad
        y: gallery.pad
        width: gallery.contentWidth
        spacing: Theme.s8

        // Header: the mark, the system's name and its one-line idea.
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.s3

            Rectangle {
                Layout.alignment: Qt.AlignVCenter
                implicitWidth: Theme.controlLg
                implicitHeight: Theme.controlLg
                radius: Theme.radiusMd
                color: Theme.accentSoft
                GooseIcon {
                    anchors.centerIn: parent
                    name: "goose"
                    size: Theme.iconLg
                    stroke: Theme.iconStroke
                    color: Theme.accentText
                }
            }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: Theme.space(0.5)
                Row {
                    spacing: Theme.s2
                    GooseWordmark {
                        font.pixelSize: Theme.fontTitle
                        font.letterSpacing: Theme.trackingTight
                    }
                    Text {
                        text: "design system"
                        textFormat: Text.PlainText
                        color: Theme.textMuted
                        font.family: Theme.font
                        font.pixelSize: Theme.fontTitle
                        font.letterSpacing: Theme.trackingTight
                    }
                }
                Text {
                    Layout.fillWidth: true
                    text: "Quiet Graphite, live Ember. One kit for the desktop shell, Settings and the agent."
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    color: Theme.textMuted
                    font.family: Theme.font
                    font.pixelSize: Theme.fontSmall
                }
            }
        }

        GridLayout {
            Layout.fillWidth: true
            columns: gallery.narrow ? 1 : 2
            columnSpacing: gallery.gutter
            rowSpacing: Theme.s8

            Sample {
                Layout.preferredWidth: gallery.span(7)
                title: "Settings"
                parts: "GooseNavItem · GooseRowGroup · GooseRow · GooseChoice · GooseStepper · GooseSlider"
                SettingsWindow {
                    id: settingsWindow
                    Layout.fillWidth: true
                    Layout.preferredHeight: gallery.narrow ? implicitHeight : gallery.windowHeight
                }
            }
            Sample {
                Layout.preferredWidth: gallery.span(5)
                title: "Voice & personality"
                parts: "GoosePopup · GooseTabs · GooseCharacterCard · GooseNotice"
                AgentWindow {
                    id: agent
                    Layout.fillWidth: true
                    Layout.preferredHeight: gallery.narrow ? implicitHeight : gallery.windowHeight
                }
            }
        }

        GridLayout {
            Layout.fillWidth: true
            columns: gallery.narrow ? 1 : 2
            columnSpacing: gallery.gutter
            rowSpacing: Theme.s8

            Sample {
                Layout.preferredWidth: gallery.span(6)
                title: "Form"
                parts: "GooseCard · GooseField · GooseTextField · GooseSegmented · GooseSlider"

                GooseCard {
                    Layout.fillWidth: true
                    title: "Add a provider"
                    subtitle: "GoOSe sends requests to this endpoint. Keys stay in the GNOME keyring."
                    spacing: Theme.s4

                    GridLayout {
                        Layout.fillWidth: true
                        columns: gallery.narrow ? 1 : 2
                        columnSpacing: Theme.s4
                        rowSpacing: Theme.s4

                        GooseField {
                            Layout.fillWidth: true
                            Layout.preferredWidth: 1
                            label: "Name"
                            GooseTextField { Layout.fillWidth: true; text: "Home server" }
                        }
                        GooseField {
                            Layout.fillWidth: true
                            Layout.preferredWidth: 1
                            label: "Model"
                            GooseSelect {
                                Layout.fillWidth: true
                                model: ["llama-4-scout", "qwen3-coder", "gemma-3-27b"]
                            }
                        }
                        GooseField {
                            Layout.fillWidth: true
                            Layout.columnSpan: gallery.narrow ? 1 : 2
                            label: "Endpoint"
                            helper: "Ollama listens on port 11434."
                            GooseTextField {
                                Layout.fillWidth: true
                                leadingIconName: "link"
                                mono: true
                                text: "192.168.1.20:11434"
                                error: true
                                errorText: "Start with http:// or https://"
                            }
                        }
                        GooseField {
                            Layout.fillWidth: true
                            Layout.preferredWidth: 1
                            label: "Key storage"
                            GooseSegmented {
                                Layout.fillWidth: true
                                model: [{id: "keyring", label: "Keyring"}, {id: "broker", label: "Broker"},
                                        {id: "none", label: "None"}]
                                currentId: "keyring"
                            }
                        }
                        GooseField {
                            Layout.fillWidth: true
                            Layout.preferredWidth: 1
                            label: "Creativity"
                            GooseSlider {
                                id: creativity
                                Layout.fillWidth: true
                                // Same band as the md controls beside it, so the rows line up.
                                Layout.preferredHeight: Theme.controlMd
                                from: 0
                                to: 1
                                stepSize: 0.1
                                value: 0.4
                                showValue: true
                                valueText: creativity.value.toFixed(1)
                                valueWidth: GooseMetrics.px(28)
                            }
                        }
                    }

                    GooseSwitch {
                        Layout.fillWidth: true
                        text: "Use for voice replies"
                        description: "Short answers, read aloud in the character's voice."
                        checked: true
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.s1
                        spacing: Theme.s2
                        // Layouts never shrink a button below its natural width, so when
                        // narrow the secondary action collapses to its icon (same button).
                        GooseButton {
                            text: "Test connection"
                            iconName: "plug"
                            variant: "ghost"
                            flushStart: true
                            display: gallery.narrow ? AbstractButton.IconOnly : AbstractButton.TextBesideIcon
                        }
                        Item { Layout.fillWidth: true }
                        GooseButton { text: "Cancel" }
                        GooseButton { text: "Add provider"; variant: "primary" }
                    }
                }
            }

            Sample {
                Layout.preferredWidth: gallery.span(6)
                title: "List"
                parts: "GooseSearchField · GooseNotice · GooseRowGroup · GooseRow · GooseBadge"

                GooseSectionHeader {
                    Layout.fillWidth: true
                    title: "Background tasks"
                    description: "Agents working while you do something else."
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.s2
                    GooseSearchField { Layout.fillWidth: true; placeholderText: "Search tasks" }
                    GooseSelect {
                        visible: !gallery.narrow
                        iconName: "list-filter"
                        model: ["All tasks", "Running", "Scheduled", "Failed"]
                        Accessible.name: "Filter"
                    }
                    GooseButton { text: "New task"; iconName: "plus"; variant: "primary" }
                }
                // A message about the surface: a banner, its action on the trailing edge.
                GooseNotice {
                    iconName: "wifi-off"
                    text: "Offline. Tasks keep running and report back when you reconnect."
                    actionText: "Reconnect"
                }
                GooseRowGroup {
                    Layout.fillWidth: true
                    GooseRow {
                        iconName: "folder-open"
                        title: "Tidy the Downloads folder"
                        subtitle: "Sorting 214 files · Claude Opus 5.5"
                        subtitleLines: 1
                        clickable: true
                        trailing: GooseBadge { text: "Running"; tone: "accent"; dot: true }
                    }
                    GooseRow {
                        iconName: "mail"
                        title: "Summarize unread mail"
                        subtitle: "Waiting for your approval"
                        subtitleLines: 1
                        clickable: true
                        previewState: "hover"
                        trailing: GooseBadge { text: "Needs you"; tone: "warning"; iconName: "user-round" }
                    }
                    GooseRow {
                        iconName: "refresh-cw"
                        title: "Sync notes to Drive"
                        subtitle: "Sign-in expired 12 minutes ago"
                        subtitleLines: 1
                        clickable: true
                        trailing: GooseBadge { text: "Failed"; tone: "danger"; iconName: "circle-alert" }
                    }
                    GooseRow {
                        iconName: "calendar"
                        title: "Weekly status report"
                        subtitle: "Fridays at 16:00"
                        subtitleLines: 1
                        clickable: true
                        trailing: GooseBadge { text: "Scheduled" }
                    }
                    GooseRow {
                        iconName: "image"
                        title: "Index the photo library"
                        subtitle: "12,408 photos · 2 hours ago"
                        subtitleLines: 1
                        clickable: true
                        trailing: GooseBadge { text: "Done"; tone: "success"; iconName: "check" }
                    }
                }
            }
        }

        GridLayout {
            Layout.fillWidth: true
            columns: gallery.narrow ? 1 : 2
            columnSpacing: gallery.gutter
            rowSpacing: Theme.s8

            Sample {
                Layout.preferredWidth: gallery.span(6)
                Layout.fillHeight: true
                title: "Empty, loading, error"
                parts: "GooseEmptyState · GooseSkeleton · GooseDivider"

                Rectangle {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    implicitHeight: states.implicitHeight
                    radius: Theme.radiusLg
                    color: Theme.surface
                    border.width: Theme.hairline
                    border.color: Theme.line

                    GridLayout {
                        id: states
                        width: parent.width
                        height: Math.max(implicitHeight, parent.height)
                        columns: gallery.narrow ? 1 : 5
                        columnSpacing: 0
                        rowSpacing: 0

                        GooseEmptyState {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            Layout.preferredWidth: 1
                            compact: true
                            iconName: "notebook-pen"
                            title: "No notes yet"
                            body: "Notes you pin from a chat land here."
                            actionText: "New note"
                            actionIconName: "plus"
                        }
                        GooseDivider {
                            orientation: gallery.narrow ? Qt.Horizontal : Qt.Vertical
                            inset: Theme.s4
                        }
                        Item {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            Layout.preferredWidth: 1
                            implicitHeight: skeletons.implicitHeight + 2 * Theme.s6
                            Accessible.role: Accessible.Grouping
                            Accessible.name: "Loading"

                            ColumnLayout {
                                id: skeletons
                                anchors.centerIn: parent
                                width: Math.min(parent.width - 2 * Theme.s5, GooseMetrics.px(240))
                                spacing: Theme.s5
                                Repeater {
                                    model: [0.92, 0.7, 0.82]
                                    delegate: RowLayout {
                                        id: skeletonRow
                                        required property real modelData
                                        Layout.fillWidth: true
                                        spacing: Theme.s3
                                        GooseSkeleton {
                                            circle: true
                                            Layout.preferredWidth: Theme.controlSm
                                            Layout.preferredHeight: Theme.controlSm
                                        }
                                        ColumnLayout {
                                            readonly property real room: skeletons.width - Theme.controlSm - Theme.s3
                                            Layout.fillWidth: true
                                            spacing: Theme.s2
                                            GooseSkeleton {
                                                Layout.preferredWidth: Math.round(parent.room * skeletonRow.modelData)
                                                Layout.preferredHeight: GooseMetrics.px(10)
                                            }
                                            GooseSkeleton {
                                                Layout.preferredWidth: Math.round(parent.room * skeletonRow.modelData * 0.6)
                                                Layout.preferredHeight: Theme.s2
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        GooseDivider {
                            orientation: gallery.narrow ? Qt.Horizontal : Qt.Vertical
                            inset: Theme.s4
                        }
                        GooseEmptyState {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            Layout.preferredWidth: 1
                            compact: true
                            tone: "danger"
                            iconName: "wifi-off"
                            title: "Can't reach Claude"
                            body: "Check the connection, then try again."
                            actionText: "Try again"
                            actionIconName: "refresh-cw"
                        }
                    }
                }
            }

            Sample {
                Layout.preferredWidth: gallery.span(6)
                title: "Cast"
                parts: "GooseRow · GooseAvatar · GooseCharacterCard · Characters.js"

                // The active character as a settings row: a still portrait leads it.
                GooseRowGroup {
                    Layout.fillWidth: true
                    GooseRow {
                        leading: GooseAvatar {
                            characterId: Characters.DEFAULT_ID
                            size: GooseMetrics.px(40)
                            wellColor: Theme.raised
                        }
                        title: "Speaking as " + Characters.get(Characters.DEFAULT_ID).name
                        subtitle: Characters.get(Characters.DEFAULT_ID).title + " · Playful roleplay · Desktop voice"
                        subtitleLines: 1
                        clickable: true
                    }
                }

                // The cast as portrait cards; narrow, 3 + 2 with the second row centred. The
                // chosen card breathes, a speaking one follows its voice, the rest are still portraits.
                GooseCard {
                    id: castCard
                    Layout.fillWidth: true
                    padding: Theme.s1
                    spacing: 0
                    readonly property int perRow: gallery.narrow ? 3 : 5
                    readonly property real cellWidth: Math.floor((width - 2 * padding) / perRow)
                    readonly property var rows: {
                        const cast = Characters.list()
                        const out = []
                        for (let i = 0; i < cast.length; i += perRow)
                            out.push(cast.slice(i, i + perRow))
                        return out
                    }

                    Repeater {
                        model: castCard.rows
                        delegate: Row {
                            id: castRowItem
                            required property var modelData
                            Layout.alignment: Qt.AlignHCenter
                            Repeater {
                                model: castRowItem.modelData
                                delegate: GooseCharacterCard {
                                    required property var modelData
                                    width: castCard.cellWidth
                                    characterId: modelData.id
                                    avatarSize: GooseMetrics.px(56)
                                    selected: modelData.id === Characters.DEFAULT_ID
                                    animated: selected
                                    speaking: modelData.id === "honk"
                                    level: speaking ? gallery.voiceAt(2.3) : 0
                                }
                            }
                        }
                    }
                }
            }
        }

        Sample {
            Layout.fillWidth: true
            title: "Talk indicator"
            parts: "VoiceOrb · GooseShadow · the three indicator styles"

            Rectangle {
                Layout.fillWidth: true
                implicitHeight: styles.implicitHeight + 2 * Theme.s5
                radius: Theme.radiusLg
                color: Theme.sunken
                border.width: Theme.hairline
                border.color: Theme.line

                GridLayout {
                    id: styles
                    x: Theme.s5
                    y: Theme.s5
                    width: parent.width - 2 * Theme.s5
                    columns: gallery.narrow ? 1 : 3
                    columnSpacing: Theme.s6
                    rowSpacing: Theme.s6

                    StyleCell {
                        name: "Pulse"
                        copy: "The living orb with a status label."
                        TalkIndicator {
                            anchors.centerIn: parent
                            phase: "listening"
                            title: "Listening"
                            detail: "To GoOSe · 0:07"
                            level: gallery.voiceAt(6.1)
                            seed: 433
                        }
                    }
                    StyleCell {
                        name: "Capsule"
                        copy: "A compact pill with a mini orb and a waveform."
                        TalkCapsule {
                            anchors.centerIn: parent
                            phase: "speaking"
                            label: Characters.get("honk").name
                            skin: Characters.skin("honk")
                            level: gallery.voiceAt(1.7)
                            offset: 1.7
                            seed: 131.7
                        }
                    }
                    StyleCell {
                        name: "Bloom"
                        copy: "Just the orb: no text, maximum ambience."
                        TalkBloom {
                            anchors.centerIn: parent
                            phase: "speaking"
                            skin: Characters.skin("lab_ai")
                            level: gallery.voiceAt(4.4)
                            seed: 263.4
                            label: "Speaking, " + Characters.get("lab_ai").name
                        }
                    }
                }
            }
        }
    }
}
