import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import ".."

// Every interactive control at md size in each state, on one grid: the place to
// check that heights, radii, hover tints, focus rings and disabled looks agree.
// States are static (previewState). A control without a pressed preview leaves
// that cell empty.
Rectangle {
    id: gallery

    readonly property int pad: Theme.s6
    readonly property int labelWidth: GooseMetrics.px(108)
    readonly property int cellWidth: GooseMetrics.px(188)
    readonly property var states: [
        {name: "Rest", preview: "", enabled: true},
        {name: "Hover", preview: "hover", enabled: true},
        {name: "Pressed", preview: "pressed", enabled: true},
        {name: "Focus", preview: "focus", enabled: true},
        {name: "Disabled", preview: "", enabled: false}
    ]

    implicitWidth: 2 * pad + labelWidth + states.length * cellWidth
    implicitHeight: page.implicitHeight + 2 * pad
    color: Theme.bg

    // A row label in the first column.
    component Label: Text {
        Layout.preferredWidth: gallery.labelWidth
        Layout.alignment: Qt.AlignVCenter
        textFormat: Text.PlainText
        elide: Text.ElideRight
        color: Theme.textMuted
        font.family: Theme.font
        font.pixelSize: Theme.fontSmall
    }

    // A grid cell: fixed width, so every column lines up whatever the control's size.
    component Cell: Item {
        id: cell
        required property var modelData
        property bool supported: true
        default property alias content: holder.data
        readonly property string preview: supported ? modelData.preview : ""
        Layout.preferredWidth: gallery.cellWidth
        Layout.preferredHeight: holder.childrenRect.height
        Layout.alignment: Qt.AlignVCenter
        Item {
            id: holder
            visible: cell.supported
            width: parent.width
            height: childrenRect.height
        }
    }

    // A strip of surface behind controls that live on one (nav items, rows).
    component Strip: Rectangle {
        width: gallery.cellWidth - Theme.s5
        height: childrenRect.height + 2 * Theme.s2
        radius: Theme.radiusLg
        color: Theme.surface
    }

    ColumnLayout {
        id: page
        x: gallery.pad
        y: gallery.pad
        width: gallery.width - 2 * gallery.pad
        spacing: Theme.s6

        GooseSectionHeader {
            Layout.fillWidth: true
            style: "page"
            title: "States"
            description: "Every interactive control at md size. One height, one radius per size, one hover tint, "
                         + "one focus ring (inset for list items), 40% when disabled."
        }

        GridLayout {
            columns: 1 + gallery.states.length
            columnSpacing: 0
            rowSpacing: Theme.s4

            Item { Layout.preferredWidth: gallery.labelWidth; Layout.preferredHeight: 1 }
            Repeater {
                model: gallery.states
                delegate: Text {
                    required property var modelData
                    Layout.preferredWidth: gallery.cellWidth
                    text: modelData.name
                    textFormat: Text.PlainText
                    color: Theme.textSubtle
                    font.family: Theme.font
                    font.pixelSize: Theme.fontCaption
                }
            }

            Label { text: "Button" }
            Repeater {
                model: gallery.states
                delegate: Cell {
                    id: c1
                    GooseButton { text: "Save"; previewState: c1.preview; enabled: c1.modelData.enabled }
                }
            }

            Label { text: "Primary" }
            Repeater {
                model: gallery.states
                delegate: Cell {
                    id: c2
                    GooseButton {
                        text: "Save changes"
                        variant: "primary"
                        previewState: c2.preview
                        enabled: c2.modelData.enabled
                    }
                }
            }

            Label { text: "Icon button" }
            Repeater {
                model: gallery.states
                delegate: Cell {
                    id: c3
                    GooseIconButton {
                        iconName: "sliders-horizontal"
                        hint: "Filters"
                        variant: "secondary"
                        previewState: c3.preview
                        enabled: c3.modelData.enabled
                    }
                }
            }

            Label { text: "Select" }
            Repeater {
                model: gallery.states
                delegate: Cell {
                    id: c4
                    GooseSelect {
                        model: ["Bottom", "Left", "Right"]
                        previewState: c4.preview
                        enabled: c4.modelData.enabled
                        Accessible.name: "Position"
                    }
                }
            }

            Label { text: "Text field" }
            Repeater {
                model: gallery.states
                delegate: Cell {
                    id: c5
                    supported: modelData.preview !== "pressed"
                    GooseTextField {
                        width: gallery.cellWidth - Theme.s5
                        placeholder: "Name"
                        previewState: c5.preview
                        enabled: c5.modelData.enabled
                    }
                }
            }

            Label { text: "Segmented" }
            Repeater {
                model: gallery.states
                delegate: Cell {
                    id: c6
                    GooseSegmented {
                        model: ["Day", "Week"]
                        currentId: "Day"
                        previewState: c6.preview
                        enabled: c6.modelData.enabled
                        Accessible.name: "Range"
                    }
                }
            }

            Label { text: "Tabs, pill" }
            Repeater {
                model: gallery.states
                delegate: Cell {
                    id: c7
                    GooseTabs {
                        style: "pill"
                        fill: false
                        model: ["Day", "Week"]
                        previewState: c7.preview
                        enabled: c7.modelData.enabled
                    }
                }
            }

            Label { text: "Tabs, underline" }
            Repeater {
                model: gallery.states
                delegate: Cell {
                    id: c8
                    supported: modelData.preview !== "pressed"
                    GooseTabs {
                        model: ["Day", "Week"]
                        previewState: c8.preview
                        enabled: c8.modelData.enabled
                    }
                }
            }

            Label { text: "Nav item" }
            Repeater {
                model: gallery.states
                delegate: Cell {
                    id: c9
                    Strip {
                        GooseNavItem {
                            x: Theme.s2
                            y: Theme.s2
                            width: parent.width - 2 * Theme.s2
                            iconName: "monitor"
                            text: "Displays"
                            previewState: c9.preview
                            enabled: c9.modelData.enabled
                        }
                    }
                }
            }

            Label { text: "Nav, selected" }
            Repeater {
                model: gallery.states
                delegate: Cell {
                    id: c10
                    Strip {
                        GooseNavItem {
                            x: Theme.s2
                            y: Theme.s2
                            width: parent.width - 2 * Theme.s2
                            iconName: "grid-2x2"
                            text: "Desktop"
                            badge: "2"
                            selected: true
                            previewState: c10.preview
                            enabled: c10.modelData.enabled
                        }
                    }
                }
            }

            Label { text: "Row" }
            Repeater {
                model: gallery.states
                delegate: Cell {
                    id: c11
                    GooseRowGroup {
                        width: gallery.cellWidth - Theme.s5
                        GooseRow {
                            title: "Pinned apps"
                            clickable: true
                            previewState: c11.preview
                            enabled: c11.modelData.enabled
                        }
                    }
                }
            }

            Label { text: "Nav, reading" }
            Repeater {
                model: gallery.states
                delegate: Cell {
                    id: c20
                    Strip {
                        GooseNavItem {
                            x: Theme.s2
                            y: Theme.s2
                            width: parent.width - 2 * Theme.s2
                            iconName: "cpu"
                            text: "CPU"
                            subtitle: GooseStyle.percent(12)
                            previewState: c20.preview
                            enabled: c20.modelData.enabled
                            trailing: GooseSparkline {
                                values: [12, 14, 13, 18, 30, 22, 16, 12, 15, 11, 12]
                                capacity: 11
                                label: "CPU, last minute"
                            }
                        }
                    }
                }
            }

            Label { text: "Nav, reading selected" }
            Repeater {
                model: gallery.states
                delegate: Cell {
                    id: c21
                    Strip {
                        GooseNavItem {
                            x: Theme.s2
                            y: Theme.s2
                            width: parent.width - 2 * Theme.s2
                            iconName: "gpu"
                            text: "GPU"
                            subtitle: GooseStyle.percent(8)
                            selected: true
                            previewState: c21.preview
                            enabled: c21.modelData.enabled
                            trailing: GooseSparkline {
                                values: [4, 6, 5, 9, 14, 8, 7, 12, 9, 7, 8]
                                capacity: 11
                                tone: "accent"
                                label: "GPU, last minute"
                            }
                        }
                    }
                }
            }

            Label { text: "Table header" }
            Repeater {
                model: gallery.states
                delegate: Cell {
                    id: c22
                    GooseTableHeader {
                        width: gallery.cellWidth - Theme.s5
                        columns: [{id: "name", label: "Name"},
                                  {id: "cpu", label: "CPU", width: GooseMetrics.px(56), align: "right"}]
                        sortColumn: "name"
                        previewState: c22.preview
                        enabled: c22.modelData.enabled
                    }
                }
            }

            Label { text: "Table row" }
            Repeater {
                model: gallery.states
                delegate: Cell {
                    id: c23
                    GooseTableRow {
                        width: gallery.cellWidth - Theme.s5
                        iconName: "globe"
                        title: "Firefox"
                        statusText: "Working"
                        cells: [{text: GooseStyle.percent(60), width: GooseMetrics.px(56), heat: 0.6}]
                        previewState: c23.preview
                        enabled: c23.modelData.enabled
                    }
                }
            }

            Label { text: "Table row, current" }
            Repeater {
                model: gallery.states
                delegate: Cell {
                    id: c24
                    GooseTableRow {
                        width: gallery.cellWidth - Theme.s5
                        iconName: "terminal"
                        title: "Foot"
                        current: true
                        cells: [{text: GooseStyle.percent(0.4), width: GooseMetrics.px(56), heat: 0.05}]
                        previewState: c24.preview
                        enabled: c24.modelData.enabled
                    }
                }
            }

            Label { text: "Section label" }
            Repeater {
                model: gallery.states
                delegate: Cell {
                    id: c26
                    supported: modelData.enabled && modelData.preview !== "focus"
                    GooseSectionHeader {
                        width: gallery.cellWidth - Theme.s5
                        style: "label"
                        title: "System"
                        count: 12
                        countInline: true
                        clickable: true
                        previewState: c26.preview
                    }
                }
            }

            Label { text: "Table row, group" }
            Repeater {
                model: gallery.states
                delegate: Cell {
                    id: c25
                    GooseTableRow {
                        width: gallery.cellWidth - Theme.s5
                        iconName: "music"
                        title: "Notes"
                        subtitle: "2 windows"
                        expandable: true
                        previewState: c25.preview
                        enabled: c25.modelData.enabled
                        cells: [{text: GooseStyle.percent(3), width: GooseMetrics.px(56)}]
                    }
                }
            }

            Label { text: "Switch" }
            Repeater {
                model: gallery.states
                delegate: Cell {
                    id: c12
                    GooseSwitch {
                        checked: true
                        previewState: c12.preview
                        enabled: c12.modelData.enabled
                        Accessible.name: "Speak replies"
                    }
                }
            }

            Label { text: "Checkbox" }
            Repeater {
                model: gallery.states
                delegate: Cell {
                    id: c13
                    GooseCheckbox {
                        text: "Remember"
                        checked: true
                        previewState: c13.preview
                        enabled: c13.modelData.enabled
                    }
                }
            }

            Label { text: "Radio" }
            Repeater {
                model: gallery.states
                delegate: Cell {
                    id: c14
                    GooseRadio {
                        text: "Playful"
                        checked: true
                        previewState: c14.preview
                        enabled: c14.modelData.enabled
                    }
                }
            }

            Label { text: "Character card" }
            Repeater {
                model: gallery.states
                delegate: Cell {
                    id: c16
                    GooseCharacterCard {
                        width: GooseMetrics.px(84)
                        characterId: "honk"
                        avatarSize: GooseMetrics.px(40)
                        showTitle: false
                        animated: false
                        previewState: c16.preview
                        enabled: c16.modelData.enabled
                    }
                }
            }

            Label { text: "Slider" }
            Repeater {
                model: gallery.states
                delegate: Cell {
                    id: c15
                    GooseSlider {
                        width: gallery.cellWidth - Theme.s5
                        from: 0
                        to: 100
                        value: 40
                        previewState: c15.preview
                        enabled: c15.modelData.enabled
                        Accessible.name: "Volume"
                    }
                }
            }
        }
    }
}
