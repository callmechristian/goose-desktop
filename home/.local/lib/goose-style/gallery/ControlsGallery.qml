import QtQuick
import QtQuick.Controls
import ".."

// Catalog of the goose-style controls: every control x variant x size x
// state, rendered statically through previewState. Used for design review
// screenshots (uishot.py fixture); `popups` lists popups opened for display.
// page: -1 shows everything; 0 = buttons (variants, display), icon buttons
// (round), text fields (a text area in a ScrollView), toggle states,
// segmented; 1 = select, slider (fill, muted), spinner, keys, stepper, badges
// (maximumWidth), setting lines, in context, shared heights, icons, the
// password field (in a panel and on the bare canvas).
Rectangle {
    id: gallery

    readonly property int pad: Theme.s6
    readonly property int gutter: Theme.s4
    readonly property int columnWidth: Math.floor((width - 2 * pad - gutter) / 2)
    property int page: -1
    readonly property var popups: page === 0 ? [] : [openSelect.popup]

    function onPage(n) { return page < 0 || page === n }
    // Primary and danger have no toggle look; their "Selected" cells stay empty.
    function hasToggleLook(variant) { return variant !== "primary" && variant !== "danger" }

    implicitWidth: 1200
    implicitHeight: sheet.implicitHeight + 2 * pad
    color: Theme.bg

    readonly property var buttonStates: [
        {name: "Default"}, {name: "Hover", preview: "hover"}, {name: "Pressed", preview: "pressed"},
        {name: "Focus", preview: "focus"}, {name: "Disabled", disabled: true},
        {name: "Selected", selected: true}, {name: "Busy", busy: true}
    ]
    readonly property var buttonVariants: [
        {variant: "primary", label: "Save", icon: "send-horizontal"},
        {variant: "secondary", label: "Edit", icon: "sliders-horizontal"},
        {variant: "ghost", label: "Cancel", icon: "panel-right"},
        {variant: "subtle", label: "Later", icon: "clock"},
        {variant: "outline", label: "Share", icon: "external-link"},
        {variant: "danger", label: "Delete", icon: "trash"}
    ]

    component Caption: Text {
        color: Theme.textSubtle
        font.family: Theme.font
        font.pixelSize: Theme.fontCaption
        textFormat: Text.PlainText
    }

    component Panel: Rectangle {
        id: panel
        property string title: ""
        property string note: ""
        default property alias content: body.data
        width: gallery.columnWidth
        implicitHeight: header.height + body.implicitHeight + 2 * Theme.s5 + Theme.s4
        radius: Theme.radiusLg
        color: Theme.surface
        border.width: Theme.hairline
        border.color: Theme.line

        Column {
            id: header
            x: Theme.s5
            y: Theme.s5
            width: parent.width - 2 * Theme.s5
            spacing: Theme.s1
            Text {
                text: panel.title
                color: Theme.text
                font.family: Theme.font
                font.pixelSize: Theme.fontHeading
                font.weight: Theme.weightSemibold
            }
            Caption {
                visible: panel.note.length > 0
                width: parent.width
                text: panel.note
                wrapMode: Text.Wrap
            }
        }
        Column {
            id: body
            x: Theme.s5
            y: header.y + header.height + Theme.s4
            width: parent.width - 2 * Theme.s5
            spacing: Theme.s4
        }
    }

    // A labelled line inside a panel: caption column + content.
    component Line: Row {
        property string label: ""
        default property alias content: slot.data
        spacing: Theme.s3
        Caption {
            width: 72
            height: slot.height
            text: parent.label
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
        }
        Row {
            id: slot
            spacing: Theme.s3
        }
    }

    Column {
        id: sheet
        x: gallery.pad
        y: gallery.pad
        width: gallery.width - 2 * gallery.pad
        spacing: gallery.gutter

        // ---- Title
        Row {
            spacing: Theme.s3
            GooseIcon {
                anchors.verticalCenter: parent.verticalCenter
                name: "sliders-horizontal"
                size: Theme.iconLg
                stroke: Theme.iconStroke
                color: Theme.accentText
            }
            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: "Controls"
                color: Theme.text
                font.family: Theme.font
                font.pixelSize: Theme.fontTitle
                font.weight: Theme.weightSemibold
                font.letterSpacing: Theme.trackingTight
            }
            Caption {
                anchors.verticalCenter: parent.verticalCenter
                text: "goose-style · Quiet Graphite, live Ember · sm 28 / md 34 / lg 40 · radius 6 / 8"
            }
        }

        // ---- Buttons: variants x states, then sizes
        Panel {
            visible: gallery.onPage(0)
            width: sheet.width
            title: "Buttons"
            note: "Primary is the one Ember action per view. Subtle is a quiet ghost (muted ink). Selected is the toggle look. Busy keeps the width."

            Column {
                spacing: Theme.s3
                Row {
                    spacing: Theme.s3
                    Item { width: 72; height: 1 }
                    Repeater {
                        model: gallery.buttonStates
                        Caption { width: 104; text: modelData.name }
                    }
                }
                Repeater {
                    model: gallery.buttonVariants
                    Row {
                        id: variantRow
                        required property var modelData
                        spacing: Theme.s3
                        Caption {
                            width: 72
                            height: Theme.controlMd
                            text: variantRow.modelData.variant
                            verticalAlignment: Text.AlignVCenter
                        }
                        Repeater {
                            model: gallery.buttonStates
                            Item {
                                required property var modelData
                                width: 104
                                height: Theme.controlMd
                                GooseButton {
                                    visible: !parent.modelData.selected || gallery.hasToggleLook(variantRow.modelData.variant)
                                    variant: variantRow.modelData.variant
                                    text: variantRow.modelData.label
                                    previewState: parent.modelData.preview || ""
                                    enabled: !parent.modelData.disabled
                                    selected: !!parent.modelData.selected
                                    busy: !!parent.modelData.busy
                                }
                            }
                        }
                    }
                }
                Item { width: 1; height: Theme.s1 }
                Row {
                    spacing: Theme.s3
                    Caption {
                        width: 72
                        height: Theme.controlLg
                        text: "sizes"
                        verticalAlignment: Text.AlignVCenter
                    }
                    Repeater {
                        model: ["sm", "md", "lg"]
                        GooseButton {
                            anchors.verticalCenter: parent.verticalCenter
                            size: modelData
                            variant: "primary"
                            iconName: "plus"
                            text: "New chat"
                        }
                    }
                    Repeater {
                        model: ["sm", "md", "lg"]
                        GooseButton {
                            anchors.verticalCenter: parent.verticalCenter
                            size: modelData
                            text: "Opus 5.5"
                            trailingIconName: "chevron-down"
                        }
                    }
                    Repeater {
                        model: ["sm", "md", "lg"]
                        GooseButton {
                            anchors.verticalCenter: parent.verticalCenter
                            size: modelData
                            variant: "outline"
                            text: "Docs"
                            trailingIconName: "arrow-up-right"
                        }
                    }
                }
                Row {
                    spacing: Theme.s3
                    Caption {
                        width: 72
                        height: Theme.controlMd
                        text: "icons"
                        verticalAlignment: Text.AlignVCenter
                    }
                    GooseButton { variant: "secondary"; iconName: "sparkles"; text: "Characters" }
                    GooseButton { variant: "ghost"; iconName: "rotate-ccw"; text: "Reset" }
                    GooseButton {
                        variant: "ghost"
                        iconName: "panel-right"
                        text: "Panel"
                        checkable: true
                        checked: true
                    }
                    GooseButton {
                        variant: "danger"
                        iconName: "trash"
                        text: "Delete chat"
                        previewState: "hover"
                    }
                    GooseButton { variant: "secondary"; iconName: "circle-play"; text: "Listen"; busy: true }
                    GooseButton { variant: "primary"; text: "Very long label that elides"; width: 160 }
                }
                Row {
                    spacing: Theme.s3
                    Caption {
                        width: 72
                        height: Theme.controlMd
                        text: "display"
                        verticalAlignment: Text.AlignVCenter
                    }
                    // One toolbar, labelled and collapsed: IconOnly matches GooseIconButton.
                    Row {
                        spacing: Theme.s2
                        GooseButton { iconName: "message-square"; text: "Agent" }
                        GooseButton { iconName: "terminal"; text: "Terminal" }
                        GooseButton { variant: "ghost"; iconName: "globe"; text: "Preview" }
                    }
                    GooseIcon {
                        anchors.verticalCenter: parent.verticalCenter
                        name: "arrow-right"
                        size: Theme.iconSm
                        stroke: Theme.iconStroke
                        color: Theme.textSubtle
                    }
                    Row {
                        spacing: Theme.s2
                        GooseButton { iconName: "message-square"; text: "Agent"; display: AbstractButton.IconOnly }
                        GooseButton { iconName: "terminal"; text: "Terminal"; display: AbstractButton.IconOnly; previewState: "hover" }
                        GooseButton { variant: "ghost"; iconName: "globe"; text: "Preview"; display: AbstractButton.IconOnly }
                        GooseIconButton { variant: "ghost"; iconName: "globe"; hint: "Preview" }
                    }
                    Item { width: Theme.s2; height: 1 }
                    GooseButton { iconName: "terminal"; text: "Text only"; display: AbstractButton.TextOnly }
                    GooseButton { variant: "subtle"; iconName: "x"; text: "Dismiss" }
                    GooseButton { variant: "subtle"; text: "Show more"; trailingIconName: "chevron-down"; previewState: "hover" }
                }
            }
        }

        Row {
            visible: gallery.onPage(0)
            spacing: gallery.gutter

            // ---- Icon buttons
            Panel {
                title: "Icon buttons"
                note: "Ghost by default; icons rest muted and brighten on hover. Hint = tooltip + accessible name."

                Column {
                    spacing: Theme.s3
                    Row {
                        spacing: Theme.s2
                        Item { width: 72; height: 1 }
                        Repeater {
                            model: gallery.buttonStates
                            Caption { width: 54; text: modelData.name; elide: Text.ElideRight }
                        }
                    }
                    Repeater {
                        model: [
                            {variant: "ghost", icon: "settings-2"},
                            {variant: "secondary", icon: "sliders-horizontal"},
                            {variant: "primary", icon: "send-horizontal"},
                            {variant: "outline", icon: "panel-right"},
                            {variant: "danger", icon: "trash"}
                        ]
                        Row {
                            id: iconRow
                            required property var modelData
                            spacing: Theme.s2
                            Caption {
                                width: 72
                                height: Theme.controlMd
                                text: iconRow.modelData.variant
                                verticalAlignment: Text.AlignVCenter
                            }
                            Repeater {
                                model: gallery.buttonStates
                                Item {
                                    required property var modelData
                                    width: 54
                                    height: Theme.controlMd
                                    GooseIconButton {
                                        visible: !parent.modelData.selected || gallery.hasToggleLook(iconRow.modelData.variant)
                                        variant: iconRow.modelData.variant
                                        iconName: iconRow.modelData.icon
                                        hint: iconRow.modelData.variant
                                        previewState: parent.modelData.preview || ""
                                        enabled: !parent.modelData.disabled
                                        selected: !!parent.modelData.selected
                                        busy: !!parent.modelData.busy
                                    }
                                }
                            }
                        }
                    }
                    Line {
                        label: "sizes"
                        GooseIconButton {
                            anchors.verticalCenter: parent.verticalCenter
                            size: "sm"
                            iconName: "ellipsis"
                            hint: "More"
                        }
                        GooseIconButton {
                            anchors.verticalCenter: parent.verticalCenter
                            size: "md"
                            iconName: "ellipsis"
                            hint: "More"
                        }
                        GooseIconButton {
                            anchors.verticalCenter: parent.verticalCenter
                            size: "lg"
                            iconName: "ellipsis"
                            hint: "More"
                        }
                        GooseIconButton {
                            anchors.verticalCenter: parent.verticalCenter
                            size: "sm"
                            variant: "secondary"
                            iconName: "mic"
                            hint: "Dictate"
                        }
                        GooseIconButton {
                            anchors.verticalCenter: parent.verticalCenter
                            size: "md"
                            variant: "secondary"
                            iconName: "mic"
                            hint: "Dictate"
                        }
                        GooseIconButton {
                            anchors.verticalCenter: parent.verticalCenter
                            size: "lg"
                            variant: "secondary"
                            iconName: "mic"
                            hint: "Dictate"
                        }
                        GooseIconButton {
                            anchors.verticalCenter: parent.verticalCenter
                            size: "lg"
                            variant: "primary"
                            iconName: "arrow-up"
                            hint: "Send"
                        }
                    }
                    Line {
                        label: "badges"
                        GooseIconButton { iconName: "bell"; hint: "Notifications"; badge: "3" }
                        GooseIconButton { iconName: "message-square-text"; hint: "Messages"; badge: "12" }
                        GooseIconButton { iconName: "bot"; hint: "Agents"; badgeDot: true }
                        GooseIconButton {
                            variant: "secondary"
                            iconName: "users"
                            hint: "Agents"
                            badge: "9+"
                        }
                        GooseIconButton {
                            iconName: "bell-ring"
                            hint: "Alerts"
                            badgeDot: true
                            badgeTone: "danger"
                        }
                    }
                    Line {
                        label: "round"
                        GooseIconButton { round: true; variant: "primary"; iconName: "arrow-up"; hint: "Send" }
                        GooseIconButton { round: true; variant: "primary"; iconName: "arrow-up"; hint: "Send"; previewState: "hover" }
                        GooseIconButton { round: true; variant: "secondary"; iconName: "arrow-up"; hint: "Send"; enabled: false }
                        GooseIconButton { round: true; variant: "secondary"; iconName: "square"; hint: "Stop"; previewState: "focus" }
                        GooseIconButton { round: true; iconName: "mic"; hint: "Talk"; previewState: "pressed" }
                        GooseIconButton {
                            anchors.verticalCenter: parent.verticalCenter
                            round: true
                            size: "sm"
                            variant: "secondary"
                            iconName: "arrow-down"
                            hint: "Jump to latest"
                            badge: "3"
                        }
                        GooseIconButton {
                            anchors.verticalCenter: parent.verticalCenter
                            round: true
                            size: "sm"
                            variant: "secondary"
                            iconName: "arrow-down"
                            hint: "Jump to latest"
                            badgeDot: true
                        }
                    }
                }
            }

            // ---- Text inputs
            Panel {
                title: "Text fields"
                note: "Sunken well, lineStrong edge. Editing shows the accentLine edge; keyboard focus adds the ring."

                Line {
                    label: "sizes"
                    GooseTextField {
                        anchors.verticalCenter: parent.verticalCenter
                        size: "sm"
                        width: 118
                        placeholderText: "Small"
                    }
                    GooseTextField {
                        anchors.verticalCenter: parent.verticalCenter
                        size: "md"
                        width: 118
                        placeholderText: "Medium"
                    }
                    GooseTextField {
                        anchors.verticalCenter: parent.verticalCenter
                        size: "lg"
                        width: 118
                        placeholderText: "Large"
                    }
                }
                Line {
                    label: "states"
                    GooseTextField { width: 118; placeholderText: "Hover"; previewState: "hover" }
                    GooseTextField { width: 118; text: "Focused"; previewState: "focus" }
                    GooseTextField { width: 118; text: "Disabled"; enabled: false }
                }
                Line {
                    label: "content"
                    GooseTextField {
                        width: 182
                        leadingIconName: "key-round"
                        text: "sk-proj-4f2a…"
                        mono: true
                    }
                    GooseTextField {
                        id: selectedField
                        width: 182
                        text: "Selected text sample"
                        persistentSelection: true
                        Component.onCompleted: select(0, 13)
                    }
                }
                Line {
                    label: "error"
                    GooseTextField {
                        width: 376
                        leadingIconName: "link"
                        text: "api.example.com/v1"
                        error: true
                        errorText: "Enter a full URL, starting with https://"
                    }
                }
                Line {
                    label: "search"
                    GooseSearchField { width: 182; placeholderText: "Search models" }
                    GooseSearchField { width: 182; text: "opus" }
                }
                Line {
                    label: "text area"
                    GooseTextArea {
                        width: 182
                        minimumLines: 3
                        placeholderText: "Custom guidance for the character…"
                    }
                    GooseTextArea {
                        width: 182
                        minimumLines: 3
                        text: "Keep answers short. Never call yourself a model; you are GoOSe."
                        previewState: "focus"
                    }
                }
                Line {
                    label: "scrolling"
                    ScrollView {
                        width: 376
                        height: GooseMetrics.px(76)
                        GooseTextArea {
                            minimumLines: 2
                            previewState: "focus"
                            text: "In a ScrollView the well becomes the view's background, and the focus ring follows it. "
                                  + "Long guidance scrolls inside the well instead of growing the form."
                        }
                    }
                }
            }
        }

        Row {
            visible: gallery.onPage(0)
            spacing: gallery.gutter

            // ---- Toggles
            Panel {
                title: "Switches, checkboxes, radios"
                note: "Accent marks the on state only. The box aligns with the first text line."

                Column {
                    spacing: Theme.s3
                    Row {
                        spacing: Theme.s3
                        Item { width: 72; height: 1 }
                        Repeater {
                            model: ["Default", "Hover", "Pressed", "Focus", "Disabled"]
                            Caption { width: 60; text: modelData }
                        }
                    }
                    Repeater {
                        model: [
                            {kind: "switch", on: false, label: "switch off"},
                            {kind: "switch", on: true, label: "switch on"},
                            {kind: "check", on: false, label: "checkbox"},
                            {kind: "check", on: true, label: "checked"},
                            {kind: "partial", on: true, label: "partial"},
                            {kind: "radio", on: false, label: "radio"},
                            {kind: "radio", on: true, label: "selected"}
                        ]
                        Row {
                            id: toggleRow
                            required property var modelData
                            spacing: Theme.s3
                            Caption {
                                width: 72
                                height: 20
                                text: toggleRow.modelData.label
                                verticalAlignment: Text.AlignVCenter
                            }
                            Repeater {
                                model: ["", "hover", "pressed", "focus", "disabled"]
                                Item {
                                    required property string modelData
                                    width: 60
                                    height: 20
                                    GooseSwitch {
                                        visible: toggleRow.modelData.kind === "switch"
                                        anchors.verticalCenter: parent.verticalCenter
                                        checked: toggleRow.modelData.on
                                        previewState: parent.modelData === "disabled" ? "" : parent.modelData
                                        enabled: parent.modelData !== "disabled"
                                        Accessible.name: "Example"
                                    }
                                    GooseCheckbox {
                                        visible: ["check", "partial"].includes(toggleRow.modelData.kind)
                                        anchors.verticalCenter: parent.verticalCenter
                                        tristate: toggleRow.modelData.kind === "partial"
                                        checkState: toggleRow.modelData.kind === "partial" ? Qt.PartiallyChecked
                                                    : toggleRow.modelData.on ? Qt.Checked : Qt.Unchecked
                                        previewState: parent.modelData === "disabled" ? "" : parent.modelData
                                        enabled: parent.modelData !== "disabled"
                                    }
                                    GooseRadio {
                                        visible: toggleRow.modelData.kind === "radio"
                                        anchors.verticalCenter: parent.verticalCenter
                                        checked: toggleRow.modelData.on
                                        autoExclusive: false
                                        previewState: parent.modelData === "disabled" ? "" : parent.modelData
                                        enabled: parent.modelData !== "disabled"
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // ---- Segmented
            Panel {
                title: "Segmented"
                note: "A raised pill slides to the choice; never an Ember fill. Arrow keys move it. GooseChoice becomes a select when compact."

                Line {
                    label: "md"
                    GooseSegmented {
                        width: 300
                        model: [{id: "light", label: "Light"}, {id: "playful", label: "Playful"},
                                {id: "full", label: "Full"}]
                        currentId: "playful"
                    }
                }
                Line {
                    label: "icons"
                    GooseSegmented {
                        model: [{id: "list", label: "List", iconName: "list"},
                                {id: "grid", label: "Grid", iconName: "layout-grid"},
                                {id: "panel", label: "Panel", iconName: "panel-right"}]
                        currentId: "grid"
                    }
                    GooseSegmented {
                        iconOnly: true
                        model: [{id: "left", label: "Align left", iconName: "chevrons-left-right"},
                                {id: "list", label: "Filter", iconName: "list-filter"},
                                {id: "grid", label: "Grid", iconName: "layout-grid"}]
                        currentId: "list"
                    }
                }
                Line {
                    label: "content"
                    GooseSegmented {
                        equalWidth: false
                        model: [{id: "quiet", label: "Quiet"}, {id: "balanced", label: "Balanced"},
                                {id: "performance", label: "Performance"}]
                        currentId: "balanced"
                    }
                }
                Line {
                    label: "sm / lg"
                    GooseSegmented {
                        anchors.verticalCenter: parent.verticalCenter
                        size: "sm"
                        model: ["Day", "Week", "Month"]
                        currentId: "Week"
                    }
                    GooseSegmented {
                        anchors.verticalCenter: parent.verticalCenter
                        size: "lg"
                        model: ["Off", "On"]
                        currentId: "On"
                    }
                }
                Line {
                    label: "states"
                    GooseSegmented {
                        size: "sm"
                        model: ["One", "Two", "Three"]
                        currentId: "One"
                        previewState: "hover"
                    }
                    GooseSegmented {
                        size: "sm"
                        model: ["One", "Two"]
                        currentId: "Two"
                        previewState: "focus"
                    }
                }
                Line {
                    label: "disabled"
                    GooseSegmented {
                        size: "sm"
                        model: [{id: "a", label: "Auto"}, {id: "b", label: "Manual"},
                                {id: "c", label: "Locked", enabled: false}]
                        currentId: "a"
                    }
                    GooseSegmented {
                        size: "sm"
                        enabled: false
                        model: ["Off", "On"]
                        currentId: "Off"
                    }
                }
                // GooseChoice: the same choice wide, then compact (a narrow row).
                Line {
                    label: "choice"
                    GooseChoice {
                        anchors.verticalCenter: parent.verticalCenter
                        size: "sm"
                        model: [{id: "smart", label: "Smart hide"}, {id: "always", label: "Always visible"}]
                        currentId: "smart"
                        Accessible.name: "Dock visibility"
                    }
                    GooseChoice {
                        anchors.verticalCenter: parent.verticalCenter
                        size: "sm"
                        compact: true
                        model: [{id: "smart", label: "Smart hide"}, {id: "always", label: "Always visible"}]
                        currentId: "smart"
                        Accessible.name: "Dock visibility"
                    }
                }
            }
        }

        Row {
            visible: gallery.onPage(1)
            spacing: gallery.gutter

            // ---- Select
            Panel {
                title: "Select"
                note: "A secondary control with chevrons. The list is a GooseMenu-style overlay; the current row has a check."

                Line {
                    label: "sizes"
                    GooseSelect {
                        anchors.verticalCenter: parent.verticalCenter
                        size: "sm"
                        width: 118
                        model: ["Built-in Audio", "HDMI"]
                    }
                    GooseSelect {
                        anchors.verticalCenter: parent.verticalCenter
                        size: "md"
                        width: 118
                        model: ["Built-in Audio", "HDMI"]
                    }
                    GooseSelect {
                        anchors.verticalCenter: parent.verticalCenter
                        size: "lg"
                        width: 118
                        model: ["Built-in Audio", "HDMI"]
                    }
                }
                Line {
                    label: "states"
                    GooseSelect { width: 118; model: ["Hover"]; previewState: "hover" }
                    GooseSelect { width: 118; model: ["Focus"]; previewState: "focus" }
                    GooseSelect { width: 118; model: ["Disabled"]; enabled: false }
                }
                Line {
                    label: "variants"
                    GooseSelect { width: 182; model: []; placeholder: "Choose a voice" }
                    GooseSelect { variant: "ghost"; model: ["Claude Opus 5.5", "Claude Sonnet 5.5"] }
                }
                Line {
                    label: "open"
                    Item {
                        width: 376
                        height: 196
                        GooseSelect {
                            id: openSelect
                            width: 240
                            iconName: "mic"
                            textRole: "label"
                            valueRole: "id"
                            model: [{id: "mic", label: "Built-in Microphone"}, {id: "usb", label: "USB Headset"},
                                    {id: "cam", label: "Webcam Microphone"}, {id: "bt", label: "Bluetooth Earbuds"}]
                            currentIndex: 1
                            Component.onCompleted: if (gallery.onPage(1)) popup.open()
                        }
                    }
                }
            }

            // ---- Slider, spinner, kbd
            Panel {
                title: "Slider, spinner, keys"
                note: "Track 4px, thumb 16px. Values use tabular figures so the label never jitters. Keys are spelled one way (Super+Return reads Super Enter); a hint is the chips, then the verb."

                Line {
                    label: "plain"
                    GooseSlider { width: 376; value: 40; to: 100; Accessible.name: "Example" }
                }
                Line {
                    label: "volume"
                    GooseSlider {
                        width: 376
                        iconName: "volume-1"
                        trailingIconName: "volume-2"
                        showValue: true
                        to: 100
                        value: 64
                        valueText: Math.round(value) + "%"
                    }
                }
                Line {
                    label: "states"
                    GooseSlider { width: 118; value: 30; to: 100; previewState: "hover" }
                    GooseSlider { width: 118; value: 50; to: 100; previewState: "pressed" }
                    GooseSlider { width: 118; value: 70; to: 100; previewState: "focus" }
                }
                Line {
                    label: "disabled"
                    GooseSlider { width: 182; value: 25; to: 100; enabled: false; showValue: true }
                    GooseSlider { width: 182; value: 0; to: 100; showValue: true }
                }
                Line {
                    label: "muted"
                    GooseSlider {
                        width: 376
                        iconName: "volume-x"
                        trailingIconName: "volume-2"
                        showValue: true
                        to: 100
                        value: 64
                        valueText: Math.round(value) + "%"
                        muted: true
                        Accessible.name: "Volume (muted)"
                    }
                }
                Line {
                    label: "fill"
                    GooseSlider { width: 182; value: 55; to: 100; fillColor: Theme.textMuted; Accessible.name: "Neutral level" }
                    GooseSlider { width: 182; value: 30; to: 100; muted: true; previewState: "pressed"; Accessible.name: "Muted, dragging" }
                }
                Line {
                    label: "spinner"
                    GooseSpinner { anchors.verticalCenter: parent.verticalCenter; size: Theme.iconXs }
                    GooseSpinner { anchors.verticalCenter: parent.verticalCenter; size: Theme.iconSm }
                    GooseSpinner { anchors.verticalCenter: parent.verticalCenter; size: Theme.iconLg }
                    GooseSpinner {
                        anchors.verticalCenter: parent.verticalCenter
                        size: Theme.iconLg
                        color: Theme.accentText
                    }
                    GooseSpinner {
                        anchors.verticalCenter: parent.verticalCenter
                        size: Theme.iconLg
                        color: Theme.text
                        running: false
                    }
                }
                Line {
                    label: "keys"
                    GooseKbd { anchors.verticalCenter: parent.verticalCenter; text: "Ctrl+Shift+K" }
                    // Catalogue spellings, normalised: Super Enter, Esc, Super Alt ↑.
                    GooseKbd { anchors.verticalCenter: parent.verticalCenter; text: "Super+Return" }
                    GooseKbd { anchors.verticalCenter: parent.verticalCenter; text: "Escape" }
                    GooseKbd { anchors.verticalCenter: parent.verticalCenter; text: "Super+Alt+Up"; size: "sm" }
                    GooseKbd { anchors.verticalCenter: parent.verticalCenter; text: "Ctrl++"; size: "sm" }
                }
                Line {
                    label: "key hints"
                    // A legend: hints Theme.s4 apart; essential (live talk) reads textMuted.
                    Row {
                        spacing: Theme.s4
                        GooseKeyHint { keys: "Up+Down"; label: "Navigate" }
                        GooseKeyHint { keys: "Return"; label: "Open" }
                        GooseKeyHint { keys: "Escape"; label: "Close" }
                        GooseKeyHint { keys: "Super+Ctrl+A"; label: "End"; essential: true }
                    }
                }
            }
        }

        Row {
            visible: gallery.onPage(1)
            spacing: gallery.gutter

            // ---- Stepper
            Panel {
                title: "Stepper"
                note: "A sunken well with ghost − and + ends; the value is tabular and the width fits the wider limit. An end dims at its limit."

                Line {
                    label: "sizes"
                    GooseStepper { anchors.verticalCenter: parent.verticalCenter; size: "sm"; to: 99; value: 12; Accessible.name: "Small" }
                    GooseStepper { anchors.verticalCenter: parent.verticalCenter; size: "md"; to: 99; value: 12; Accessible.name: "Medium" }
                    GooseStepper { anchors.verticalCenter: parent.verticalCenter; size: "lg"; to: 99; value: 12; Accessible.name: "Large" }
                }
                Line {
                    label: "states"
                    GooseStepper { to: 99; value: 24; previewState: "hover"; Accessible.name: "Hover" }
                    GooseStepper { to: 99; value: 25; previewState: "pressed"; Accessible.name: "Pressed" }
                    GooseStepper { to: 99; value: 8; previewState: "focus"; Accessible.name: "Focus" }
                }
                Line {
                    label: "limits"
                    GooseStepper { from: 1; to: 8; value: 1; Accessible.name: "At the minimum" }
                    GooseStepper { from: 1; to: 8; value: 8; Accessible.name: "At the maximum" }
                    GooseStepper { to: 99; value: 40; enabled: false; Accessible.name: "Disabled" }
                }
                Line {
                    label: "editable"
                    GooseStepper {
                        size: "sm"
                        width: GooseMetrics.px(144)
                        editable: true
                        from: -16384
                        to: 16384
                        value: -1080
                        Accessible.name: "Vertical position"
                    }
                    GooseStepper { size: "sm"; editable: true; from: 1024; to: 65535; value: 8080; Accessible.name: "Port" }
                }
            }

            // ---- Badges
            Panel {
                title: "Badges"
                note: "The natural width follows the text, icon and dot. maximumWidth, or less room in a layout, elides the text; the accessible name keeps all of it."

                Line {
                    label: "natural"
                    GooseBadge { text: "Waiting for review"; tone: "warning"; iconName: "hourglass" }
                    GooseBadge { text: "Running"; tone: "accent"; dot: true }
                    GooseBadge { text: "12 unread"; tone: "info"; iconName: "inbox"; size: "sm" }
                }
                Line {
                    label: "capped"
                    GooseBadge { text: "Waiting for Sterling's review"; tone: "warning"; iconName: "hourglass"; maximumWidth: GooseMetrics.px(150) }
                    GooseBadge { text: "Imported from Claude Code"; size: "sm"; maximumWidth: GooseMetrics.px(120) }
                }
                Line {
                    label: "in a row"
                    // A title that fills, and a badge that gives way only after it.
                    Rectangle {
                        width: 376
                        height: Theme.rowHeight
                        radius: Theme.radiusMd
                        color: Theme.raised
                        Row {
                            x: Theme.s3
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: Theme.s2
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                width: 376 - 2 * Theme.s3 - Theme.s2 - narrowBadge.width
                                text: "Nightly memory review"
                                color: Theme.text
                                font.family: Theme.font
                                font.pixelSize: Theme.fontBody
                                elide: Text.ElideRight
                            }
                            GooseBadge {
                                id: narrowBadge
                                anchors.verticalCenter: parent.verticalCenter
                                text: "Needs you: approve two memory edits"
                                tone: "warning"
                                iconName: "user-round"
                                maximumWidth: GooseMetrics.px(180)
                            }
                        }
                    }
                }
            }
        }

        Row {
            visible: gallery.onPage(1)
            spacing: gallery.gutter

            // ---- Labelled toggles
            Panel {
                title: "Setting lines"
                note: "Switches with text become a line: label left, switch on the right edge, all clickable."

                GooseSwitch {
                    width: parent.width
                    text: "Speak replies"
                    description: "Read GoOSe's answers aloud in the character's voice."
                    checked: true
                }
                GooseSwitch {
                    width: parent.width
                    text: "Push to talk"
                    description: "Hold Super+Space to talk; release to send."
                    previewState: "hover"
                }
                GooseSwitch {
                    width: parent.width
                    text: "Start with the desktop"
                    checked: true
                    enabled: false
                }
                Row {
                    spacing: Theme.s8
                    Column {
                        spacing: Theme.s3
                        GooseCheckbox { text: "Show timestamps"; checked: true }
                        GooseCheckbox {
                            width: 220
                            text: "Share usage"
                            description: "Anonymous counts only, never content."
                        }
                        GooseCheckbox { text: "Compact rows"; previewState: "focus" }
                    }
                    Column {
                        spacing: Theme.s3
                        GooseRadio { text: "Light"; description: "A hint of character." }
                        GooseRadio { text: "Playful"; checked: true }
                        GooseRadio { text: "Full roleplay" }
                    }
                }
            }

            // ---- In context
            Panel {
                title: "In context"
                note: "A settings group built only from these controls."

                Rectangle {
                    width: parent.width
                    height: rows.height
                    radius: Theme.radiusLg
                    color: Theme.raised
                    border.width: Theme.hairline
                    border.color: Theme.line

                    Column {
                        id: rows
                        width: parent.width

                        Repeater {
                            model: 5
                            Item {
                                id: settingRow
                                required property int index
                                readonly property var controls: [outputChoice, volumeChoice, roleplayChoice, positionChoice, speakChoice]
                                readonly property string subtitle: ["", "", "How strongly the character comes through",
                                                                    "In layout pixels from the top", ""][index]
                                width: rows.width
                                height: Theme.rowHeight + (subtitle.length ? Theme.s4 : 0)

                                Rectangle {
                                    visible: settingRow.index > 0
                                    x: Theme.s4
                                    width: parent.width - Theme.s4
                                    height: Theme.hairline
                                    color: Theme.line
                                }
                                Column {
                                    x: Theme.s4
                                    width: parent.width - 3 * Theme.s4 - trailing.width
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: GooseMetrics.px(2)
                                    Text {
                                        width: parent.width
                                        text: ["Output", "Volume", "Roleplay", "Vertical position", "Speak replies"][settingRow.index]
                                        color: Theme.text
                                        font.family: Theme.font
                                        font.pixelSize: Theme.fontBody
                                        elide: Text.ElideRight
                                    }
                                    Text {
                                        width: parent.width
                                        visible: text.length > 0
                                        text: settingRow.subtitle
                                        color: Theme.textMuted
                                        font.family: Theme.font
                                        font.pixelSize: Theme.fontSmall
                                        elide: Text.ElideRight
                                    }
                                }
                                Loader {
                                    id: trailing
                                    anchors.right: parent.right
                                    anchors.rightMargin: Theme.s4
                                    anchors.verticalCenter: parent.verticalCenter
                                    sourceComponent: settingRow.controls[settingRow.index]
                                }
                            }
                        }
                    }
                }
                Row {
                    anchors.right: parent.right
                    spacing: Theme.s2
                    GooseButton { variant: "ghost"; text: "Cancel" }
                    GooseButton { variant: "primary"; text: "Save changes" }
                }

                Component {
                    id: outputChoice
                    GooseSelect {
                        width: 200
                        iconName: "volume-2"
                        model: ["Built-in Audio", "DELL S2817Q (HDMI)"]
                    }
                }
                Component {
                    id: volumeChoice
                    GooseSlider {
                        width: 200
                        value: 40
                        to: 100
                        showValue: true
                        valueText: Math.round(value) + "%"
                    }
                }
                Component {
                    id: roleplayChoice
                    GooseSegmented {
                        width: 200
                        size: "sm"
                        model: [{id: "light", label: "Light"}, {id: "playful", label: "Playful"},
                                {id: "full", label: "Full"}]
                        currentId: "playful"
                    }
                }
                Component {
                    id: positionChoice
                    GooseStepper {
                        width: 200
                        size: "sm"
                        editable: true
                        from: -16384
                        to: 16384
                        value: 0
                        Accessible.name: "Vertical position"
                    }
                }
                Component {
                    id: speakChoice
                    GooseSwitch { checked: true; Accessible.name: "Speak replies" }
                }
            }
        }

        // ---- One height per size
        Panel {
            visible: gallery.onPage(1)
            width: sheet.width
            title: "One row, one height"
            note: "Button, select, segmented, field, stepper and icon buttons share height and radius per size."

            Repeater {
                model: ["sm", "md", "lg"]
                Item {
                    id: strip
                    required property string modelData
                    readonly property int h: modelData === "sm" ? Theme.controlSm
                                           : modelData === "lg" ? Theme.controlLg : Theme.controlMd
                    width: parent ? parent.width : stripRow.width
                    height: h

                    Rectangle {
                        y: -1
                        width: parent.width
                        height: 1
                        color: Theme.alpha(Theme.accent, 0.35)
                    }
                    Rectangle {
                        y: parent.height
                        width: parent.width
                        height: 1
                        color: Theme.alpha(Theme.accent, 0.35)
                    }
                    Row {
                        id: stripRow
                        spacing: Theme.s2
                        Caption {
                            width: 24
                            height: strip.h
                            text: strip.modelData
                            verticalAlignment: Text.AlignVCenter
                        }
                        GooseButton { size: strip.modelData; text: "Button" }
                        GooseButton { size: strip.modelData; text: "Icon only"; iconName: "terminal"; display: AbstractButton.IconOnly }
                        GooseSelect { size: strip.modelData; width: 108; model: ["Select"] }
                        GooseSegmented { size: strip.modelData; model: ["One", "Two"]; currentId: "One" }
                        GooseTextField { size: strip.modelData; width: 96; placeholderText: "Field" }
                        GooseStepper { size: strip.modelData; to: 9; value: 4; Accessible.name: "Stepper" }
                        GooseIconButton {
                            size: strip.modelData
                            variant: "secondary"
                            iconName: "plus"
                            hint: "Add"
                        }
                        GooseIconButton {
                            size: strip.modelData
                            round: true
                            variant: "primary"
                            iconName: "arrow-up"
                            hint: "Send"
                        }
                    }
                }
            }
        }

        // ---- Icons
        Panel {
            visible: gallery.onPage(1)
            width: sheet.width
            title: "Icons"
            note: "Lucide at Theme.iconStroke (1.75), added for characters, voice and controls; the labelled ones joined in the integration round, with Okular's Arcticons mark."

            Flow {
                width: parent.width
                spacing: Theme.s2
                Repeater {
                    model: ["sparkles", "sparkle", "wand-sparkles", "drama", "venetian-mask", "crown", "ghost", "egg",
                            "feather", "shell", "anchor", "glasses", "smile", "bot", "user-round", "speech",
                            "audio-waveform", "waves", "orbit", "zap", "flask-conical", "lightbulb", "wrench", "gauge",
                            "timer", "bell-ring", "book-open-text", "message-square-text", "send-horizontal",
                            "sliders-horizontal", "list-filter", "layout-grid", "panel-right", "chevrons-up-down",
                            "chevrons-left-right", "ellipsis-vertical", "grip-vertical", "circle-play", "circle-pause",
                            "circle-plus", "rotate-ccw", "info", "keyboard", "plug", "cable"]
                    Rectangle {
                        required property string modelData
                        width: 36
                        height: 36
                        radius: Theme.radiusMd
                        color: Theme.raised
                        GooseIcon {
                            anchors.centerIn: parent
                            name: parent.modelData
                            size: Theme.iconLg
                            stroke: Theme.iconStroke
                            color: Theme.text
                        }
                    }
                }
            }
            Row {
                spacing: Theme.s2
                Repeater {
                    model: ["inbox", "hourglass", "chart-column", "brain", "palette", "okular"]
                    Rectangle {
                        required property string modelData
                        width: GooseMetrics.px(92)
                        height: GooseMetrics.px(64)
                        radius: Theme.radiusMd
                        color: Theme.raised
                        GooseIcon {
                            anchors.horizontalCenter: parent.horizontalCenter
                            y: Theme.s2 + GooseMetrics.px(2)
                            name: parent.modelData
                            size: Theme.iconXl
                            stroke: Theme.iconStroke
                            color: Theme.text
                        }
                        Caption {
                            anchors.horizontalCenter: parent.horizontalCenter
                            anchors.bottom: parent.bottom
                            anchors.bottomMargin: Theme.s2
                            text: parent.modelData
                        }
                    }
                }
            }
        }

        // ---- Password field (login and lock): appended last, so nothing above it moves
        Panel {
            visible: gallery.onPage(1)
            width: sheet.width
            title: "Password field"
            note: "GoosePasswordField: dots drawn on whole pixels (10 px on a 16 px pitch), the caret after them, no edit menu and no Shortcut. canvas: true gives the bare canvas its 3:1 edges: Ember 60% while editing, lineControl at rest."

            Line {
                label: "in a panel"
                GoosePasswordField { width: 220; placeholder: "Password" }
                GoosePasswordField { width: 220; placeholder: "Password"; text: "secret"; previewState: "editing" }
                GoosePasswordField { width: 220; placeholder: "Password"; error: true }
                GoosePasswordField { width: 220; placeholder: "Password"; previewState: "focus" }
            }
            Rectangle {
                width: parent.width
                height: canvasColumn.implicitHeight + 2 * Theme.s4
                radius: Theme.radiusMd
                color: Theme.bg
                Column {
                    id: canvasColumn
                    x: Theme.s4
                    y: Theme.s4
                    spacing: Theme.s3
                    Line {
                        label: "on canvas"
                        GoosePasswordField { width: 320; size: "lg"; canvas: true; placeholder: "Password"; previewState: "editing" }
                        GoosePasswordField { width: 320; size: "lg"; canvas: true; placeholder: "Password"; text: "goose1234"; previewState: "editing" }
                        GoosePasswordField { width: 320; size: "lg"; canvas: true; placeholder: "Password" }
                    }
                    Line {
                        label: "states"
                        GoosePasswordField { width: 320; size: "lg"; canvas: true; placeholder: "Password"; error: true }
                        GoosePasswordField { width: 320; size: "lg"; canvas: true; placeholder: "Password"; text: "goose1234"; busy: true; previewState: "editing" }
                        GoosePasswordField { width: 320; size: "lg"; canvas: true; placeholder: "Password"; enabled: false }
                    }
                    Line {
                        label: "caps lock"
                        Row {
                            spacing: Theme.s2
                            GooseIcon {
                                anchors.verticalCenter: parent.verticalCenter
                                name: "arrow-big-up-dash"
                                size: Theme.iconSm
                                stroke: Theme.iconStroke
                                color: Theme.warning
                            }
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: "Caps Lock is on"
                                color: Theme.text
                                font.family: Theme.font
                                font.pixelSize: Theme.fontBody
                            }
                        }
                    }
                }
            }
        }
    }
}
