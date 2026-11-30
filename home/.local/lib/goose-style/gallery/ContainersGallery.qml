import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import ".."

// Catalog of the goose-style containers, overlays and feedback, rendered
// statically (previewState, popups opened on load) for design review shots.
// `popups` lists the popups opened for display. Grab the window root to see
// shadows and scrims (they live in the window overlay).
Rectangle {
    id: gallery

    readonly property int pad: Theme.s6
    readonly property int gutter: Theme.s6
    readonly property int columnWidth: Math.floor((width - 2 * pad - gutter) / 2)
    readonly property var popups: [providers, confirm, editMenu, noteMenu, tip, picker, idlePanel]

    implicitWidth: 1200
    implicitHeight: page.implicitHeight + 2 * pad
    color: Theme.bg

    Component.onCompleted: Qt.callLater(() => {
        providers.open()
        confirm.open()
        picker.open()
        idlePanel.open()
        tip.open()
        editMenu.popup(menuFrame, Theme.s6, Theme.space(15))
        noteMenu.popup(noteFrame, Theme.s3, Theme.s3)
        picker.flickable.ScrollBar.vertical.previewState = "hover"
    })

    component Section: ColumnLayout {
        id: section
        property string title
        property string note
        default property alias content: sectionBody.data
        spacing: Theme.s3
        GooseSectionHeader {
            Layout.fillWidth: true
            style: "overline"
            title: section.title
            description: section.note
        }
        ColumnLayout {
            id: sectionBody
            Layout.fillWidth: true
            spacing: Theme.s3
        }
    }

    // A stand-in window region that overlays are demonstrated on.
    component Frame: Rectangle {
        radius: Theme.radiusWindow
        color: Theme.bg
        border.width: Theme.hairline
        border.color: Theme.line
        clip: false
    }

    component Paragraph: Text {
        Layout.fillWidth: true
        textFormat: Text.PlainText
        wrapMode: Text.Wrap
        lineHeight: 1.2
        color: Theme.text
        font.family: Theme.font
        font.pixelSize: Theme.fontLarge
    }

    component ModelRow: GooseRow {
        clickable: true
        chevron: false
    }

    component Caption: Text {
        textFormat: Text.PlainText
        color: Theme.textSubtle
        font.family: Theme.font
        font.pixelSize: Theme.fontCaption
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
            title: "Containers, overlays and feedback"
            description: "Rows, groups, cards, tabs, popups, dialogs, menus and status pieces from goose-style."
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: gallery.gutter

            // ---------------------------------------------------- settings page
            Frame {
                id: settingsFrame
                Layout.preferredWidth: gallery.columnWidth
                Layout.alignment: Qt.AlignTop
                implicitHeight: settingsPage.implicitHeight + 2 * Theme.s6

                ColumnLayout {
                    id: settingsPage
                    x: Theme.s6
                    y: Theme.s6
                    width: parent.width - 2 * Theme.s6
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
                        GooseRow {
                            iconName: "palette"
                            title: "Theme"
                            value: "Ember"
                            clickable: true
                            previewState: "hover"
                        }
                        GooseRow {
                            iconName: "zoom-in"
                            title: "Interface size"
                            subtitle: "Scales text, icons and controls."
                            trailing: GooseSegmented {
                                size: "sm"
                                model: [{id: "90", label: "90%"}, {id: "100", label: "100%"},
                                        {id: "110", label: "110%"}, {id: "125", label: "125%"}]
                                currentId: "100"
                            }
                        }
                        GooseRow {
                            iconName: "image"
                            title: "Backgrounds"
                            subtitle: "Opens the wallpaper picker."
                            external: true
                        }
                    }

                    GooseRowGroup {
                        Layout.fillWidth: true
                        title: "Dock"
                        description: "Choose when the bottom bar takes space. Fullscreen games keep it hidden."
                        GooseRow {
                            title: "Smart hide"
                            subtitle: "Each section slides in at its bottom edge."
                            trailing: GooseSwitch { checked: true; Accessible.name: "Smart hide" }
                        }
                        GooseRow {
                            title: "Show seconds on the clock"
                            trailing: GooseSwitch { checked: false; Accessible.name: "Show seconds" }
                        }
                        GooseRow {
                            title: "Position"
                            trailing: GooseSelect { size: "sm"; model: ["Bottom", "Top"] }
                        }
                        GooseRow {
                            title: "Pinned apps"
                            value: "8 apps"
                            clickable: true
                            previewState: "focus"
                        }
                    }

                    GooseRowGroup {
                        Layout.fillWidth: true
                        title: "Workspaces and motion"
                        GooseRow {
                            iconName: "layers"
                            title: "Workspaces"
                            subtitle: "Name and arrange your workspaces."
                            value: "4"
                            clickable: true
                        }
                        GooseRow {
                            iconName: "zap"
                            title: "Animations"
                            trailing: GooseSelect { size: "sm"; model: ["Subtle", "Reduced", "Off"] }
                        }
                        GooseRow {
                            iconName: "rotate-ccw"
                            title: "Restore saved layout"
                            subtitle: "No layout saved yet."
                            clickable: true
                            enabled: false
                        }
                    }
                }
            }

            // ---------------------------------------------------- right column
            ColumnLayout {
                Layout.preferredWidth: gallery.columnWidth
                Layout.maximumWidth: gallery.columnWidth
                Layout.alignment: Qt.AlignTop
                spacing: Theme.s8

                Section {
                    title: "Cards"
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.s3
                        GooseCard {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            Layout.preferredWidth: 1
                            title: "Storage"
                            subtitle: "212 GB free of 512 GB"
                            trailing: GooseBadge { text: "Healthy"; tone: "success"; dot: true }
                            GooseProgress { Layout.fillWidth: true; value: 0.59 ; tone: "neutral" }
                        }
                        GooseCard {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            Layout.preferredWidth: 1
                            title: "Context"
                            subtitle: "84k of 200k tokens"
                            trailing: GooseRingMeter { value: 0.42; size: Theme.controlMd; centerText: "42" }
                            Caption { text: "Compacts automatically at 90%." }
                        }
                    }
                }

                Section {
                    title: "Tabs"
                    GooseTabs {
                        Layout.fillWidth: true
                        model: ["Character", "Voice", "Indicator", "Corrections"]
                        currentIndex: 0
                        previewState: "hover"
                    }
                    RowLayout {
                        spacing: Theme.s4
                        GooseTabs {
                            style: "pill"
                            fill: false
                            model: [{id: "chat", label: "Chat", iconName: "message-square"},
                                    {id: "goals", label: "Goals", iconName: "target"},
                                    {id: "agents", label: "Agents", iconName: "bot"}]
                            currentIndex: 1
                        }
                        GooseTabs {
                            style: "pill"
                            fill: false
                            model: ["Day", "Week", "Month"]
                            currentIndex: 0
                            previewState: "focus"
                        }
                    }
                }

                Section {
                    title: "Badges and status"
                    Flow {
                        Layout.fillWidth: true
                        spacing: Theme.s2
                        GooseBadge { text: "Draft" }
                        GooseBadge { text: "Current"; tone: "accent" }
                        GooseBadge { text: "Connected"; tone: "success"; dot: true }
                        GooseBadge { text: "Rate limited"; tone: "warning"; iconName: "timer" }
                        GooseBadge { text: "Failed"; tone: "danger"; iconName: "circle-alert" }
                        GooseBadge { text: "Beta"; tone: "info" }
                        GooseBadge { text: "3"; tone: "accent"; size: "sm" }
                        GooseBadge { text: "New"; tone: "info"; size: "sm" }
                    }
                    RowLayout {
                        spacing: Theme.s5
                        Repeater {
                            model: [{tone: "success", label: "Online", pulsing: true, phase: 0.3},
                                    {tone: "accent", label: "Listening", pulsing: true, phase: 0.45},
                                    {tone: "warning", label: "Degraded"},
                                    {tone: "danger", label: "Offline"},
                                    {tone: "neutral", label: "Idle"}]
                            RowLayout {
                                required property var modelData
                                spacing: Theme.s2
                                GooseStatusDot {
                                    tone: parent.modelData.tone
                                    label: parent.modelData.label
                                    pulsing: parent.modelData.pulsing === true
                                    previewPhase: parent.modelData.phase !== undefined ? parent.modelData.phase : -1
                                }
                                Text {
                                    text: parent.modelData.label
                                    color: Theme.textMuted
                                    font.family: Theme.font
                                    font.pixelSize: Theme.fontSmall
                                }
                            }
                        }
                    }
                }

                Section {
                    title: "Progress and meters"
                    GridLayout {
                        Layout.fillWidth: true
                        columns: 2
                        columnSpacing: Theme.s4
                        rowSpacing: Theme.s3
                        Caption { text: "Downloading voice" }
                        GooseProgress { Layout.fillWidth: true; value: 0.35 }
                        Caption { text: "Indexing files" }
                        GooseProgress { Layout.fillWidth: true; indeterminate: true; previewPhase: 0.55 }
                        Caption { text: "Upload complete" }
                        GooseProgress { Layout.fillWidth: true; value: 1; tone: "success" }
                    }
                    RowLayout {
                        spacing: Theme.s5
                        GooseRingMeter { value: 0.18 }
                        GooseRingMeter { value: 0.42; size: Theme.controlLg; centerText: "42" }
                        GooseRingMeter { value: 0.8; size: Theme.controlLg; centerText: "80" }
                        GooseRingMeter { value: 0.96; size: Theme.controlLg; centerText: "96" }
                        RowLayout {
                            spacing: Theme.s2
                            GooseRingMeter { value: 0.63; size: Theme.iconSm; thickness: 2 }
                            Caption { text: "63% context"; color: Theme.textMuted }
                        }
                    }
                }

                Section {
                    title: "Empty and loading"
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.s3
                        GooseCard {
                            Layout.fillWidth: true
                            Layout.preferredWidth: 1
                            Layout.fillHeight: true
                            padding: Theme.s2
                            GooseEmptyState {
                                Layout.fillWidth: true
                                compact: true
                                iconName: "message-square-text"
                                title: "No conversations yet"
                                body: "Ask anything with Super+A."
                                actionText: "New chat"
                                actionIconName: "plus"
                                // Hidden extra actions leave the main one centred.
                                actions: GooseButton { visible: false; text: "Import" }
                            }
                        }
                        GooseCard {
                            Layout.fillWidth: true
                            Layout.preferredWidth: 1
                            Layout.fillHeight: true
                            spacing: Theme.s4
                            Repeater {
                                model: 3
                                RowLayout {
                                    required property int index
                                    Layout.fillWidth: true
                                    spacing: Theme.s3
                                    GooseSkeleton {
                                        circle: true
                                        implicitWidth: Theme.controlMd
                                        implicitHeight: Theme.controlMd
                                    }
                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: Theme.s2
                                        GooseSkeleton {
                                            Layout.preferredWidth: GooseMetrics.px([150, 120, 170][parent.parent.index])
                                            implicitHeight: Theme.s3
                                        }
                                        GooseSkeleton { Layout.fillWidth: true; implicitHeight: Theme.s2 + Theme.space(0.5) }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }


        // -------------------------------------------------------- lists and notices
        RowLayout {
            Layout.fillWidth: true
            spacing: gallery.gutter

            ColumnLayout {
                Layout.preferredWidth: gallery.columnWidth
                Layout.maximumWidth: gallery.columnWidth
                Layout.alignment: Qt.AlignTop
                spacing: Theme.s8

                Section {
                    title: "Lists"
                    note: "current marks the row a detail pane shows (or the keyboard cursor); paths elide in the middle. Group labels start on the rows' content edge; times use GooseStyle's wording."
                    // Group labels (GooseSectionHeader "label", with counts) and the shared time
                    // wording (GooseStyle.duration, GooseStyle.relativeTime, after other words
                    // with midSentence) on a fixed clock.
                    GooseRowGroup {
                        id: groupedList
                        readonly property real clock: new Date(2026, 9, 2, 12, 0).getTime()
                        readonly property real at: clock / 1000
                        Layout.fillWidth: true
                        inset: true
                        GooseSectionHeader { width: parent.width; style: "label"; first: true; title: "Running"; count: 2 }
                        GooseRow {
                            iconName: "folder-code"
                            title: "goose-agent-rebuild"
                            subtitle: "Running for " + GooseStyle.duration(3900)
                            subtitleLines: 1
                            clickable: true
                            chevron: false
                        }
                        GooseRow {
                            iconName: "folder-code"
                            title: "zimzo"
                            subtitle: "Last activity " + GooseStyle.relativeTime(groupedList.at - 20, groupedList.clock,
                                                                                 {ago: true, midSentence: true})
                            subtitleLines: 1
                            clickable: true
                            chevron: false
                        }
                        GooseSectionHeader { width: parent.width; style: "label"; title: "Earlier"; count: 14 }
                        GooseRow {
                            iconName: "message-square"
                            title: "Tidy the Downloads folder"
                            value: GooseStyle.relativeTime(groupedList.at - 300, groupedList.clock)
                            clickable: true
                            chevron: false
                        }
                        GooseRow {
                            iconName: "message-square"
                            title: "Plan the week"
                            value: GooseStyle.relativeTime(groupedList.at - 3 * 3600, groupedList.clock)
                            clickable: true
                            chevron: false
                        }
                        GooseRow {
                            iconName: "message-square"
                            title: "Fix the dock clock"
                            value: GooseStyle.relativeTime(groupedList.at - 9 * 86400, groupedList.clock)
                            clickable: true
                            chevron: false
                        }
                    }
                    GooseRowGroup {
                        Layout.fillWidth: true
                        inset: true
                        GooseRow {
                            title: "Claude"
                            subtitle: "Claude plan sign-in"
                            clickable: true
                            chevron: false
                            current: true
                            trailing: GooseBadge { text: "Current"; tone: "accent" }
                        }
                        GooseRow {
                            title: "OpenAI"
                            subtitle: "Codex sign-in"
                            clickable: true
                            chevron: false
                            previewState: "hover"
                            trailing: GooseBadge { text: "Ready"; tone: "success"; dot: true }
                        }
                        GooseRow {
                            title: "Kimi Code"
                            subtitle: "Protected key in the keyring"
                            clickable: true
                            chevron: false
                        }
                    }
                    GooseRowGroup {
                        Layout.fillWidth: true
                        GooseRow {
                            iconName: "folder-code"
                            title: "goose-desktop"
                            subtitle: "~/src/goose-desktop/home/.local/lib/goose-style/icons-source/lucide/icons/folder-code.svg"
                            subtitleElide: Text.ElideMiddle
                            clickable: true
                        }
                        GooseRow {
                            iconName: "folder-code"
                            title: "goose-agent-rebuild"
                            subtitle: "~/goose-agent-rebuild/validation/previews/uishot/agent-character-sponge.png · Python"
                            subtitleLines: 1
                            clickable: true
                        }
                    }
                    GooseRowGroup {
                        Layout.fillWidth: true
                        // A hidden trailing control leaves no gap: both values end on one edge.
                        GooseRow {
                            iconName: "sun"
                            title: "Brightness"
                            value: "64%"
                            trailing: GooseSwitch { visible: false; Accessible.name: "Automatic brightness" }
                        }
                        GooseRow {
                            iconName: "volume-2"
                            title: "Volume"
                            value: "40%"
                        }
                    }
                }
            }

            ColumnLayout {
                Layout.preferredWidth: gallery.columnWidth
                Layout.maximumWidth: gallery.columnWidth
                Layout.alignment: Qt.AlignTop
                spacing: Theme.s8

                Section {
                    title: "Notices"
                    note: "The icon carries the tone; text stays in text tokens. Trailing actions centre on the text, the icon on its first line. Dismiss: an x after another action, a subtle Dismiss alone."
                    GooseNotice {
                        tone: "danger"
                        heading: "Can't load your agenda"
                        text: "The calendar service didn't answer. GoOSe tries again in a minute."
                        actionText: "Try again"
                        actionIconName: "refresh-cw"
                    }
                    GooseNotice {
                        tone: "warning"
                        iconName: "wifi-off"
                        text: "Disconnected. Your draft is kept."
                        actionText: "Reconnect"
                    }
                    // Two lines beside two actions: the actions centre on the text. Dismiss
                    // after another action is a ghost x; on its own, a subtle Dismiss.
                    GooseNotice {
                        tone: "danger"
                        text: "Couldn't save your note: the disk is full. Free some space, then try again."
                        actionText: "Try again"
                        actionIconName: "refresh-cw"
                        actions: GooseIconButton { size: "sm"; iconName: "x"; hint: "Dismiss" }
                    }
                    GooseNotice {
                        tone: "info"
                        text: "Nothing to read aloud: select some text first."
                        actions: GooseButton { size: "sm"; variant: "subtle"; text: "Dismiss" }
                    }
                    GooseNotice {
                        busy: true
                        text: "Indexing your projects. Search fills in as it goes."
                    }
                    GooseNotice {
                        tone: "success"
                        text: "Saved. The new voice speaks the next reply."
                    }
                    GooseNotice {
                        tone: "info"
                        text: "Goals are unavailable in this native session. Your conversation is kept."
                    }
                    GooseNotice {
                        style: "inline"
                        iconName: "timer"
                        text: "You can switch models when this turn finishes."
                    }
                    GooseNotice {
                        style: "inline"
                        tone: "danger"
                        text: "Couldn't load OpenAI's model list."
                        actionText: "Try again"
                        actionIconName: "refresh-cw"
                    }
                    GooseNotice {
                        style: "inline"
                        size: "sm"
                        tone: "danger"
                        text: "Delivery error: the chat closed before the reply arrived."
                    }
                    // A group's own failure sits in its notice slot, between its header and its rows.
                    GooseRowGroup {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.s3
                        title: "Sound"
                        description: "Choosing a device makes it the default."
                        headerTrailing: GooseIconButton { size: "sm"; iconName: "refresh-cw"; hint: "Refresh devices" }
                        notice: GooseNotice {
                            tone: "danger"
                            heading: "Can't read your sound devices"
                            text: "The audio service didn't answer."
                            actionText: "Try again"
                            actionIconName: "refresh-cw"
                        }
                        GooseRow {
                            iconName: "sliders-horizontal"
                            title: "Per-app volume"
                            subtitle: "Every app and device, in the mixer."
                            external: true
                        }
                        GooseRow {
                            iconName: "refresh-cw"
                            title: "Sound stuck?"
                            subtitle: "Restarts PipeWire and WirePlumber."
                            trailing: GooseButton { size: "sm"; text: "Restart" }
                        }
                    }
                }
            }
        }

        // -------------------------------------------------------- data tables and live graphs
        Section {
            id: dataSection
            Layout.fillWidth: true
            title: "Data tables and live graphs"
            note: "Dense 36px rows exist only in data tables: a sticky sortable header, right-aligned tabular numbers, "
                  + "neutral heat tints (the share of the machine, in steps; an idle machine shows none), the status in words and "
                  + "the keyboard cursor as the current row. Graphs ink one live series per graph in Ember; "
                  + "everything else is neutral, and a mark never carries a status colour."

            // Deterministic sample histories (oldest first), so the renders are stable.
            readonly property var cpu: Array.from({length: 60}, (_, i) => 18 + 12 * Math.sin(i / 4.5) + (i % 9) * 1.6 + (i > 44 ? (i - 44) * 1.4 : 0))
            readonly property var memory: Array.from({length: 60}, (_, i) => 42 + i * 0.12 + 2 * Math.sin(i / 7))
            readonly property var reads: Array.from({length: 60}, (_, i) => i % 13 < 4 ? (6 + i % 5) * 1048576 : 180000 * (1 + i % 4))
            readonly property var writes: Array.from({length: 60}, (_, i) => i % 17 < 6 ? (2 + i % 4) * 1048576 : 90000 * (1 + i % 3))
            // An idle link: a few KB/s of noise, the case a sparkline's minCeiling keeps flat.
            readonly property var idleNoise: Array.from({length: 60}, (_, i) => 1200 + 900 * Math.sin(i / 3) + (i % 7) * 400)
            readonly property real memTotal: 16 * 1073741824
            // Below about 700px the status column becomes a badge after the name and disk goes first.
            readonly property bool tableWide: tableFrame.width >= GooseMetrics.px(700)
            readonly property bool sideBySide: gallery.width >= GooseMetrics.px(1000)
            readonly property real statusWidth: tableWide ? GooseMetrics.px(128) : 0
            readonly property real cpuWidth: GooseMetrics.px(72)
            readonly property real memWidth: GooseMetrics.px(88)
            readonly property real diskWidth: GooseMetrics.px(88)
            readonly property var columns: tableWide
                ? [{id: "name", label: "Name"},
                   {id: "status", label: "Status", width: statusWidth},
                   {id: "cpu", label: "CPU", width: cpuWidth, align: "right"},
                   {id: "mem", label: "Memory", width: memWidth, align: "right"},
                   {id: "disk", label: "Disk", width: diskWidth, align: "right"}]
                : [{id: "name", label: "Name"},
                   {id: "cpu", label: "CPU", width: cpuWidth, align: "right"},
                   {id: "mem", label: "Memory", width: memWidth, align: "right"}]

            // A demo row: figures in, the same cells as the header's columns out.
            component DemoRow: GooseTableRow {
                property real cpuValue: 0
                property real memBytes: 0
                property real diskRate: -1          // below 0: no value
                // Heat is the absolute share of the machine: CPU of 100%, memory of the total.
                readonly property real cpuHeat: cpuValue / 100
                readonly property real memHeat: memBytes / dataSection.memTotal
                Layout.fillWidth: true
                reserveDisclosure: true
                statusWidth: dataSection.statusWidth
                cells: {
                    const base = [{text: GooseStyle.percent(cpuValue), width: dataSection.cpuWidth, heat: cpuHeat, muted: cpuValue < 0.05},
                                  {text: GooseStyle.bytes(memBytes), width: dataSection.memWidth, heat: memHeat}]
                    return dataSection.tableWide
                        ? base.concat([{text: GooseStyle.rate(diskRate), width: dataSection.diskWidth, muted: diskRate === 0}])
                        : base
                }
            }

            GridLayout {
                Layout.fillWidth: true
                columns: dataSection.sideBySide ? 2 : 1
                columnSpacing: gallery.gutter
                rowSpacing: Theme.s4

                // ---- the table, on the canvas like the app's (no card)
                Frame {
                    id: tableFrame
                    Layout.fillWidth: true
                    Layout.preferredWidth: 1
                    Layout.alignment: Qt.AlignTop
                    implicitHeight: tableColumn.implicitHeight + 2 * Theme.s3

                    ColumnLayout {
                        id: tableColumn
                        x: Theme.s3
                        y: Theme.s3
                        width: parent.width - 2 * Theme.s3
                        spacing: 0

                        GooseTableHeader {
                            Layout.fillWidth: true
                            columns: dataSection.columns
                            sortColumn: "cpu"
                            sortDescending: true
                        }
                        GooseSectionHeader { Layout.fillWidth: true; style: "label"; first: true; title: "Agents"; count: 1; countInline: true }
                        DemoRow {
                            iconName: "brain"
                            title: "Claude Code"
                            subtitle: "goose-desktop · xhr1s-b5"
                            current: true
                            cpuValue: 12.4
                            memBytes: 1.4 * 1073741824
                            diskRate: 4.1 * 1048576
                            statusText: "Working"
                            status: GooseBadge { text: "Working"; tone: "accent"; dot: true; size: "sm" }
                        }
                        GooseSectionHeader { Layout.fillWidth: true; style: "label"; title: "Apps"; count: 4; countInline: true }
                        DemoRow {
                            iconName: "globe"
                            title: "Firefox"
                            subtitle: "3 windows"
                            expandable: true
                            expanded: true
                            cpuValue: 54
                            memBytes: 9 * 1073741824
                            diskRate: 180000
                            statusText: "Needs you"
                            status: GooseBadge { text: "Needs you"; tone: "warning"; iconName: "user-round"; size: "sm" }
                        }
                        DemoRow {
                            indent: 1
                            iconName: "layers"
                            title: "Renderer"
                            subtitle: "Plan the week · Notes"
                            cpuValue: 31
                            memBytes: 5.1 * 1073741824
                            diskRate: 120000
                        }
                        DemoRow {
                            indent: 1
                            iconName: "layers"
                            title: "GPU process"
                            cpuValue: 0.4
                            memBytes: 310 * 1048576
                        }
                        DemoRow {
                            iconName: "terminal"
                            title: "Foot"
                            subtitle: "~/src/goose-desktop"
                            previewState: "hover"
                            cpuValue: 0
                            memBytes: 48 * 1048576
                            diskRate: 0
                            statusText: "Idle"
                            status: GooseBadge { text: "Idle"; size: "sm" }
                        }
                        DemoRow {
                            iconName: "steam"
                            title: "Steam"
                            subtitle: "Library"
                            dimmed: true
                            cpuValue: 1.9
                            memBytes: 900 * 1048576
                            diskRate: 0
                            statusText: "Ending"
                            status: RowLayout {
                                spacing: Theme.s2
                                GooseSpinner { size: Theme.iconXs; running: false }
                                Text {
                                    text: "Ending"
                                    textFormat: Text.PlainText
                                    color: Theme.textMuted
                                    font.family: Theme.font
                                    font.pixelSize: Theme.fontSmall
                                }
                            }
                        }
                        // A row that closed but stays in place until the pointer leaves: inert, the status at full strength.
                        DemoRow {
                            iconName: "notebook-pen"
                            title: "Notes"
                            inert: true
                            cpuValue: -1
                            memBytes: -1
                            statusText: "Closed"
                            status: GooseBadge { text: "Closed"; iconName: "x"; size: "sm" }
                        }
                        DemoRow {
                            iconName: "music"
                            title: "Spotify"
                            previewState: "focus"
                            cpuValue: 0.7
                            memBytes: 420 * 1048576
                            diskRate: 35000
                        }
                        GooseSectionHeader {
                            Layout.fillWidth: true; style: "label"; title: "System"; count: 12; countInline: true
                            clickable: true; expanded: false; previewState: "hover"
                        }
                    }
                }

                // ---- graphs, sparklines and the sidebar entries that carry them
                ColumnLayout {
                    Layout.fillWidth: !dataSection.sideBySide
                    Layout.preferredWidth: dataSection.sideBySide ? GooseMetrics.px(420) : -1
                    Layout.maximumWidth: dataSection.sideBySide ? GooseMetrics.px(420) : Number.POSITIVE_INFINITY
                    Layout.alignment: Qt.AlignTop
                    spacing: Theme.s4

                    GooseCard {
                        Layout.fillWidth: true
                        level: 0
                        title: "CPU"
                        subtitle: "Utilization, last minute"
                        GooseHistoryGraph {
                            Layout.fillWidth: true
                            Layout.preferredHeight: GooseMetrics.px(140)
                            label: "CPU utilization"
                            maxValue: 100
                            formatValue: v => GooseStyle.percent(v)
                            series: [{values: dataSection.cpu, label: "CPU", tone: "accent"}]
                        }
                    }
                    GooseCard {
                        Layout.fillWidth: true
                        level: 0
                        title: "Disk"
                        subtitle: "Read in Ember, write dashed"
                        // Two series: two hero values side by side, each led by its own key.
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.s6
                            Repeater {
                                model: [{key: "accent", dashed: false, value: 4.1 * 1048576, name: "Read"},
                                        {key: "neutral", dashed: true, value: 1.8 * 1048576, name: "Write"}]
                                delegate: ColumnLayout {
                                    id: hero
                                    required property var modelData
                                    spacing: 0
                                    RowLayout {
                                        spacing: Theme.s2
                                        GooseChartKey { tone: hero.modelData.key; dashed: hero.modelData.dashed }
                                        Text {
                                            text: GooseStyle.rate(hero.modelData.value)
                                            textFormat: Text.PlainText
                                            color: Theme.text
                                            font.family: Theme.font
                                            font.pixelSize: Theme.fontDisplay
                                            font.weight: Theme.weightSemibold
                                            font.features: { "tnum": 1 }
                                        }
                                    }
                                    Text {
                                        text: hero.modelData.name
                                        textFormat: Text.PlainText
                                        color: Theme.textMuted
                                        font.family: Theme.font
                                        font.pixelSize: Theme.fontSmall
                                    }
                                }
                            }
                        }
                        GooseHistoryGraph {
                            Layout.fillWidth: true
                            Layout.preferredHeight: GooseMetrics.px(140)
                            label: "Disk throughput"
                            binaryScale: true
                            formatValue: v => GooseStyle.rate(v)
                            series: [{values: dataSection.reads, label: "Read", tone: "accent"},
                                     {values: dataSection.writes, label: "Write", tone: "neutral"}]
                        }
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.s4
                        GooseSparkline { values: dataSection.cpu; label: "CPU, neutral" }
                        GooseSparkline { values: dataSection.cpu; tone: "accent"; label: "CPU, accent" }
                        GooseSparkline { values: dataSection.memory; maxValue: 0; fill: false; label: "Memory, scaled to the data, no area" }
                        Caption { Layout.fillWidth: true; text: "neutral · accent · auto scale"; elide: Text.ElideRight }
                    }
                    // minCeiling: idle noise beside "Idle" stays a flat line; real traffic still scales.
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.s4
                        GooseSparkline { values: dataSection.idleNoise; maxValue: 0; label: "Idle link, scaled to the noise" }
                        GooseSparkline { values: dataSection.idleNoise; maxValue: 0; minCeiling: 1048576; label: "Idle link, minCeiling 1 MB/s" }
                        GooseSparkline { values: dataSection.reads; maxValue: 0; minCeiling: 1048576; tone: "accent"; label: "Disk reads, minCeiling 1 MB/s" }
                        Caption { Layout.fillWidth: true; text: "no floor · minCeiling · busy"; elide: Text.ElideRight }
                    }
                    // minSamples: a young line shows only its baseline, and grows in once it has a shape.
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.s4
                        GooseSparkline { values: []; capacity: 10; label: "No samples yet, the baseline only" }
                        GooseSparkline { values: [40, 70, 55]; capacity: 10; tone: "accent"; label: "Three samples, the baseline only" }
                        GooseSparkline { values: [40, 70, 55, 62, 48]; capacity: 10; tone: "accent"; label: "Five samples, the line draws" }
                        Caption { Layout.fillWidth: true; text: "none · 3 · 5 samples of 10"; elide: Text.ElideRight }
                    }
                    // Legend keys: the graph's own marks.
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.s5
                        GooseChartKey { tone: "accent"; label: "Download" }
                        GooseChartKey { tone: "neutral"; dashed: true; label: "Upload" }
                        GooseChartKey { tone: "neutral"; label: "Memory" }
                        Item { Layout.fillWidth: true }
                    }
                    // A sidebar fragment: nav items with a reading and a trailing sparkline.
                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: navColumn.implicitHeight + 2 * Theme.s3
                        radius: Theme.radiusLg
                        color: Theme.surface
                        Column {
                            id: navColumn
                            x: Theme.s3
                            y: Theme.s3
                            width: parent.width - 2 * Theme.s3
                            spacing: Theme.space(0.5)
                            GooseNavItem {
                                width: parent.width
                                iconName: "cpu"
                                text: "CPU"
                                subtitle: GooseStyle.percent(12) + " · " + GooseStyle.frequency(2100)
                                selected: true
                                trailing: GooseSparkline { values: dataSection.cpu; tone: "accent"; label: "CPU, last minute" }
                            }
                            GooseNavItem {
                                width: parent.width
                                iconName: "memory-stick"
                                text: "Memory"
                                subtitle: GooseStyle.bytes(9.6 * 1073741824) + " of " + GooseStyle.bytes(64 * 1073741824)
                                trailing: GooseSparkline { values: dataSection.memory; label: "Memory, last minute" }
                            }
                            GooseNavItem {
                                width: parent.width
                                iconName: "hard-drive"
                                text: "Disk"
                                subtitle: GooseStyle.rate(1.2 * 1048576)
                                previewState: "hover"
                                trailing: GooseSparkline { values: dataSection.reads; maxValue: 0; minCeiling: 1048576; label: "Disk reads, last minute" }
                            }
                            GooseNavItem {
                                width: parent.width
                                iconName: "network"
                                text: "Network"
                                subtitle: "Idle"
                            }
                        }
                    }
                }
            }

            // ---- a table with a control column (Startup, Services): a switch, a lock with its reason, "On demand",
            // Repair, the row menu. Routine states are plain muted words; a badge marks an exception only
            // (Failed, Broken, Restarting). Idle cost steps in weight, never in a block.
            Frame {
                id: switchFrame
                Layout.fillWidth: true
                implicitHeight: switchColumn.implicitHeight + 2 * Theme.s3
                readonly property real trailingWidth: GooseMetrics.px(136)
                // Narrow tables drop the figures first (Avg CPU, then Idle cost, which only this page has,
                // last), then the Status column: its exceptions stay as a badge after the name.
                readonly property bool showCpu: width >= GooseMetrics.px(600)
                readonly property bool showCost: width >= GooseMetrics.px(480)
                readonly property bool showStatusColumn: width >= GooseMetrics.px(420)
                readonly property real statusColumnWidth: showStatusColumn ? GooseMetrics.px(120) : 0
                readonly property var switchColumns: {
                    const list = [{id: "name", label: "Name"}]
                    if (showStatusColumn)
                        list.push({id: "status", label: "Status", width: statusColumnWidth})
                    if (showCpu)
                        list.push({id: "cpu", label: "Avg CPU", width: GooseMetrics.px(72), align: "right"})
                    if (showCost)
                        list.push({id: "cost", label: "Idle cost", width: GooseMetrics.px(92), align: "right"})
                    list.push({id: "enabled", label: "At login", width: trailingWidth, align: "left", sortable: false})
                    return list
                }
                component SwitchRow: GooseTableRow {
                    property string statusLabel: "Running"
                    property string badgeKind: ""           // "" (plain words) | "failed" | "broken" | "restarting"
                    property string cpuText: "0%"
                    property real cpuHeat: 0
                    property string costText: "Low"         // Low, Medium, High
                    property bool lockedRow: false
                    property bool onDemand: false
                    property bool on: true
                    property bool repair: false
                    property bool menuButton: false
                    Layout.fillWidth: true
                    statusWidth: switchFrame.statusColumnWidth
                    statusText: statusLabel
                    trailingWidth: switchFrame.trailingWidth
                    cells: {
                        const list = []
                        if (switchFrame.showCpu)
                            list.push({text: cpuText, width: GooseMetrics.px(72), heat: cpuHeat, muted: cpuHeat < 0.01})
                        if (switchFrame.showCost)
                            list.push({text: costText, width: GooseMetrics.px(92), muted: costText === "Low", strong: costText === "High"})
                        return list
                    }
                    status: [
                        Text {
                            visible: badgeKind === "" && statusLabel.length > 0 && switchFrame.showStatusColumn
                            text: statusLabel
                            textFormat: Text.PlainText
                            color: Theme.textMuted
                            font.family: Theme.font
                            font.pixelSize: Theme.fontSmall
                        },
                        GooseBadge {
                            visible: badgeKind !== ""
                            text: statusLabel; size: "sm"
                            tone: badgeKind === "failed" ? "danger" : "warning"
                            iconName: badgeKind === "failed" ? "circle-alert" : badgeKind === "broken" ? "triangle-alert" : "refresh-cw"
                        }
                    ]
                    // The control, a filler, then the row menu: the control and the menu never overlap.
                    trailing: [
                        GooseSwitch {
                            visible: !lockedRow && !repair && !onDemand
                            focusPolicy: Qt.NoFocus
                            checked: on
                            Accessible.name: "Start " + title + " at login"
                        },
                        GooseButton {
                            visible: repair
                            size: "sm"; text: "Repair"; focusPolicy: Qt.NoFocus
                        },
                        GooseIcon {
                            visible: lockedRow
                            name: "lock-keyhole"; size: Theme.iconSm; stroke: Theme.iconStroke; color: Theme.textSubtle
                            Accessible.name: "Needed for sound"
                        },
                        Text {
                            visible: onDemand
                            text: "On demand"
                            textFormat: Text.PlainText
                            color: Theme.textSubtle
                            font.family: Theme.font
                            font.pixelSize: Theme.fontSmall
                        },
                        Item { Layout.fillWidth: true },
                        GooseIconButton {
                            visible: menuButton
                            size: "sm"; iconName: "ellipsis"; hint: "More actions"; focusPolicy: Qt.NoFocus
                        }
                    ]
                }
                ColumnLayout {
                    id: switchColumn
                    x: Theme.s3
                    y: Theme.s3
                    width: parent.width - 2 * Theme.s3
                    spacing: 0
                    GooseTableHeader { Layout.fillWidth: true; columns: switchFrame.switchColumns; sortColumn: "name" }
                    GooseSectionHeader { Layout.fillWidth: true; style: "label"; first: true; title: "Background services"; count: 8; countInline: true }
                    SwitchRow { iconName: "notebook-pen"; title: "Notes"; subtitle: "goose-notes"; cpuText: "0.3%"; costText: "Low"; menuButton: true; current: true }
                    SwitchRow { iconName: "message-square"; title: "GoOSe agent"; subtitle: "goose-agent"; cpuText: "0.9%"; cpuHeat: 0.009; costText: "High"; previewState: "hover"; menuButton: true }
                    SwitchRow { iconName: "clipboard"; title: "Clipboard history"; statusLabel: "Stopped"; cpuText: ""; costText: ""; on: false }
                    SwitchRow { iconName: "volume-2"; title: "Sound"; subtitle: "wireplumber"; lockedRow: true; cpuText: "0%"; costText: "Medium" }
                    SwitchRow { iconName: "lock-keyhole"; title: "Saved passwords"; subtitle: "gnome-keyring.socket"; statusLabel: "Listening"; onDemand: true; cpuText: ""; costText: ""; menuButton: true }
                    SwitchRow { iconName: "bitwarden"; title: "Bitwarden"; subtitle: "Its program is missing"; statusLabel: "Broken"; badgeKind: "broken"; cpuText: ""; costText: ""; repair: true; menuButton: true }
                    SwitchRow { iconName: "hard-drive-download"; title: "Backup"; subtitle: "xhr1s-backup"; statusLabel: "Failed"; badgeKind: "failed"; cpuText: ""; costText: ""; menuButton: true }
                    SwitchRow { iconName: "box"; title: "Dock"; subtitle: "xhr1s-dock"; statusLabel: "Restarting"; badgeKind: "restarting"; cpuText: ""; costText: ""; menuButton: true }
                }
            }

            // ---- section labels and a menu note
            GridLayout {
                Layout.fillWidth: true
                columns: dataSection.sideBySide ? 2 : 1
                columnSpacing: gallery.gutter
                rowSpacing: Theme.s4
                Frame {
                    Layout.fillWidth: true
                    Layout.preferredWidth: 1
                    Layout.alignment: Qt.AlignTop
                    implicitHeight: labelColumn.implicitHeight + 2 * Theme.s3
                    ColumnLayout {
                        id: labelColumn
                        x: Theme.s3
                        y: Theme.s3
                        width: parent.width - 2 * Theme.s3
                        spacing: 0
                        Caption { Layout.fillWidth: true; elide: Text.ElideRight; text: "Trailing count (the default), and the count after the title" }
                        GooseSectionHeader { Layout.fillWidth: true; style: "label"; title: "Running"; count: 2 }
                        GooseSectionHeader { Layout.fillWidth: true; style: "label"; title: "Agents"; count: 3; countInline: true }
                        Caption { Layout.fillWidth: true; elide: Text.ElideRight; Layout.topMargin: Theme.s2; text: "Clickable: expanded, collapsed, hover, pressed, the keyboard cursor" }
                        GooseSectionHeader { Layout.fillWidth: true; style: "label"; title: "System"; count: 12; countInline: true; clickable: true; expanded: true }
                        GooseSectionHeader { Layout.fillWidth: true; style: "label"; title: "System"; count: 12; countInline: true; clickable: true; previewState: "hover" }
                        GooseSectionHeader { Layout.fillWidth: true; style: "label"; title: "System"; count: 12; countInline: true; clickable: true; previewState: "pressed" }
                        GooseSectionHeader { Layout.fillWidth: true; style: "label"; title: "System"; count: 12; countInline: true; clickable: true; current: true }
                    }
                }
                Frame {
                    id: noteFrame
                    Layout.fillWidth: true
                    Layout.preferredWidth: 1
                    Layout.alignment: Qt.AlignTop
                    implicitHeight: GooseMetrics.px(236)
                    // The reason an action is unavailable, first, readable, then the actions.
                    GooseMenu {
                        id: noteMenu
                        closePolicy: Popup.NoAutoClose
                        GooseMenuItem { note: true; iconName: "shield"; text: "This is Task Manager. Close it with Ctrl+W." }
                        GooseMenuSeparator {}
                        GooseMenuItem { text: "End task"; iconName: "circle-x"; shortcutText: "Del"; enabled: false }
                        GooseMenuItem { text: "Force quit"; iconName: "zap"; shortcutText: "Shift+Del"; enabled: false }
                        GooseMenuSeparator {}
                        GooseMenuItem { text: "Copy name"; iconName: "copy" }
                    }
                }
            }

            // ---- toasts: a transient message at the bottom centre of its window
            GridLayout {
                Layout.fillWidth: true
                columns: dataSection.sideBySide ? 2 : 1
                columnSpacing: gallery.gutter
                rowSpacing: Theme.s4
                Frame {
                    Layout.fillWidth: true
                    Layout.preferredWidth: 1
                    implicitHeight: GooseMetrics.px(104)
                    GooseToast {
                        id: successToast
                        duration: 0
                        anchors.bottomMargin: Theme.s4
                    }
                }
                Frame {
                    Layout.fillWidth: true
                    Layout.preferredWidth: 1
                    implicitHeight: GooseMetrics.px(104)
                    GooseToast {
                        id: dangerToast
                        duration: 0
                        anchors.bottomMargin: Theme.s4
                    }
                }
                Component.onCompleted: Qt.callLater(() => {
                    successToast.show("Ended Firefox", "success")
                    dangerToast.show("Couldn't end Steam: It's protected", "danger")
                })
            }
        }

        // -------------------------------------------------------- overlays
        Section {
            title: "Overlays"
            note: "Popups cover their region on Theme.overlay with a hairline and a soft shadow; they stay inside the window."

            RowLayout {
                Layout.fillWidth: true
                spacing: gallery.gutter

                Frame {
                    id: agentFrame
                    Layout.preferredWidth: gallery.columnWidth
                    implicitHeight: Theme.space(124)

                    RowLayout {
                        id: agentHeader
                        x: Theme.s4
                        width: parent.width - Theme.s4 - Theme.s2
                        height: GooseMetrics.px(48)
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
                        GooseIconButton { iconName: "ellipsis"; hint: "More"; size: "sm" }
                    }
                    ColumnLayout {
                        x: Theme.s4
                        y: agentHeader.height + Theme.s3
                        width: parent.width - 2 * Theme.s4
                        spacing: Theme.s3
                        Paragraph {
                            text: "Done. I moved 214 files into Documents, Images, Archives and Installers, "
                                  + "and deleted 9 installers older than 30 days."
                        }
                        Paragraph {
                            text: "Nothing outside Downloads was touched. A list of what moved is in "
                                  + "~/Downloads/.goose-sort.log."
                            color: Theme.textMuted
                        }
                        Paragraph { text: "Want me to do the same for Desktop?" }
                    }
                    // The chat column between header and composer (inside the window's hairline):
                    // a large panel covers all of it, so no transcript peeks around the sheet.
                    Item {
                        id: agentColumn
                        x: Theme.hairline
                        y: agentHeader.height
                        width: parent.width - 2 * Theme.hairline
                        height: agentComposer.y - y
                    }
                    Rectangle {
                        id: agentComposer
                        x: Theme.s3
                        width: parent.width - 2 * Theme.s3
                        height: Theme.space(16)
                        y: parent.height - height - Theme.s3
                        radius: Theme.radiusLg
                        color: Theme.surface
                        border.width: Theme.hairline
                        border.color: Theme.line
                        Text {
                            x: Theme.s4
                            anchors.verticalCenter: parent.verticalCenter
                            text: "Ask GoOSe…"
                            color: Theme.textSubtle
                            font.family: Theme.font
                            font.pixelSize: Theme.fontLarge
                        }
                    }

                    GoosePopup {
                        id: providers
                        anchorItem: agentColumn
                        placement: "fill"
                        closePolicy: Popup.NoAutoClose
                        iconName: "plug"
                        title: "Providers"
                        subtitle: "Where GoOSe sends your requests."
                        headerActions: GooseIconButton { iconName: "refresh-cw"; hint: "Refresh"; size: "sm" }

                        GooseRowGroup {
                            Layout.fillWidth: true
                            level: 1
                            GooseRow {
                                title: "Claude"
                                subtitle: "Claude plan sign-in"
                                trailing: GooseBadge { text: "Current"; tone: "accent" }
                            }
                            GooseRow {
                                title: "OpenAI"
                                subtitle: "Codex sign-in"
                                trailing: GooseBadge { text: "Ready"; tone: "success"; dot: true }
                                clickable: true
                                previewState: "hover"
                            }
                            GooseRow {
                                title: "Kimi Code"
                                subtitle: "Protected key in the keyring"
                                clickable: true
                            }
                            GooseRow {
                                title: "Z.ai"
                                subtitle: "Turned off"
                                trailing: GooseSwitch { checked: false; Accessible.name: "Z.ai" }
                            }
                        }
                        Caption {
                            Layout.fillWidth: true
                            wrapMode: Text.Wrap
                            text: "Keys stay in the GNOME keyring; GoOSe never stores them in plain text."
                        }

                        footerLeading: GooseButton { text: "Add provider"; iconName: "plus"; variant: "ghost" }
                        footer: GooseButton { text: "Done"; variant: "primary" }
                    }
                }

                Frame {
                    id: dialogFrame
                    Layout.preferredWidth: gallery.columnWidth
                    implicitHeight: agentFrame.implicitHeight

                    ColumnLayout {
                        x: Theme.s4
                        y: Theme.s4
                        width: parent.width - 2 * Theme.s4
                        spacing: Theme.s3
                        Paragraph { text: "Tidy the Downloads folder" ; font.weight: Theme.weightSemibold }
                        Paragraph { text: "Sort it by type and delete installers older than a month."; color: Theme.textMuted }
                    }
                    // Local stand-in for the modal scrim (a real modal dims the whole window).
                    Rectangle {
                        anchors.fill: parent
                        radius: parent.radius
                        color: Theme.scrim
                    }

                    GooseDialog {
                        id: confirm
                        anchorItem: dialogFrame
                        modal: false
                        elevation: 3
                        closePolicy: Popup.NoAutoClose
                        title: "Delete this conversation?"
                        text: "It disappears from History on this device. Files GoOSe created stay where they are."
                        acceptText: "Delete"
                        tone: "destructive"
                    }
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: gallery.gutter

                Frame {
                    id: menuFrame
                    Layout.preferredWidth: gallery.columnWidth
                    implicitHeight: Theme.space(104)

                    ColumnLayout {
                        x: Theme.s4
                        y: Theme.s4
                        width: parent.width - 2 * Theme.s4
                        spacing: Theme.s3
                        RowLayout {
                            Layout.fillWidth: true
                            Paragraph { text: "Edit menu and tooltip"; color: Theme.textMuted; font.pixelSize: Theme.fontSmall }
                            GooseIconButton {
                                id: tipAnchor
                                iconName: "copy"
                                hint: ""
                                size: "sm"
                                previewState: "hover"
                                GooseToolTip {
                                    id: tip
                                    popupType: Popup.Item
                                    delay: 0
                                    text: "Copy reply"
                                }
                            }
                        }
                        Paragraph { text: "Rename the selected files to their creation date, then move them into the archive." }
                    }

                    GooseMenu {
                        id: editMenu
                        closePolicy: Popup.NoAutoClose
                        GooseMenuItem { text: "Undo"; iconName: "undo-2"; shortcutText: "Ctrl+Z" }
                        GooseMenuItem { text: "Redo"; iconName: "redo-2"; shortcutText: "Ctrl+Shift+Z"; enabled: false }
                        GooseMenuSeparator {}
                        GooseMenuItem { text: "Cut"; iconName: "scissors"; shortcutText: "Ctrl+X" }
                        GooseMenuItem { text: "Copy"; iconName: "copy"; shortcutText: "Ctrl+C"; previewState: "hover" }
                        GooseMenuItem { text: "Paste"; iconName: "clipboard-paste"; shortcutText: "Ctrl+V" }
                        GooseMenuItem { text: "Delete"; iconName: "trash" }
                        GooseMenuSeparator {}
                        GooseMenuItem { text: "Select all"; iconName: "list-checks"; shortcutText: "Ctrl+A" }
                    }
                }

                Frame {
                    id: pickerFrame
                    Layout.preferredWidth: gallery.columnWidth
                    implicitHeight: menuFrame.implicitHeight

                    Rectangle {
                        id: composer
                        x: Theme.s3
                        width: parent.width - 2 * Theme.s3
                        height: Theme.space(22)
                        y: parent.height - height - Theme.s3
                        radius: Theme.radiusLg
                        color: Theme.surface
                        border.width: Theme.hairline
                        border.color: Theme.line
                        Text {
                            x: Theme.s4
                            y: Theme.s3
                            text: "Ask GoOSe…"
                            color: Theme.textSubtle
                            font.family: Theme.font
                            font.pixelSize: Theme.fontLarge
                        }
                        // The composer's model trigger: held down while its picker is open.
                        GooseButton {
                            id: modelButton
                            x: Theme.s2
                            y: parent.height - height - Theme.s2
                            size: "sm"
                            variant: "ghost"
                            text: "Claude Opus 5.5"
                            trailingIconName: "chevrons-up-down"
                            down: picker.visible
                        }
                    }

                    GoosePopup {
                        id: picker
                        anchorItem: composer
                        placement: "above"
                        preferredWidth: GooseMetrics.px(300)
                        maxHeight: GooseMetrics.px(280)
                        compact: true
                        showClose: false
                        closePolicy: Popup.NoAutoClose
                        title: "Model"
                        bodyPadding: 0
                        toolbar: GooseSearchField { Layout.fillWidth: true; size: "sm"; placeholder: "Search models" }

                        GooseRowGroup {
                            Layout.fillWidth: true
                            inset: true
                            hairline: false
                            fill: Theme.clear
                            ModelRow { title: "Claude Opus 5.5"; subtitle: "Most capable"; selected: true }
                            ModelRow { title: "Claude Sonnet 5.5"; subtitle: "Fast and capable"; previewState: "hover" }
                            ModelRow { title: "Claude Haiku 4.5"; subtitle: "Quickest replies" }
                            ModelRow { title: "GPT-6 Sol"; subtitle: "OpenAI" }
                        }
                    }
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: gallery.gutter

                // The shell's popover above a dock island: GoosePopoverFrame reserves the
                // card's shadow room in its popup window (here, a plain item at rest).
                Frame {
                    id: desktopFrame
                    Layout.preferredWidth: gallery.columnWidth
                    implicitHeight: Theme.space(112)
                    color: Theme.sunken

                    Rectangle {
                        id: island
                        width: Theme.space(44)
                        height: GooseMetrics.px(48)
                        x: parent.width - width - Theme.s3
                        y: parent.height - height - Theme.s3
                        radius: Theme.radiusLg
                        color: Theme.surface
                        border.width: Theme.hairline
                        border.color: Theme.line
                        Row {
                            anchors.centerIn: parent
                            spacing: Theme.s5
                            Repeater {
                                model: ["wifi", "volume-2", "bell"]
                                GooseIcon {
                                    required property string modelData
                                    name: modelData
                                    size: Theme.iconMd
                                    stroke: Theme.iconStroke
                                    color: modelData === "bell" ? Theme.text : Theme.textMuted
                                }
                            }
                            Text {
                                text: "14:32"
                                color: Theme.text
                                font.family: Theme.font
                                font.pixelSize: Theme.fontBody
                                font.features: { "tnum": 1 }
                            }
                        }
                    }

                    GoosePopoverFrame {
                        id: popover
                        // The card's right edge on the island's, s2 above it.
                        x: island.x + island.width - width + sideRoom
                        y: island.y - Theme.s2 - height + bottomRoom
                        width: implicitWidth
                        height: implicitHeight
                        GooseCard {
                            x: popover.sideRoom
                            y: popover.topRoom
                            width: GooseMetrics.px(380)
                            fill: Theme.overlay
                            elevation: 2
                            spacing: Theme.s3
                            title: "Notifications"
                            subtitle: "Newest first"
                            trailing: GooseIconButton { iconName: "x"; hint: "Close"; size: "sm" }
                            GooseNotice {
                                tone: "danger"
                                heading: "Can't read notifications"
                                text: "desktop-notifications stopped. Recent ones stay here."
                                actionText: "Try again"
                                actionIconName: "refresh-cw"
                            }
                            // Inset rows reach into the card's padding, so their text keeps its edge.
                            GooseRowGroup {
                                Layout.fillWidth: true
                                Layout.leftMargin: -Theme.s3
                                Layout.rightMargin: -Theme.s3
                                inset: true
                                hairline: false
                                fill: Theme.clear
                                GooseRow {
                                    iconName: "message-square-text"
                                    iconStyle: "bare"
                                    title: "GoOSe"
                                    subtitle: "Downloads is tidy: 214 files sorted."
                                    subtitleLines: 1
                                    clickable: true
                                    chevron: false
                                }
                                GooseRow {
                                    iconName: "calendar"
                                    iconStyle: "bare"
                                    title: "Calendar"
                                    subtitle: "Dentist at 16:00"
                                    subtitleLines: 1
                                    clickable: true
                                    chevron: false
                                    current: true
                                }
                            }
                        }
                    }
                }

                // A large panel at rest: its save bar is hidden while nothing changed
                // (footerVisible), and its body, toolbar and footer are built on the first open
                // (bodyComponent, toolbarComponent, footerComponent), so closed it costs little.
                Frame {
                    id: idleFrame
                    Layout.preferredWidth: gallery.columnWidth
                    implicitHeight: desktopFrame.implicitHeight

                    Item {
                        id: idleRegion
                        x: Theme.hairline
                        y: Theme.hairline
                        width: parent.width - 2 * Theme.hairline
                        height: parent.height - 2 * Theme.hairline
                    }

                    GoosePopup {
                        id: idlePanel
                        anchorItem: idleRegion
                        placement: "fill"
                        closePolicy: Popup.NoAutoClose
                        iconName: "audio-lines"
                        title: "Voice"
                        subtitle: "How GoOSe sounds when it reads replies aloud."
                        footerVisible: false
                        footerComponent: GooseButton { text: "Save changes"; variant: "primary" }
                        toolbarComponent: GooseNotice {
                            style: "inline"
                            tone: "success"
                            text: "All changes saved."
                        }
                        bodyComponent: ColumnLayout {
                            spacing: Theme.s3
                            GooseRowGroup {
                                Layout.fillWidth: true
                                level: 1
                                GooseRow {
                                    title: "Speak replies"
                                    subtitle: "Read answers aloud in the character's voice."
                                    trailing: GooseSwitch { checked: true; Accessible.name: "Speak replies" }
                                }
                                GooseRow {
                                    title: "Voice"
                                    value: "Amy"
                                    clickable: true
                                }
                                GooseRow {
                                    title: "Speed"
                                    trailing: GooseSegmented {
                                        size: "sm"
                                        model: ["Slow", "Normal", "Fast"]
                                        currentId: "Normal"
                                        Accessible.name: "Speed"
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
