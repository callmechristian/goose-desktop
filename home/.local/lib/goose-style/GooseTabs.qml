import QtQuick
import QtQuick.Controls

// Page tabs.
//   style "underline": text tabs over a hairline; a 2px Ember bar slides to the
//                      current tab. For switching views inside a page or popup.
//   style "pill":      a sunken track with a raised pill, identical to a
//                      GooseSegmented of the same `size` (sm 28 | md 34 | lg 40),
//                      for compact view switchers.
// model: strings or {id, label, iconName, objectName}. One Tab stop;
// Left/Right/Home/End select (and activate) tabs. Clicks and keys emit
// activated(index, id). Each tab is an AbstractButton named by its entry's
// objectName, else objectNamePrefix + id (unnamed when both are empty), so
// checks can find and click a tab.
// Width: the natural width of the labels (fill: equal tabs, the pill default).
// When the strip does not fit, the gaps close to 12px and then the longest
// tabs shrink and elide.
//     GooseTabs { model: ["Character", "Voice", "Corrections"]; onActivated: index => page = index }
// Controlled tabs: selecting assigns currentIndex (like ComboBox), which
// replaces a plain `currentIndex: state.tab` binding. To keep following your
// state, drive it with a Binding and write back in onActivated:
//     GooseTabs { id: tabs; model: sections; onActivated: index => state.tab = index }
//     Binding { target: tabs; property: "currentIndex"; value: state.tab }
// (or `Binding on currentIndex { value: state.tab }` inside the tabs).
Control {
    id: tabs

    property var model: []
    property int currentIndex: 0
    property string style: "underline"
    property string size: "md"              // pill only: sm | md | lg
    property bool fill: style === "pill"    // tabs share the width equally
    property string previewState: ""        // "" | "hover" | "pressed" (next tab) | "focus"
    property string objectNamePrefix: ""    // tab objectName = prefix + id (an entry's objectName wins)
    signal activated(int index, string id)

    readonly property bool pill: style === "pill"
    readonly property var items: (model || []).map(entry => typeof entry === "object" && entry !== null
        ? {id: String(entry.id !== undefined ? entry.id : entry.label), label: String(entry.label || ""),
           iconName: String(entry.iconName || ""), objectName: String(entry.objectName || "")}
        : {id: String(entry), label: String(entry), iconName: "", objectName: ""})
    readonly property int count: items.length
    readonly property string currentId: currentIndex >= 0 && currentIndex < count ? items[currentIndex].id : ""
    readonly property int inset: pill ? GooseMetrics.px(2) : 0
    readonly property int cornerRadius: pill ? Theme.controlRadius(size) : Theme.radiusMd
    readonly property int tabGap: pill ? 0 : Theme.s5
    readonly property int tabPadding: pill ? (size === "sm" ? GooseMetrics.px(10) : size === "lg" ? Theme.s4 : Theme.s3) : 0
    readonly property int iconSize: pill ? Theme.controlIcon(size) : Theme.iconSm
    readonly property int iconGap: GooseMetrics.px(6)
    readonly property int previewIndex: previewState === "hover" || previewState === "pressed"
                                        ? (currentIndex + 1) % Math.max(1, count) : -1
    readonly property bool focusActive: visualFocus || previewState === "focus"

    // Natural tab widths, measured without reading the current width (so
    // implicitWidth never depends on itself).
    readonly property var naturalWidths: items.map(entry => {
        metrics.font                        // re-measure when the font changes
        return Math.ceil((entry.iconName.length ? iconSize + iconGap : 0) + metrics.advanceWidth(entry.label))
               + 2 * tabPadding
    })
    readonly property real naturalSum: naturalWidths.reduce((a, b) => a + b, 0)
    readonly property real naturalMax: Math.max(0, ...naturalWidths)

    // Tab slots across the available width, in whole pixels.
    readonly property var geometry: {
        const n = count
        if (n === 0)
            return []
        const avail = availableWidth
        let gap = tabGap
        let widths
        if (fill && avail >= n * naturalMax + (n - 1) * gap) {
            widths = naturalWidths.map(() => (avail - (n - 1) * gap) / n)
        } else {
            // Close the gaps first (underline: down to s3), then cap the longest
            // tabs at the width that fits, so short labels stay whole.
            if (naturalSum + (n - 1) * gap > avail)
                gap = Math.max(pill ? 0 : Theme.s3, Math.floor((avail - naturalSum) / Math.max(1, n - 1)))
            const room = Math.max(0, avail - (n - 1) * gap)
            let cap = Infinity
            if (naturalSum > room) {
                const sorted = naturalWidths.slice().sort((a, b) => a - b)
                let left = room
                for (let i = 0; i < n; i++) {
                    if (sorted[i] * (n - i) > left) {
                        cap = left / (n - i)
                        break
                    }
                    left -= sorted[i]
                }
            }
            widths = naturalWidths.map(w => Math.min(w, cap))
            if (fill) {
                // Pills still span the track: spread what is left over the tabs.
                const used = widths.reduce((a, b) => a + b, 0)
                widths = widths.map(w => w + (room - used) / n)
            }
        }
        const out = []
        let x = 0
        for (let i = 0; i < n; i++) {
            const x0 = Math.round(x)
            x += widths[i]
            out.push({x: x0, width: Math.round(x) - x0})
            x += gap
        }
        return out
    }

    // The indicator follows shownIndex, moved after `sliding` is set, so only a
    // change of tab animates (not the first layout or a resize).
    property int shownIndex: -1
    property bool sliding: false
    onCurrentIndexChanged: {
        sliding = Theme.motion && shownIndex >= 0 && currentIndex >= 0
        shownIndex = currentIndex
        if (sliding)
            slideEnd.restart()
    }
    Component.onCompleted: shownIndex = currentIndex
    Timer {
        id: slideEnd
        interval: Theme.durBase + Theme.durFast
        onTriggered: tabs.sliding = false
    }
    FontMetrics {
        id: metrics
        font: tabs.font
    }

    // Like ComboBox.currentIndex, selecting replaces a binding on currentIndex.
    // Clicks always emit activated (e.g. to scroll back up); keys only on change.
    function select(index, fromKey) {
        if (index < 0 || index >= count || (fromKey && index === currentIndex))
            return
        currentIndex = index
        activated(index, items[index].id)
        // The tab list keeps the focus, so tell assistive tech about the new tab.
        if (fromKey && typeof Accessible.announce === "function")
            Accessible.announce(items[index].label)
    }

    implicitWidth: (fill ? count * naturalMax : naturalSum) + Math.max(0, count - 1) * tabGap
                   + leftPadding + rightPadding
    implicitHeight: pill ? Theme.controlHeight(size) : Theme.controlLg
    padding: inset
    focusPolicy: Qt.StrongFocus
    hoverEnabled: true
    opacity: enabled ? 1 : Theme.disabledOpacity
    font.family: Theme.font
    font.pixelSize: pill ? Theme.controlFont(size) : Theme.fontBody
    font.weight: Theme.weightMedium

    Accessible.role: Accessible.PageTabList
    Accessible.description: currentIndex >= 0 && currentIndex < count ? items[currentIndex].label : ""

    Keys.onLeftPressed: select(Math.max(0, currentIndex - 1), true)
    Keys.onRightPressed: select(Math.min(count - 1, currentIndex + 1), true)
    Keys.onPressed: event => {
        if (event.key === Qt.Key_Home) {
            select(0, true)
            event.accepted = true
        } else if (event.key === Qt.Key_End) {
            select(count - 1, true)
            event.accepted = true
        }
    }

    background: Item {
        Rectangle {
            visible: tabs.pill
            anchors.fill: parent
            radius: tabs.cornerRadius
            color: Theme.sunken
            border.width: Theme.hairline
            border.color: Theme.line
        }
        Rectangle {
            visible: !tabs.pill
            anchors.bottom: parent.bottom
            width: parent.width
            height: Theme.hairline
            color: Theme.line
        }
    }

    contentItem: Item {
        id: strip
        readonly property Item currentTab: {
            strip.children.length       // re-evaluate when delegates are created
            return repeater.itemAt(tabs.shownIndex)
        }

        // Pill: raised thumb behind the current tab (controlHover, as in
        // GooseSegmented, so a hovered tab never reads as a second selection).
        Rectangle {
            visible: tabs.pill && !!parent.currentTab
            x: parent.currentTab ? parent.currentTab.x : 0
            width: parent.currentTab ? parent.currentTab.width : 0
            height: parent.height
            radius: tabs.cornerRadius - tabs.inset
            color: Theme.controlHover
            border.width: Theme.hairline
            border.color: Theme.lineStrong
            Behavior on x {
                enabled: tabs.sliding
                NumberAnimation { duration: Theme.durBase; easing.type: Theme.easeStandard }
            }
            Behavior on width {
                enabled: tabs.sliding
                NumberAnimation { duration: Theme.durBase; easing.type: Theme.easeStandard }
            }
        }

        // Underline: 2px Ember bar under the current label.
        Rectangle {
            visible: !tabs.pill && !!parent.currentTab
            x: parent.currentTab ? parent.currentTab.x + parent.currentTab.labelX : 0
            width: parent.currentTab ? parent.currentTab.labelWidth : 0
            y: parent.height - height
            height: Theme.focusWidth
            radius: height / 2
            color: Theme.accent
            Behavior on x {
                enabled: tabs.sliding
                NumberAnimation {
                    duration: Theme.durBase
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: Theme.easeEmphasized
                }
            }
            Behavior on width {
                enabled: tabs.sliding
                NumberAnimation {
                    duration: Theme.durBase
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: Theme.easeEmphasized
                }
            }
        }

        Repeater {
            id: repeater
            model: tabs.count

            AbstractButton {
                id: tab
                required property int index
                readonly property var entry: tabs.items[index]
                readonly property var slot: tabs.geometry[index] || {x: 0, width: 0}
                readonly property bool current: index === tabs.currentIndex
                readonly property bool hoverActive: !current && (hovered || index === tabs.previewIndex)
                readonly property bool pressActive: !current
                    && (pressed || (index === tabs.previewIndex && tabs.previewState === "pressed"))
                readonly property color ink: current || hoverActive ? Theme.text : Theme.textMuted
                readonly property real labelX: label.x
                readonly property real labelWidth: label.width

                objectName: entry.objectName.length > 0 ? entry.objectName
                            : tabs.objectNamePrefix.length > 0 ? tabs.objectNamePrefix + entry.id : ""
                x: slot.x
                width: slot.width
                height: strip.height
                focusPolicy: Qt.NoFocus
                hoverEnabled: true

                Accessible.role: Accessible.PageTab
                Accessible.name: entry.label
                Accessible.selectable: true
                Accessible.selected: current

                onClicked: {
                    tabs.forceActiveFocus(Qt.MouseFocusReason)
                    tabs.select(index)
                }

                background: Rectangle {
                    visible: tabs.pill
                    radius: tabs.cornerRadius - tabs.inset
                    color: tab.pressActive ? Theme.pressTint : tab.hoverActive ? Theme.hoverTint : Theme.clear
                    Behavior on color {
                        enabled: Theme.motion
                        ColorAnimation { duration: Theme.durFast }
                    }
                }

                contentItem: Item {
                    Row {
                        id: label
                        readonly property real iconPart: icon.visible ? icon.width + spacing : 0
                        x: Math.round((tab.width - width) / 2)
                        width: iconPart + labelText.width
                        height: parent.height
                        spacing: tabs.iconGap

                        // Bound to the target colour, not the animated label colour:
                        // each new colour would rasterise a new icon.
                        GooseIcon {
                            id: icon
                            visible: tab.entry.iconName.length > 0
                            anchors.verticalCenter: parent.verticalCenter
                            name: tab.entry.iconName
                            size: tabs.iconSize
                            stroke: Theme.iconStroke
                            color: tab.ink
                        }
                        Text {
                            id: labelText
                            width: Math.min(implicitWidth,
                                            Math.max(0, tab.width - 2 * tabs.tabPadding - label.iconPart))
                            height: parent.height
                            verticalAlignment: Text.AlignVCenter
                            text: tab.entry.label
                            textFormat: Text.PlainText
                            font: tabs.font
                            elide: Text.ElideRight
                            color: tab.ink
                            Behavior on color {
                                enabled: Theme.motion
                                ColorAnimation { duration: Theme.durFast }
                            }
                        }
                    }
                }
            }
        }
    }

    // Focus: underline rings the current label; pill rings the whole track.
    Item {
        id: currentLabelBox
        readonly property Item tab: tabs.contentItem ? tabs.contentItem.currentTab : null
        x: tabs.leftPadding + (tab ? tab.x + tab.labelX - Theme.s2 : 0)
        // Sits a little high so the ring clears the underline bar.
        y: Math.round((tabs.height - height) / 2) - (tabs.pill ? 0 : Theme.space(0.5))
        width: tab ? tab.labelWidth + 2 * Theme.s2 : 0
        height: Theme.controlSm - Theme.s1
    }
    GooseFocusRing {
        target: tabs.pill ? tabs : currentLabelBox
        radius: tabs.pill ? tabs.cornerRadius : Theme.radiusSm
        offset: tabs.pill ? 2 : 0
        shown: tabs.focusActive
    }
}
