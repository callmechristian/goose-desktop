pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "style"
import "PickerModel.js" as Model

// New flow group: one scene drawn across screens. Each screen's row picks the
// workspace that shows its part; the scene starts from the draft's settings when it
// is the scene or 3D object being edited (as the old Flow tab did). The suggested
// workspaces are free ones: a screen's own workspace when it has no wallpaper of its
// own and no group, else the lowest such number. A group hides a member's own
// wallpaper (it stays saved), so the dialog says so when one is picked.
GoosePopup {
    id: dialog

    property var monitors: []               // as PickerView's
    property var flows: []                  // existing group names
    property var taken: ({})                // workspace id -> the group it is in
    property var own: []                    // workspaces with a wallpaper of their own
    property var draft: null
    property bool busy: false
    signal create(var commands, string name)

    property var slots: []                  // [{connector, label, include, workspace}]
    property string sceneId: "preset:plasma"
    property bool showProblems: false

    readonly property var scenes: Model.PRESETS.map(entry => ({id: "preset:" + entry.id, label: entry.label}))
        .concat(Model.MODELS.map(entry => ({id: "model:" + entry.id, label: "3D " + entry.label.toLowerCase()})))
    readonly property string name: nameField.text.trim()
    readonly property var chosen: slots.filter(slot => slot.include)
    readonly property string nameProblem: name.length === 0 ? "Give the group a name."
        : !/^[A-Za-z0-9_-]{1,40}$/.test(name) ? "Use up to 40 letters, numbers, - or _."
        : flows.includes(name) ? "There is already a group called " + name + "."
        : ""
    readonly property string screenProblem: {
        if (chosen.length < 2)
            return "A group needs at least two screens."
        const ids = chosen.map(slot => slot.workspace)
        if (new Set(ids).size !== ids.length)
            return "Give each screen a different workspace."
        const busyId = ids.find(id => taken[id] !== undefined)
        if (busyId !== undefined)
            return "Workspace " + busyId + " is already in " + taken[busyId] + "."
        return ""
    }
    // Chosen workspaces whose own wallpaper the group would hide.
    readonly property var hiding: chosen.map(slot => slot.workspace).filter(id => own.includes(id))
        .filter((id, index, list) => list.indexOf(id) === index).sort((a, b) => a - b)

    function reset() {
        let suggestion = "flow"
        for (let n = 2; flows.includes(suggestion); ++n)
            suggestion = "flow-" + n
        nameField.text = suggestion
        const used = new Set()
        const free = id => !used.has(id) && taken[id] === undefined && !own.includes(id)
        slots = monitors.map(monitor => {
            let id = monitor.workspace >= 1 && monitor.workspace <= 999 ? monitor.workspace : 1
            if (!free(id)) {
                id = 1
                while (!free(id) && id < 999)
                    id++
            }
            used.add(id)
            return {connector: monitor.name, label: Model.monitorTitle(monitor), include: true, workspace: id}
        })
        const d = draft
        sceneId = d && d.source === "preset" ? "preset:" + d.preset
                : d && d.source === "model" && !d.file && d.model.kind === "builtin" ? "model:" + d.model.id
                : "preset:plasma"
        showProblems = false
    }
    function setSlot(index, key, value) {
        const next = slots.slice()
        next[index] = Object.assign({}, next[index], {[key]: value})
        slots = next
    }
    function submit() {
        if (busy)
            return
        if (nameProblem || screenProblem) {
            showProblems = true
            return
        }
        const parts = sceneId.split(":"), kind = parts[0], id = parts[1]
        const commands = [["flow", "create", name, "--workspaces", chosen.map(slot => String(slot.workspace)).join(","),
                           "--outputs", chosen.map(slot => slot.connector).join(","),
                           kind === "preset" ? "--preset" : "--model-builtin", id]]
        const d = draft
        if (d && kind === "preset" && d.source === "preset" && d.preset === id && Object.keys(Model.problems(d)).length === 0)
            commands.push(["--flow", name, "ascii-options"].concat(Model.presetPairs(d, null)))
        if (d && kind === "model" && d.source === "model" && !d.file && d.model.kind === "builtin" && d.model.id === id
                && Object.keys(Model.problems(d)).length === 0)
            commands.push(["--flow", name, "model-options"].concat(Model.modelPairs(d, null)))
        close()
        create(commands, name)
    }

    modal: true
    title: "New flow group"
    subtitle: "One scene across your screens: each shows its part while the workspace you pick is on it."
    preferredWidth: GooseMetrics.px(460)
    onAboutToShow: reset()
    onSubmitted: submit()

    GooseField {
        Layout.fillWidth: true
        label: "Name"
        GooseTextField {
            id: nameField
            objectName: "flowName"
            Layout.fillWidth: true
            placeholder: "orbit"
            error: dialog.showProblems && dialog.nameProblem.length > 0
            errorText: dialog.nameProblem
        }
    }
    GooseRowGroup {
        Layout.fillWidth: true
        level: 1
        title: "Screens"
        description: "Which workspace shows the scene on each screen."
        notice: [
            GooseNotice {
                visible: dialog.showProblems && dialog.screenProblem.length > 0
                style: "inline"
                size: "sm"
                tone: "danger"
                text: dialog.screenProblem
            },
            GooseNotice {
                objectName: "flowHidesOwn"
                visible: dialog.hiding.length > 0
                style: "inline"
                size: "sm"
                text: dialog.hiding.length === 1
                    ? "Workspace " + dialog.hiding[0] + "'s own wallpaper stays saved but is hidden while it's in the group."
                    : "Workspaces " + Model.countWords(dialog.hiding.map(String))
                      + " keep their own wallpapers saved, hidden while they're in the group."
            }
        ]
        // One row per screen by index: editing a row's stepper keeps the row (and its focus).
        Repeater {
            model: dialog.slots.length
            delegate: GooseRow {
                id: slotRow
                required property int index
                readonly property var modelData: dialog.slots[index] || ({label: "", connector: "", include: false, workspace: 1})
                iconName: "monitor"
                title: modelData.label
                subtitle: modelData.connector
                subtitleLines: 1
                trailing: [
                    // With more than two screens, any two or more can share the scene.
                    GooseCheckbox {
                        visible: dialog.slots.length > 2
                        checked: slotRow.modelData.include
                        Accessible.name: "Include " + slotRow.modelData.label
                        onToggled: dialog.setSlot(slotRow.index, "include", checked)
                    },
                    GooseStepper {
                        size: "sm"
                        from: 1
                        to: 999
                        editable: true
                        value: slotRow.modelData.workspace
                        enabled: slotRow.modelData.include
                        Accessible.name: "Workspace on " + slotRow.modelData.label
                        onValueModified: dialog.setSlot(slotRow.index, "workspace", value)
                    }
                ]
            }
        }
    }
    GooseField {
        Layout.fillWidth: true
        label: "Start with"
        GooseSelect {
            Layout.fillWidth: true
            model: dialog.scenes.map(entry => entry.label)
            Accessible.name: "Start with"
            Binding on currentIndex { value: dialog.scenes.findIndex(entry => entry.id === dialog.sceneId) }
            onActivated: index => dialog.sceneId = dialog.scenes[index].id
        }
    }

    footer: [
        GooseButton { text: "Cancel"; variant: "ghost"; onClicked: dialog.close() },
        GooseButton {
            objectName: "createFlow"
            text: "Create group"
            variant: "primary"
            busy: dialog.busy
            onClicked: dialog.submit()
        }
    ]
}
