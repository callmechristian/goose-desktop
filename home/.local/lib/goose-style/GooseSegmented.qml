import QtQuick
import QtQuick.Controls

// One-of-N choice: a sunken track with a raised pill that slides to the
// current segment (never an Ember fill). One tab stop; arrows, Home and End
// move the choice. Clicking or arrowing sets currentId and emits activated(id)
// (like ComboBox.currentIndex, this replaces a binding on currentId).
//   model: [{id, label, iconName?, enabled?, objectName?}] (plain strings also work)
//   size: "sm" 28 | "md" 34 | "lg" 40
//   equalWidth (default true): equal segments while all labels fit, else
//   content-proportional; false always sizes them to content.
//   iconOnly: square icon segments; labels remain the accessible names.
//   objectNamePrefix: each segment (an AbstractButton) is named prefix + id;
//   an entry's own objectName wins. Unnamed when both are empty.
// Controlled choice: drive currentId from your state with a Binding (it keeps
// following the state after a click) and write back in onActivated:
//     GooseSegmented { id: range; model: ranges; onActivated: id => state.range = id }
//     Binding { target: range; property: "currentId"; value: state.range }
// (or `Binding on currentId { value: state.range }` inside the control). If
// your state may refuse a choice, rebind instead so the pill snaps back:
//     onActivated: id => { state.request(id); currentId = Qt.binding(() => state.range) }
Control {
    id: control

    property var model: []
    property string currentId: ""
    property string size: "md"
    property bool equalWidth: true
    property bool iconOnly: false
    property string previewState: ""        // "" | "hover" | "pressed" | "focus" (on the first free segment)
    property string objectNamePrefix: ""    // segment objectName = prefix + id (an entry's objectName wins)
    signal activated(string id)

    readonly property var items: (model || []).map(entry => typeof entry === "object" && entry !== null
        ? {id: String(entry.id), label: String(entry.label || ""), iconName: String(entry.iconName || ""),
           enabled: entry.enabled !== false, objectName: String(entry.objectName || "")}
        : {id: String(entry), label: String(entry), iconName: "", enabled: true, objectName: ""})
    readonly property int currentIndex: items.findIndex(entry => entry.id === currentId)
    readonly property bool focusActive: visualFocus || previewState === "focus"
    readonly property int controlHeight: Theme.controlHeight(size)
    readonly property int cornerRadius: Theme.controlRadius(size)
    readonly property int inset: GooseMetrics.px(2)
    readonly property int segmentPadding: size === "sm" ? GooseMetrics.px(10) : size === "lg" ? Theme.s4 : Theme.s3
    readonly property int iconSize: Theme.controlIcon(size)
    readonly property int iconGap: GooseMetrics.px(6)
    readonly property int previewIndex: previewState === "hover" || previewState === "pressed"
        ? items.findIndex((entry, i) => i !== currentIndex && entry.enabled) : -1

    // Natural segment widths, then whole-pixel positions across the track.
    readonly property var naturalWidths: items.map(entry => {
        metrics.font                        // re-measure when the font changes
        const label = !iconOnly && entry.label.length > 0
        if (!label)
            return controlHeight - 2 * inset
        return Math.ceil((entry.iconName.length ? iconSize + iconGap : 0) + metrics.advanceWidth(entry.label))
               + 2 * segmentPadding
    })
    readonly property real naturalTotal: equalWidth
        ? items.length * Math.max(0, ...naturalWidths) : naturalWidths.reduce((a, b) => a + b, 0)
    readonly property var geometry: {
        // Equal segments only while every label fits; then widths follow content.
        const weights = equalWidth && availableWidth >= naturalTotal ? items.map(() => 1) : naturalWidths
        const sum = weights.reduce((a, b) => a + b, 0) || 1
        const out = []
        let acc = 0
        for (let i = 0; i < weights.length; i++) {
            const x0 = Math.round(acc * availableWidth / sum)
            acc += weights[i]
            out.push({x: x0, width: Math.round(acc * availableWidth / sum) - x0})
        }
        return out
    }

    // The pill follows shownIndex, which moves after `sliding` is set, so only
    // a change of choice animates (not the first layout or a resize).
    property int shownIndex: -1
    property bool sliding: false
    onCurrentIndexChanged: {
        sliding = Theme.motion && shownIndex >= 0 && currentIndex >= 0
        shownIndex = currentIndex
        if (sliding)
            slideEnd.restart()
    }
    Component.onCompleted: shownIndex = currentIndex

    function choose(index, fromKey) {
        if (index < 0 || index >= items.length || !items[index].enabled)
            return
        const id = items[index].id
        if (id !== currentId)
            currentId = id
        activated(id)
        // The group keeps the focus, so tell assistive tech about the new choice.
        if (fromKey && typeof Accessible.announce === "function")
            Accessible.announce(items[index].label.length ? items[index].label : items[index].iconName)
    }
    function step(direction) {
        let i = currentIndex < 0 && direction < 0 ? 0 : currentIndex
        for (let n = 0; n < items.length; n++) {
            i = (i + direction + items.length) % items.length
            if (items[i].enabled) {
                choose(i, true)
                return
            }
        }
    }

    implicitWidth: naturalTotal + leftPadding + rightPadding
    implicitHeight: controlHeight
    padding: inset
    focusPolicy: Qt.StrongFocus
    hoverEnabled: true
    opacity: enabled ? 1 : Theme.disabledOpacity
    font.family: Theme.font
    font.pixelSize: Theme.controlFont(size)
    font.weight: Theme.weightMedium

    Accessible.role: Accessible.Grouping
    Accessible.description: currentIndex >= 0 ? items[currentIndex].label : ""

    Keys.onLeftPressed: step(-1)
    Keys.onUpPressed: step(-1)
    Keys.onRightPressed: step(1)
    Keys.onDownPressed: step(1)
    Keys.onPressed: event => {
        if (event.key === Qt.Key_Home) {
            choose(items.findIndex(entry => entry.enabled), true)
            event.accepted = true
        } else if (event.key === Qt.Key_End) {
            for (let i = items.length - 1; i >= 0; i--) {
                if (items[i].enabled) {
                    choose(i, true)
                    break
                }
            }
            event.accepted = true
        }
    }

    FontMetrics {
        id: metrics
        font: control.font
    }
    Timer {
        id: slideEnd
        interval: Theme.durBase + 40
        onTriggered: control.sliding = false
    }

    background: Rectangle {
        implicitHeight: control.controlHeight
        radius: control.cornerRadius
        color: Theme.sunken
        border.width: Theme.hairline
        border.color: Theme.line
    }

    contentItem: Item {
        Rectangle {
            id: pill
            readonly property var slot: control.shownIndex >= 0 && control.shownIndex < control.geometry.length
                                        ? control.geometry[control.shownIndex] : null
            visible: slot !== null
            x: slot ? slot.x : 0
            width: slot ? slot.width : 0
            height: parent.height
            radius: control.cornerRadius - control.inset
            // controlHover, not control: a hovered segment (hoverTint over the
            // sunken track) must never read as a second selection.
            color: Theme.controlHover
            border.width: Theme.hairline
            border.color: Theme.lineStrong

            Behavior on x {
                enabled: control.sliding
                NumberAnimation { duration: Theme.durBase; easing.type: Theme.easeStandard }
            }
            Behavior on width {
                enabled: control.sliding
                NumberAnimation { duration: Theme.durBase; easing.type: Theme.easeStandard }
            }
        }

        Repeater {
            model: control.items

            AbstractButton {
                id: segment
                required property var modelData
                required property int index
                readonly property var slot: control.geometry[index] || {x: 0, width: 0}
                readonly property bool current: index === control.currentIndex
                readonly property bool showLabel: !control.iconOnly && modelData.label.length > 0
                readonly property bool hoverActive: enabled && !current && (hovered || index === control.previewIndex)
                readonly property bool pressActive: enabled && !current
                    && (pressed || (index === control.previewIndex && control.previewState === "pressed"))
                readonly property color ink: current || hoverActive ? Theme.text : Theme.textMuted
                // Padding gives way (down to 4px) before the label elides.
                readonly property real iconPart: icon.visible ? icon.width + (showLabel ? control.iconGap : 0) : 0
                readonly property real sidePad: Math.max(GooseMetrics.px(4),
                    Math.min(control.segmentPadding, (width - iconPart - (showLabel ? labelText.implicitWidth : 0)) / 2))

                objectName: modelData.objectName.length > 0 ? modelData.objectName
                            : control.objectNamePrefix.length > 0 ? control.objectNamePrefix + modelData.id : ""
                x: slot.x
                width: slot.width
                height: parent.height
                enabled: modelData.enabled && control.enabled
                opacity: modelData.enabled ? 1 : Theme.disabledOpacity
                focusPolicy: Qt.NoFocus
                hoverEnabled: true

                Accessible.role: Accessible.RadioButton
                Accessible.name: modelData.label.length ? modelData.label : modelData.iconName
                Accessible.checkable: true
                Accessible.checked: current

                onClicked: {
                    control.forceActiveFocus(Qt.MouseFocusReason)
                    control.choose(index)
                }

                background: Rectangle {
                    radius: control.cornerRadius - control.inset
                    color: segment.pressActive ? Theme.pressTint : segment.hoverActive ? Theme.hoverTint : Theme.clear

                    Behavior on color {
                        enabled: Theme.motion
                        ColorAnimation { duration: Theme.durFast }
                    }
                }

                contentItem: Item {
                    Row {
                        id: content
                        x: Math.round((parent.width - width) / 2)
                        height: parent.height
                        spacing: control.iconGap

                        GooseIcon {
                            id: icon
                            visible: segment.modelData.iconName.length > 0
                            anchors.verticalCenter: parent.verticalCenter
                            name: segment.modelData.iconName
                            size: control.iconSize
                            stroke: Theme.iconStroke
                            color: segment.ink
                        }
                        Text {
                            id: labelText
                            visible: segment.showLabel
                            width: Math.min(implicitWidth,
                                            Math.max(0, segment.width - 2 * segment.sidePad - segment.iconPart))
                            height: parent.height
                            text: segment.modelData.label
                            textFormat: Text.PlainText
                            font: control.font
                            color: segment.ink
                            verticalAlignment: Text.AlignVCenter
                            elide: Text.ElideRight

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

    GooseFocusRing {
        target: control
        radius: control.cornerRadius
        shown: control.focusActive
    }
}
