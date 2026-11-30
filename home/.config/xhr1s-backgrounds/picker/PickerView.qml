pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "style"
import "PickerModel.js" as Model

// Backgrounds: a wallpaper for each workspace, the default for the rest, and Flow
// groups that share one scene across screens.
//   sidebar  every workspace that is open, has its own wallpaper or is in a Flow
//            group (Another workspace adds any other), the default, the Flow groups
//            and Motion, each with a still of what it shows
//   stage    the target's wallpaper as a live miniature of its screen (the pointer
//            tries its effects; it moves while the window is in front), what it is
//            and where it shows
//   tabs     Wallpaper (the gallery), the source's own controls (Scene, Object,
//            Playback or Image), Color and Interaction
//   footer   Revert and Apply, while there is a draft to apply: edits stay in a draft
//            until Apply. Applying to one workspace of a two-workspace Flow group
//            ends the group, so it asks first.
// shell.qml fills the inputs and runs the requests; fixtures drive this file directly.
FocusScope {
    id: view

    // ---- Inputs
    property var config: null                // `desktop-background status --json`
    property string loadError: ""            // why the status could not be read
    property var workspaces: []              // [{id, name, monitor}] from Hyprland (regular ids)
    property var monitors: []                // [{name, model, x, y, width, height, workspace, focused}]
    property int focusedWorkspace: 0
    property string assetsDir: ""            // the built-in stills
    property bool busy: false                // shell.qml is running CLI commands
    property string busyKind: ""             // "apply" | "action"
    property string applyError: ""           // the last apply that failed (CLI message)
    property string doneText: ""             // a brief confirmation after an apply or action
    property string initialTarget: ""        // "workspace:N" | "default" | "flow:ID" | "motion"
    // Whether the window is in front of the user (shell.qml: the window is active). The stage's
    // live miniature moves only then, or under the pointer: a Hyprland window on a hidden
    // workspace stays `visible`, and the wallpaper already draws the same scene on the desktop.
    property bool seen: true

    // ---- Requests
    // kind: "apply" (the draft), "replace" (an action that replaces a target's wallpaper: the draft
    // follows the saved one afterwards) or "action" (anything else); after: a target key to show.
    signal runCommands(var commands, string label, string kind, string after)
    signal chooseFile(string kind)           // image | gif | loop | model; answered by fileChosen()
    signal chooseColor(string field, color current)                             // answered by colorChosen()
    signal retryLoad()
    signal dismissError()
    signal closeRequested()

    // ---- State
    property string page: "target"           // "target" | "motion"
    property string targetKey: ""
    property var draft: Model.emptyDraft()
    property bool edited: false              // the draft has the user's changes
    property bool resyncOnLoad: false        // take the saved wallpaper once the next status arrives
    property string tab: "wallpaper"
    property var extraWorkspaces: []
    property string pendingKey: ""           // a target waiting for the discard dialog
    property bool pendingClose: false
    property string queuedKey: ""            // a target the launcher asked for while an apply ran
    property string applyingTo: ""           // the target an apply in progress writes to
    property bool slowLoad: false
    property bool completed: false

    readonly property bool loaded: config !== null
    readonly property bool loading: config === null && loadError.length === 0
    readonly property bool narrow: width < GooseMetrics.px(760)
    readonly property int pad: narrow ? Theme.s4 : Theme.s6
    readonly property real pageWidth: Math.max(0, width - sidebar.width - 2 * pad)
    // The stage stays pinned above the tabs when the body still gets a useful height.
    readonly property bool pinned: !narrow && height >= GooseMetrics.px(620)
    // The miniature beside its description when the page has room for both.
    readonly property bool sideBySide: pageWidth >= GooseMetrics.px(600)
    // The workspace on show stays listed even once nothing else lists it (it left its group or lost
    // its own wallpaper and isn't open), so an apply never moves the page to another target.
    readonly property int shownWorkspace: {
        const match = /^workspace:([0-9]+)$/.exec(targetKey)
        return match ? Number(match[1]) : 0
    }
    // The targets change only when their content does: Hyprland updates that alter nothing shown here
    // (focus moving between screens) leave every view built on them as it is.
    readonly property string targetsJson: JSON.stringify(Model.buildTargets(config, workspaces, monitors, focusedWorkspace,
        shownWorkspace ? extraWorkspaces.concat([shownWorkspace]) : extraWorkspaces))
    readonly property var targets: JSON.parse(targetsJson)
    readonly property var target: loaded ? Model.findTarget(targets, targetKey) : null
    readonly property string shownJson: target ? JSON.stringify(target.shown) : ""
    readonly property var shown: shownJson ? JSON.parse(shownJson) : null
    readonly property var savedDraft: Model.draftFrom(shown)
    readonly property var plan: target ? Model.plan(target, target.shown, target.base, draft)
                                       : ({dirty: false, commands: [], problems: ({}), valid: true})
    readonly property bool dirty: plan.dirty
    readonly property var problems: plan.problems
    readonly property bool ascii: Model.isAscii(draft.source)
    readonly property var interaction: Model.effectiveInteraction(draft)
    readonly property var canvas: Model.canvasFor(target, monitors)
    readonly property string targetName: targetNameOf(target)
    readonly property string mode: config && config.mode ? config.mode : "visible"
    readonly property var tabs: {
        const list = [{id: "wallpaper", label: "Wallpaper"}]
        const adjust = ({preset: "Scene", model: "Object", loop: "Playback", gif: "Playback", image: "Image"})[draft.source]
        if (adjust)
            list.push({id: "adjust", label: adjust})
        list.push({id: "color", label: "Color"}, {id: "interaction", label: "Interaction"})
        return list
    }
    readonly property string shownTab: tabs.some(entry => entry.id === tab) ? tab : "wallpaper"
    // Where an invalid field lives, so the footer can point at it.
    readonly property string problemTab: {
        const keys = Object.keys(problems)
        if (keys.some(key => ["seed", "grid", "interval", "ramp", "light", "mediaInterval"].includes(key)))
            return "adjust"
        if (keys.some(key => ["shadow", "midtone", "highlight"].includes(key)))
            return "color"
        return keys.length ? "wallpaper" : ""
    }
    // What the footer says about the draft: {tone, icon, text} (text "" says nothing).
    readonly property var footerStatus: busy
        ? {tone: "neutral", icon: "", text: busyKind === "apply" ? "Applying to " + (applyingTo || targetName) + "…" : "Saving…"}
        : dirty && !plan.valid
        ? {tone: "danger", icon: "circle-alert",
           text: "Fix the setting marked in " + (tabs.find(entry => entry.id === problemTab) || {label: "Wallpaper"}).label}
        : dirty ? {tone: "neutral", icon: "circle-dot", text: "Not applied to " + targetName + " yet"}
        : doneText ? {tone: "success", icon: "circle-check", text: doneText}
        : {tone: "neutral", icon: "", text: ""}
    // The footer carries work: the draft's state, an apply or action running, or its brief result.
    readonly property bool footerShown: loaded && (dirty || busy || doneText.length > 0)
    // Whether the saved wallpaper moves on the desktop (the draft may be a still being tried).
    readonly property bool savedAnimates: Model.animates(shown)
    // Settings › Desktop › Animations as Settings labels it.
    readonly property string animationsLabel: ({subtle: "Subtle", reduced: "Reduced", off: "Off"})[Theme.motionMode] || Theme.motionMode
    // Trailing controls share one width, so sliders and choices line up.
    readonly property real controlWidth: Math.round(Math.min(GooseMetrics.px(300), body.availableWidth * (narrow ? 0.5 : 0.46)))

    // ---- Answers from shell.qml

    function fileChosen(kind, path) {
        if (!path)
            return
        let next = Model.chooseSource(draft, shown, {source: kind, file: path})
        // An imported model keeps the object controls already set (the old picker sent them with it).
        if (kind === "model" && draft.source === "model") {
            next = Model.withValue(next, "modelOptions", draft.modelOptions)
            next = Model.withValue(next, "interval", draft.interval)
        }
        setDraft(next)
        if (kind === "model")
            tab = "adjust"
    }
    function colorChosen(field, hex) { edit("grade." + field, hex) }
    function applied() {
        resyncOnLoad = true
    }

    // ---- Targets

    // A target mid-sentence: "workspace 3", "other workspaces", "workspaces 3 and 4".
    function targetNameOf(t) {
        return !t ? "" : t.kind === "workspace" ? "workspace " + t.id
             : t.kind === "default" ? "other workspaces"
             : "workspaces " + Model.countWords((t.members || []).map(String))
    }
    function initialKey() {
        if (initialTarget === "motion" || initialTarget === "default" || initialTarget.startsWith("flow:"))
            return initialTarget
        const requested = /^workspace:([1-9][0-9]{0,2})$/.exec(initialTarget)
        if (requested)
            return initialTarget
        return "workspace:" + (focusedWorkspace >= 1 && focusedWorkspace <= 999 ? focusedWorkspace : 1)
    }
    // Shows a target, asking first when the draft has changes that would be lost.
    function selectTarget(key) {
        if (key === (page === "motion" ? "motion" : targetKey))
            return
        if (edited && dirty) {
            pendingKey = key
            pendingClose = false
            discardDialog.open()
            return
        }
        switchTo(key)
    }
    function switchTo(key) {
        const workspace = /^workspace:([0-9]+)$/.exec(key)
        if (workspace && !targets.workspaces.some(entry => entry.key === key))
            extraWorkspaces = extraWorkspaces.concat([Number(workspace[1])])
        // A failed change belongs to the target it was for: Try again must not apply another's draft.
        applyError = ""
        // So does a question about it (the launcher can show another target while one waits).
        for (const dialog of [resetDialog, removeFlowDialog, endGroupDialog])
            if (dialog.visible)
                dialog.close()
        if (key === "motion") {
            page = "motion"
            return
        }
        if (!Model.findTarget(targets, key))
            key = "workspace:" + (focusedWorkspace >= 1 ? focusedWorkspace : 1)
        page = "target"
        targetKey = key
        resetDraft()
        revealTimer.restart()
    }
    // The IPC `open` call and the launcher's --workspace / --default / --flow / --motion. While
    // an apply runs, the target waits until it has finished.
    function showTarget(key) {
        if (!key)
            return
        if (!loaded) {
            initialTarget = key
            return
        }
        if (busy) {
            queuedKey = key
            return
        }
        selectTarget(key)
    }
    onBusyChanged: {
        if (!busy && queuedKey) {
            const key = queuedKey
            queuedKey = ""
            Qt.callLater(() => view.showTarget(key))
        }
    }
    function revealFocus(item) {
        if (!item || (item.focusReason !== undefined && ![Qt.TabFocusReason, Qt.BacktabFocusReason].includes(item.focusReason)))
            return
        for (const flick of [body.contentItem, targetList, motionPage.contentItem]) {
            if (!flick || !flick.contentItem)
                continue
            let parent = item.parent
            while (parent && parent !== flick.contentItem)
                parent = parent.parent
            if (!parent)
                continue
            const top = item.mapToItem(flick.contentItem, 0, 0).y, margin = Theme.s4
            if (top < flick.contentY + margin)
                flick.contentY = Math.max(0, top - margin)
            else if (top + item.height > flick.contentY + flick.height - margin)
                flick.contentY = Math.min(Math.max(0, flick.contentHeight - flick.height), top + item.height - flick.height + margin)
            return
        }
    }
    // A chosen card below the fold scrolls into view with the view starting on a section title or
    // a whole row of cards (the first one from which the card shows whole), never half a row.
    function revealChosenCard() {
        if (!pinned || shownTab !== "wallpaper")
            return
        const flick = body.contentItem
        let chosen = null
        const stops = []                     // tops of the titles and card rows, in content coordinates
        for (const section of [animatedSection, stillSection, fileSection]) {
            stops.push(section.mapToItem(flick.contentItem, 0, 0).y)
            for (let i = 0; i < section.count; ++i) {
                const card = section.cardAt(i)
                if (!card)
                    continue
                stops.push(card.mapToItem(flick.contentItem, 0, 0).y)
                if (card.selected)
                    chosen = card
            }
        }
        if (!chosen)
            return
        const margin = Theme.s4
        const bottom = chosen.mapToItem(flick.contentItem, 0, 0).y + chosen.height
        const most = Math.max(0, flick.contentHeight - flick.height)
        if (bottom <= flick.height - margin) {
            flick.contentY = 0
            return
        }
        const need = bottom - flick.height + margin
        const stop = stops.map(y => Math.max(0, y - Theme.s3)).sort((a, b) => a - b)
                          .find(y => y >= need && y <= most)
        flick.contentY = stop !== undefined ? stop : Math.min(most, need)
    }
    function confirmClose() {
        if (edited && dirty) {
            pendingKey = ""
            pendingClose = true
            discardDialog.open()
            return false
        }
        return true
    }

    // ---- Draft

    function resetDraft() {
        draft = Model.draftFrom(shown)
        edited = false
    }
    function setDraft(next) {
        draft = next
        edited = true
    }
    function edit(path, value) { setDraft(Model.withValue(draft, path, value)) }
    function revert() {
        resetDraft()
        dismissError()
    }
    function apply() {
        if (busy || !dirty || !plan.valid || plan.commands.length === 0)
            return
        // A member of a two-workspace Flow group ends the group: the other workspace changes too.
        if (target.kind === "workspace" && target.flowId && target.endsGroup) {
            endGroupDialog.ask(target, plan.commands, targetName)
            return
        }
        runApply(plan.commands, targetName)
    }
    function runApply(commands, name) {
        if (busy)
            return
        resyncOnLoad = false
        applyingTo = name
        runCommands(commands, "Applied to " + name, "apply", "")
    }
    // "Workspace 3 shares current-flow with workspace 4." and what leaving it does.
    function flowWords(t) {
        if (!t || t.kind !== "workspace" || !t.flowId)
            return ""
        const partners = (t.partners || []).map(partner => partner.id)
        return "Workspace " + t.id + " shares the flow group " + t.flowId
            + (partners.length ? " with " + (partners.length === 1 ? "workspace " : "workspaces ")
                                 + Model.countWords(partners.map(String)) : "") + "."
    }
    function chooseCard(card) {
        const choice = card.choice
        if (card.file) {
            // A chosen file card asks for another file; otherwise the saved file comes back.
            if (draft.source === choice.source || savedDraft.source !== choice.source) {
                chooseFile(card.file)
                return
            }
        }
        if (Model.cardKey(draft) === card.key)
            return
        setDraft(Model.chooseSource(draft, shown, choice))
    }
    function posterFor(d) {
        if (d.source === "still") {
            const still = Model.STILLS.find(entry => entry.id === d.still) || Model.STILLS[0]
            return assetsDir ? assetsDir + "/" + still.file : ""
        }
        return d.source === "image" ? d.file || d.path : ""
    }
    function gifFor(d) { return d.source === "gif" ? d.file || d.path : "" }
    // What a row's thumbnail sits on: the row's tint over its surface. Hover and press are the
    // kit's tint tokens; the current row's pill (12%, 15% pressed) is GooseRow's own value.
    function rowSurface(row, base) {
        const tint = row.current ? Theme.alpha(Theme.text, row.showPressed ? 0.15 : 0.12)
                   : row.showPressed ? Theme.pressTint : row.showHover ? Theme.hoverTint : Theme.clear
        return tint.a > 0 ? Theme.mix(base, Theme.alpha(tint, 1), tint.a) : base
    }
    function randomizePlasma() {
        let next = draft
        const set = (path, value) => { next = Model.withValue(next, path, value) }
        set("options.pattern", Model.PATTERNS[Math.floor(Math.random() * Model.PATTERNS.length)].id)
        set("options.scale", Math.round((0.5 + Math.random() * 2) * 20) / 20)
        set("options.complexity", 2 + Math.floor(Math.random() * 6))
        set("options.distortion", Math.round((0.15 + Math.random() * 0.7) * 20) / 20)
        set("options.contrast", Math.round((0.75 + Math.random() * 0.75) * 20) / 20)
        set("options.motion_rate", Math.round((0.5 + Math.random()) * 20) / 20)
        set("options.density", Math.round(Math.random() * 100) / 100)
        set("options.seed", String(Math.floor(Math.random() * 4294967296)))
        setDraft(next)
    }
    function resetScene() {
        let next = draft
        const defaults = draft.source === "model" ? Model.defaultModelOptions() : Model.defaultPresetOptions()
        const key = draft.source === "model" ? "modelOptions" : "options"
        next = Model.withValue(next, key, defaults)
        next = Model.withValue(next, "interval", 100)
        setDraft(next)
    }
    function setMode(id) {
        if (busy || id === mode)
            return
        runCommands([["mode", id]], "Motion saved", "action", "")
    }
    function setWorkspaceMotion(id, on) {
        if (busy)
            return
        runCommands([["--workspace", String(id), "motion", on ? "on" : "off"]],
                    on ? "Workspace " + id + " animates again" : "Workspace " + id + " holds still", "action", "")
    }

    // After the bindings that read `config` (loaded, targets, target) have caught up: a change
    // handler runs before them, so it must not read them.
    onConfigChanged: Qt.callLater(configArrived)
    function configArrived() {
        if (!loaded || !completed)
            return
        if (targetKey === "" && page === "target") {
            switchTo(initialKey())
            return
        }
        if (page === "target" && !Model.findTarget(targets, targetKey)) {
            switchTo("workspace:" + (focusedWorkspace >= 1 ? focusedWorkspace : 1))
            return
        }
        if (resyncOnLoad || !edited) {
            resyncOnLoad = false
            resetDraft()
        }
    }
    Component.onCompleted: {
        completed = true
        if (loaded)
            switchTo(initialKey())
    }

    Keys.onEscapePressed: event => {
        if (confirmClose())
            closeRequested()
        event.accepted = true
    }

    // After a target opens and the gallery has laid out, bring its chosen card into view.
    Timer {
        id: revealTimer
        interval: 60
        onTriggered: view.revealChosenCard()
    }
    // Skeletons only when the status is slow, so a quick start never flashes them.
    Timer {
        interval: 300
        running: view.loading
        onTriggered: view.slowLoad = true
    }

    // ---- Pieces

    // A still of a saved wallpaper: sidebar rows.
    component Thumb: ScenePreview {
        id: thumb
        required property var wall
        // Redrawn only when the wallpaper itself changes, not when its list is rebuilt.
        readonly property string wallJson: JSON.stringify(wall || null)
        readonly property var thumbDraft: Model.draftFrom(JSON.parse(wallJson))
        implicitWidth: GooseMetrics.px(48)
        implicitHeight: GooseMetrics.px(27)
        width: implicitWidth
        height: implicitHeight
        radius: Theme.radiusXs
        canvasWidth: 640
        canvasHeight: 360
        animation: Model.previewAnimation(thumbDraft)
        grade: Model.previewGrade(thumbDraft)
        posterPath: view.posterFor(thumbDraft)
        stillsDir: view.assetsDir
        gifPath: view.gifFor(thumbDraft)
        mediaInterval: thumbDraft.mediaInterval || 0
    }
    // The sidebar's dashed box for rows that add something.
    component AddBox: Rectangle {
        property string iconName: "plus"
        implicitWidth: GooseMetrics.px(48)
        implicitHeight: GooseMetrics.px(27)
        width: implicitWidth
        height: implicitHeight
        radius: Theme.radiusXs
        color: Theme.clear
        border.width: Theme.hairline
        border.color: Theme.lineStrong
        GooseIcon {
            anchors.centerIn: parent
            name: parent.iconName
            size: Theme.iconSm
            stroke: Theme.iconStroke
            color: Theme.textMuted
        }
    }
    component TargetRow: GooseRow {
        id: targetRow
        required property int index
        property bool shared: false
        readonly property var modelData: (shared ? view.targets.shared : view.targets.workspaces)[index]
                                         || ({key: "", title: "", subtitle: "", where: "", shown: null, paused: false})
        // A workspace whose motion is paused says so: "why isn't it moving" starts here.
        readonly property bool held: !!modelData.paused && Model.animates(modelData.shown)
        objectName: "target-" + modelData.key
        title: modelData.title
        subtitle: modelData.subtitle + (held ? " · paused" : "")
        subtitleLines: 1
        clickable: true
        chevron: false
        enabled: !view.busy
        current: view.page === "target" && view.targetKey === modelData.key
        Accessible.description: subtitle + (modelData.where ? ". " + modelData.where : "")
        onClicked: view.selectTarget(modelData.key)
        leading: Thumb {
            wall: targetRow.modelData.shown
            capColor: view.rowSurface(targetRow, Theme.surface)
        }
    }
    // A setting with a slider; `toValue` maps the slider back to the draft's units.
    component SliderRow: GooseRow {
        id: sliderRow
        property string path
        property real amount
        property real from: 0
        property real to: 1
        property real stepSize: 0.05
        property var format: v => v.toFixed(2)
        property var toValue: v => v
        trailing: GooseSlider {
            Layout.preferredWidth: view.controlWidth
            from: sliderRow.from
            to: sliderRow.to
            stepSize: sliderRow.stepSize
            snapMode: Slider.SnapAlways
            value: sliderRow.amount
            showValue: true
            valueWidth: GooseMetrics.px(56)
            valueText: sliderRow.format(value)
            enabled: !view.busy
            Accessible.name: sliderRow.title
            onMoved: view.edit(sliderRow.path, sliderRow.toValue(value))
        }
    }
    // A setting with a segmented choice (a select when narrow).
    component ChoiceRow: GooseRow {
        id: choiceRow
        property string path
        property var options: []
        property string currentId
        property string choiceName: title
        signal picked(string id)
        trailing: GooseChoice {
            Layout.preferredWidth: view.controlWidth
            size: "sm"
            compact: view.narrow
            model: choiceRow.options
            currentId: choiceRow.currentId
            enabled: !view.busy
            Accessible.name: choiceRow.choiceName
            onActivated: id => {
                if (choiceRow.path)
                    view.edit(choiceRow.path, id)
                choiceRow.picked(id)
            }
        }
    }
    // A setting with a drop-down.
    component SelectRow: GooseRow {
        id: selectRow
        property string path
        property var options: []
        property string currentId
        trailing: GooseSelect {
            id: select
            Layout.preferredWidth: view.controlWidth
            size: "sm"
            model: selectRow.options.map(entry => entry.label)
            enabled: !view.busy
            Accessible.name: selectRow.title
            Binding on currentIndex { value: selectRow.options.findIndex(entry => entry.id === selectRow.currentId) }
            onActivated: index => view.edit(selectRow.path, selectRow.options[index].id)
        }
    }
    // A tone of the color grade: a swatch that opens the color chooser, and its hex value.
    component ColorRow: GooseRow {
        id: colorRow
        property string field
        readonly property string hex: String(view.draft.grade[field] || "")
        readonly property string problem: view.problems[field] || ""
        subtitle: problem
        trailing: [
            AbstractButton {
                id: swatch
                implicitWidth: Theme.controlSm
                implicitHeight: Theme.controlSm
                focusPolicy: Qt.StrongFocus
                enabled: !view.busy
                Accessible.role: Accessible.Button
                Accessible.name: "Choose the " + colorRow.title.toLowerCase() + " color"
                onClicked: view.chooseColor(colorRow.field, Model.hexOr(colorRow.hex, Model.defaultGrade()[colorRow.field]))
                Keys.onReturnPressed: swatch.clicked()
                Keys.onEnterPressed: swatch.clicked()
                background: Rectangle {
                    radius: Theme.radiusSm
                    color: Model.hexOr(colorRow.hex, Model.defaultGrade()[colorRow.field])
                    border.width: Theme.hairline
                    border.color: swatch.hovered ? Theme.lineHoverStrong : Theme.lineControl
                    GooseFocusRing { target: parent; radius: Theme.radiusSm; shown: swatch.visualFocus }
                }
            },
            GooseTextField {
                Layout.preferredWidth: GooseMetrics.px(104)
                size: "sm"
                mono: true
                text: colorRow.hex
                error: colorRow.problem.length > 0
                enabled: !view.busy
                Accessible.name: colorRow.title + " color"
                onTextEdited: view.edit("grade." + colorRow.field, text)
            }
        ]
    }
    // Frame rate, glyph size and grid, shared by scenes and 3D objects.
    component RenderingGroup: GooseRowGroup {
        id: rendering
        required property string key                  // "options" | "modelOptions"
        readonly property var options: view.draft[key]
        readonly property int maxCells: key === "modelOptions" || view.draft.preset === "plasma"
                                        || view.draft.preset === "flow-field" ? 12000 : 20000
        readonly property bool customRate: !Model.FRAME_STOPS.some(stop => stop.ms === view.draft.interval)
        title: "Rendering"
        description: "Fewer frames and a smaller grid use less power."
        notice: GooseNotice {
            visible: rendering.options.font_px >= 24 && (rendering.options.grid.mode === "high" || rendering.options.grid.mode === "custom")
                     && !rendering.options.legacyGrid
            style: "inline"
            size: "sm"
            tone: "warning"
            text: "Large glyphs can overlap their neighbours at this grid size. Check the preview."
        }
        GooseRow {
            title: "Frame rate"
            subtitle: rendering.customRate ? "" : "How often the scene redraws"
            trailing: GooseSelect {
                Layout.preferredWidth: view.controlWidth
                size: "sm"
                model: Model.FRAME_STOPS.map(stop => stop.label).concat(["Custom"])
                enabled: !view.busy
                Accessible.name: "Frame rate"
                Binding on currentIndex {
                    value: rendering.customRate ? Model.FRAME_STOPS.length
                                                : Model.FRAME_STOPS.findIndex(stop => stop.ms === view.draft.interval)
                }
                onActivated: index => view.edit("interval", index < Model.FRAME_STOPS.length ? Model.FRAME_STOPS[index].ms
                                                                                             : 150)
            }
        }
        GooseRow {
            visible: rendering.customRate
            title: "Interval"
            subtitle: view.problems.interval || "Milliseconds between frames, 84–60000"
            trailing: GooseStepper {
                size: "sm"
                from: 84
                to: 60000
                stepSize: 10
                editable: true
                value: view.draft.interval
                enabled: !view.busy
                Accessible.name: "Frame interval in milliseconds"
                onValueModified: view.edit("interval", value)
            }
        }
        GooseRow {
            title: "Glyph size"
            subtitle: "In pixels; the grid keeps its cell count"
            trailing: GooseStepper {
                size: "sm"
                from: 8
                to: 48
                editable: true
                value: rendering.options.font_px
                enabled: !view.busy
                Accessible.name: "Glyph size in pixels"
                onValueModified: view.edit(rendering.key + ".font_px", value)
            }
        }
        ChoiceRow {
            title: "Grid"
            subtitle: rendering.options.legacyGrid ? "Sized by the glyphs, as before; choose one to change it"
                      : "How many characters fill the screen"
            options: Model.GRID_MODES
            currentId: rendering.options.legacyGrid ? "" : rendering.options.grid.mode
            path: rendering.key + ".grid.mode"
        }
        GooseRow {
            visible: !rendering.options.legacyGrid && rendering.options.grid.mode === "custom"
            title: "Columns and rows"
            subtitle: view.problems.grid || ("At most " + rendering.maxCells + " cells")
            trailing: [
                GooseStepper {
                    size: "sm"
                    from: 16
                    to: 340
                    editable: true
                    value: rendering.options.grid.cols
                    enabled: !view.busy
                    Accessible.name: "Columns"
                    onValueModified: view.edit(rendering.key + ".grid.cols", value)
                },
                GooseStepper {
                    size: "sm"
                    from: 8
                    to: 130
                    editable: true
                    value: rendering.options.grid.rows
                    enabled: !view.busy
                    Accessible.name: "Rows"
                    onValueModified: view.edit(rendering.key + ".grid.rows", value)
                }
            ]
        }
    }
    component GallerySection: ColumnLayout {
        id: section
        required property string sectionId
        property alias title: header.title
        property alias description: header.description
        readonly property var cards: Model.galleryCards().filter(card => card.section === sectionId)
        readonly property int columns: Math.max(2, Math.floor((width + Theme.s3) / (GooseMetrics.px(150) + Theme.s3)))
        readonly property real cardWidth: Math.floor((width - (columns - 1) * Theme.s3) / columns)
        readonly property int count: cardRepeater.count
        function cardAt(index) { return cardRepeater.itemAt(index) }
        Layout.fillWidth: true
        spacing: Theme.s3
        GooseRowGroup {
            id: header
            Layout.fillWidth: true
        }
        Flow {
            Layout.fillWidth: true
            spacing: Theme.s3
            Repeater {
                id: cardRepeater
                model: section.cards
                delegate: WallpaperCard {
                    id: card
                    required property var modelData
                    readonly property bool chosen: Model.cardKey(view.draft) === modelData.key
                    readonly property var shownDraft: chosen ? view.draft
                        : Model.cardKey(view.savedDraft) === modelData.key ? view.savedDraft
                        : Model.choiceDraft(modelData.choice)
                    objectName: "card-" + modelData.key
                    width: section.cardWidth
                    text: modelData.title
                    caption: modelData.file && (chosen || inUse) ? Model.draftLabel(shownDraft) : modelData.caption
                    selected: chosen
                    inUse: Model.cardKey(view.savedDraft) === modelData.key && !chosen
                    placeholderIcon: modelData.file && Model.needsFile(shownDraft) ? modelData.icon : ""
                    enabled: !view.busy
                    focusPolicy: chosen ? Qt.StrongFocus : Qt.ClickFocus
                    onClicked: view.chooseCard(modelData)
                    Keys.onLeftPressed: gallery.move(this, -1, 0)
                    Keys.onRightPressed: gallery.move(this, 1, 0)
                    Keys.onUpPressed: gallery.move(this, 0, -1)
                    Keys.onDownPressed: gallery.move(this, 0, 1)
                    ScenePreview {
                        anchors.fill: parent
                        canvasWidth: 640
                        canvasHeight: 360
                        live: card.hoverActive
                        animation: Model.previewAnimation(card.shownDraft)
                        grade: Model.previewGrade(card.shownDraft)
                        posterPath: view.posterFor(card.shownDraft)
                        stillsDir: view.assetsDir
                        gifPath: view.gifFor(card.shownDraft)
                        mediaInterval: card.shownDraft.mediaInterval || 0
                    }
                }
            }
        }
    }

    // ---- Layout

    Rectangle {
        anchors.fill: parent
        color: Theme.bg
    }
    Rectangle {
        id: sidebar
        visible: !view.narrow
        width: visible ? GooseMetrics.px(264) : 0
        height: parent.height
        color: Theme.surface

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: Theme.s3
            spacing: 0

            // The mark and the app's name, on the rows' icon and title lines.
            RowLayout {
                Layout.fillWidth: true
                Layout.preferredHeight: Theme.controlMd
                Layout.leftMargin: Theme.s3
                Layout.bottomMargin: Theme.s1
                spacing: Theme.s2
                GooseIcon {
                    name: "goose"                    // GoOSe app headers carry the OS mark
                    size: Theme.iconMd
                    stroke: Theme.iconStroke
                    color: Theme.text
                }
                Text {
                    Layout.fillWidth: true
                    text: "Backgrounds"
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    color: Theme.text
                    font.family: Theme.font
                    font.pixelSize: Theme.fontHeading
                    font.weight: Theme.weightSemibold
                    font.letterSpacing: Theme.trackingTight
                }
            }

            Flickable {
                id: targetList
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                contentWidth: width
                contentHeight: targetColumn.implicitHeight
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: GooseScrollBar {}

                Column {
                    id: targetColumn
                    // Read by GooseRow: a quiet list (rounded hover rows, no separators).
                    readonly property bool gooseRowInset: true
                    readonly property real gooseGroupRadius: Theme.radiusLg
                    width: targetList.width
                    visible: view.loaded

                    GooseSectionHeader {
                        width: parent.width
                        style: "label"
                        first: true
                        title: "Workspaces"
                    }
                    Repeater {
                        model: view.targets.workspaces.length
                        delegate: TargetRow {}
                    }
                    GooseRow {
                        objectName: "addWorkspace"
                        title: "Another workspace"
                        subtitle: "Pick any number"
                        subtitleLines: 1
                        clickable: true
                        chevron: false
                        enabled: !view.busy
                        onClicked: addWorkspace.open()
                        leading: AddBox {}
                    }
                    GooseSectionHeader {
                        width: parent.width
                        style: "label"
                        title: "Shared"
                    }
                    Repeater {
                        model: view.targets.shared.length
                        delegate: TargetRow { shared: true }
                    }
                    GooseRow {
                        objectName: "newFlow"
                        title: "New flow group"
                        // A disabled row gets no hover, so the reason is in its text.
                        subtitle: view.monitors.length >= 2 ? "Across your screens" : "Needs two screens"
                        subtitleLines: 1
                        clickable: true
                        chevron: false
                        enabled: !view.busy && view.monitors.length >= 2
                        onClicked: flowDialog.open()
                        leading: AddBox {}
                    }
                }
                // Loading: rows shaped like the list.
                Column {
                    visible: view.loading && view.slowLoad
                    width: targetList.width
                    topPadding: Theme.s3
                    spacing: Theme.s3
                    Repeater {
                        model: [110, 98, 86, 74]
                        delegate: Row {
                            id: skeletonRow
                            required property int modelData
                            x: Theme.s3
                            spacing: Theme.s3
                            GooseSkeleton { width: GooseMetrics.px(48); height: GooseMetrics.px(27) }
                            Column {
                                spacing: Theme.s2
                                GooseSkeleton { width: GooseMetrics.px(skeletonRow.modelData); height: Theme.s3 }
                                GooseSkeleton { width: GooseMetrics.px(72); height: Theme.space(2.5) }
                            }
                        }
                    }
                }
            }

            Column {
                Layout.fillWidth: true
                Layout.topMargin: Theme.s2
                readonly property bool gooseRowInset: true
                readonly property real gooseGroupRadius: Theme.radiusLg
                GooseRow {
                    objectName: "target-motion"
                    title: "Motion"
                    // Unknown until the settings are read: say nothing rather than guess.
                    subtitle: view.loaded ? (Model.MODES.find(entry => entry.id === view.mode) || {short: ""}).short : ""
                    subtitleLines: 1
                    clickable: true
                    chevron: false
                    enabled: view.loaded && !view.busy
                    current: view.page === "motion"
                    onClicked: view.selectTarget("motion")
                    // Wallpaper motion (as in Settings); `sparkles` is Settings' Animations.
                    leading: AddBox { iconName: "circle-play"; border.color: Theme.line }
                }
            }
        }
    }

    Item {
        id: content
        x: sidebar.width
        width: parent.width - x
        height: parent.height

        // A failed status read replaces the page.
        GooseEmptyState {
            anchors.centerIn: parent
            width: Math.min(parent.width - 2 * view.pad, GooseMetrics.px(420))
            visible: view.loadError.length > 0 && !view.loaded
            tone: "danger"
            iconName: "circle-alert"
            title: "Can't read your backgrounds"
            body: view.loadError
            actionText: "Try again"
            actionIconName: "refresh-cw"
            onActionTriggered: view.retryLoad()
        }

        ColumnLayout {
            id: targetPage
            visible: view.page === "target" && !(view.loadError.length > 0 && !view.loaded)
            anchors.fill: parent
            anchors.leftMargin: view.pad
            anchors.rightMargin: view.pad
            anchors.topMargin: view.narrow ? Theme.s3 : Theme.s5
            spacing: 0

            // Narrow: the sidebar becomes a select, with Motion and adding beside it.
            RowLayout {
                visible: view.narrow
                Layout.fillWidth: true
                Layout.bottomMargin: Theme.s3
                spacing: Theme.s2
                GooseSelect {
                    id: targetSelect
                    readonly property var entries: view.targets.workspaces.concat(view.targets.shared)
                    Layout.fillWidth: true
                    objectName: "targetSelect"
                    iconName: "layers"
                    model: entries.map(entry => entry.title)
                    enabled: view.loaded && !view.busy
                    Accessible.name: "Where the wallpaper goes"
                    Binding on currentIndex { value: targetSelect.entries.findIndex(entry => entry.key === view.targetKey) }
                    onActivated: index => view.selectTarget(entries[index].key)
                }
                GooseIconButton {
                    id: addButton
                    objectName: "addMenuButton"
                    iconName: "plus"
                    hint: "Add"
                    enabled: view.loaded && !view.busy
                    onClicked: addMenu.popup(addButton, 0, addButton.height + Theme.s1)
                    GooseMenu {
                        id: addMenu
                        GooseMenuItem {
                            text: "Another workspace…"
                            iconName: "layers"
                            onTriggered: addWorkspace.open()
                        }
                        GooseMenuItem {
                            // A disabled item gets no hover, so the reason is in its text.
                            text: view.monitors.length >= 2 ? "New flow group…" : "New flow group needs two screens"
                            iconName: "link"
                            enabled: view.monitors.length >= 2
                            onTriggered: flowDialog.open()
                        }
                    }
                }
                GooseIconButton {
                    iconName: "circle-play"
                    hint: "Motion"
                    enabled: view.loaded && !view.busy
                    onClicked: view.selectTarget("motion")
                }
            }

            // The stage and the tabs stay in view while there is room; in a narrow or short
            // window they scroll with the page instead (stageBlock moves between the slots).
            Item {
                id: pinnedSlot
                Layout.fillWidth: true
                visible: view.pinned
                implicitHeight: view.pinned ? stageBlock.implicitHeight : 0
            }

            ScrollView {
                id: body
                Layout.fillWidth: true
                Layout.fillHeight: true
                // A few pixels past the content edge on each side, so focus rings never clip.
                Layout.leftMargin: -Theme.s1
                Layout.rightMargin: -Theme.s1
                contentWidth: availableWidth
                ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
                ScrollBar.vertical: GooseScrollBar {
                    parent: body
                    x: body.width - width
                    y: body.topPadding
                    height: body.availableHeight
                }

                Item {
                    width: body.availableWidth
                    implicitHeight: pages.y + (pages.visible ? pages.implicitHeight : 0) + Theme.s6

                    Item {
                        id: inlineSlot
                        x: Theme.s1
                        width: parent.width - 2 * Theme.s1
                        height: view.pinned ? 0 : stageBlock.implicitHeight
                    }
                    ColumnLayout {
                        id: pages
                        x: Theme.s1
                        y: inlineSlot.height + Theme.s4
                        width: parent.width - 2 * Theme.s1
                        visible: view.loaded
                        spacing: Theme.s6

                        // ---- Wallpaper: the gallery.
                        ColumnLayout {
                            id: gallery
                            visible: view.shownTab === "wallpaper"
                            Layout.fillWidth: true
                            spacing: Theme.s6
                            // Arrow keys move between cards: left and right in reading order, up and
                            // down by column, into the next section's nearest card.
                            function move(card, dx, dy) {
                                const sections = [animatedSection, stillSection, fileSection]
                                const all = []
                                for (const section of sections)
                                    for (let i = 0; i < section.count; ++i)
                                        all.push({card: section.cardAt(i), section: section, index: i})
                                const at = all.findIndex(entry => entry.card === card)
                                if (at < 0)
                                    return
                                let next = at + dx
                                if (dy !== 0) {
                                    const here = all[at], columns = here.section.columns
                                    const within = here.index + dy * columns
                                    if (within >= 0 && within < here.section.count) {
                                        next = at + dy * columns
                                    } else {
                                        const other = sections[sections.indexOf(here.section) + dy]
                                        if (!other)
                                            return
                                        const row = dy > 0 ? 0 : Math.ceil(other.count / other.columns) - 1
                                        const target = other.cardAt(Math.min(other.count - 1, row * other.columns + here.index % columns))
                                        next = all.findIndex(entry => entry.card === target)
                                    }
                                }
                                if (next >= 0 && next < all.length)
                                    all[next].card.forceActiveFocus(Qt.TabFocusReason)
                            }

                            GallerySection {
                                id: animatedSection
                                sectionId: "animated"
                                title: "Animated"
                                description: "Scenes drawn in text characters, live on your desktop."
                            }
                            GallerySection {
                                id: stillSection
                                sectionId: "stills"
                                title: "Stills"
                            }
                            GallerySection {
                                id: fileSection
                                sectionId: "files"
                                title: "Your files"
                                description: "Pictures and animations from this computer. They're prepared for the desktop when you apply them."
                            }
                            GooseNotice {
                                Layout.fillWidth: true
                                visible: !!view.problems.file
                                style: "inline"
                                tone: "warning"
                                text: "Choose a file for this wallpaper, or pick another one."
                            }
                        }

                        // ---- Scene: a generated ASCII scene.
                        ColumnLayout {
                            visible: view.shownTab === "adjust" && view.draft.source === "preset"
                            Layout.fillWidth: true
                            spacing: Theme.s6

                            GooseRowGroup {
                                Layout.fillWidth: true
                                title: Model.label(Model.PRESETS, view.draft.preset)
                                description: "Changes show in the preview right away and apply with Apply."
                                headerTrailing: [
                                    GooseButton {
                                        visible: view.draft.preset === "plasma"
                                        size: "sm"
                                        variant: "ghost"
                                        text: "Randomize"
                                        iconName: "wand-sparkles"
                                        enabled: !view.busy
                                        onClicked: view.randomizePlasma()
                                    },
                                    GooseButton {
                                        size: "sm"
                                        variant: "ghost"
                                        text: "Reset"
                                        iconName: "rotate-ccw"
                                        enabled: !view.busy
                                        onClicked: view.resetScene()
                                    }
                                ]
                                SelectRow {
                                    title: "Palette"
                                    options: Model.PALETTES
                                    currentId: view.draft.options.palette
                                    path: "options.palette"
                                }
                                SliderRow {
                                    title: "Speed"
                                    path: "options.motion_rate"
                                    amount: view.draft.options.motion_rate
                                    from: 0
                                    to: 4
                                    format: v => v === 0 ? "Still" : v.toFixed(2) + "×"
                                }
                                SliderRow {
                                    title: "Coverage"
                                    path: "options.density"
                                    amount: view.draft.options.density * 100
                                    from: 0
                                    to: 100
                                    stepSize: 1
                                    format: v => Math.round(v) + "%"
                                    toValue: v => Math.round(v) / 100
                                }
                                SelectRow {
                                    visible: view.draft.preset === "plasma"
                                    title: "Pattern"
                                    options: Model.PATTERNS
                                    currentId: view.draft.options.pattern
                                    path: "options.pattern"
                                }
                                ChoiceRow {
                                    visible: view.draft.preset === "plasma"
                                    title: "Characters"
                                    options: Model.CHARSETS
                                    currentId: view.draft.options.charset
                                    path: "options.charset"
                                }
                                SliderRow {
                                    visible: view.draft.preset === "plasma"
                                    title: "Scale"
                                    path: "options.scale"
                                    amount: view.draft.options.scale
                                    from: 0.25
                                    to: 3
                                    format: v => v.toFixed(2) + "×"
                                }
                                SliderRow {
                                    visible: view.draft.preset === "plasma"
                                    title: "Complexity"
                                    path: "options.complexity"
                                    amount: view.draft.options.complexity
                                    from: 1
                                    to: 8
                                    stepSize: 1
                                    format: v => String(Math.round(v))
                                    toValue: v => Math.round(v)
                                }
                                SliderRow {
                                    visible: view.draft.preset === "plasma"
                                    title: "Distortion"
                                    path: "options.distortion"
                                    amount: view.draft.options.distortion
                                    format: v => Math.round(v * 100) + "%"
                                }
                                SliderRow {
                                    visible: view.draft.preset === "plasma"
                                    title: "Pattern contrast"
                                    path: "options.contrast"
                                    amount: view.draft.options.contrast
                                    from: 0.5
                                    to: 2
                                    format: v => v.toFixed(2)
                                }
                                GooseRow {
                                    title: "Seed"
                                    subtitle: view.problems.seed || "The same seed draws the same scene"
                                    trailing: [
                                        GooseTextField {
                                            Layout.preferredWidth: GooseMetrics.px(128)
                                            size: "sm"
                                            mono: true
                                            text: view.draft.options.seed
                                            error: !!view.problems.seed
                                            enabled: !view.busy
                                            inputMethodHints: Qt.ImhDigitsOnly
                                            Accessible.name: "Seed"
                                            onTextEdited: view.edit("options.seed", text.trim())
                                        },
                                        GooseIconButton {
                                            size: "sm"
                                            iconName: "refresh-cw"
                                            hint: "New seed"
                                            enabled: !view.busy
                                            onClicked: view.edit("options.seed", String(Math.floor(Math.random() * 4294967296)))
                                        }
                                    ]
                                }
                            }
                            RenderingGroup {
                                Layout.fillWidth: true
                                key: "options"
                            }
                        }

                        // ---- Object: a 3D object drawn in characters.
                        ColumnLayout {
                            visible: view.shownTab === "adjust" && view.draft.source === "model"
                            Layout.fillWidth: true
                            spacing: Theme.s6

                            GooseRowGroup {
                                Layout.fillWidth: true
                                title: "3D object"
                                description: "Drag the preview to turn the object."
                                headerTrailing: GooseButton {
                                    size: "sm"
                                    variant: "ghost"
                                    text: "Reset"
                                    iconName: "rotate-ccw"
                                    enabled: !view.busy
                                    onClicked: view.resetScene()
                                }
                                ChoiceRow {
                                    title: "Object"
                                    subtitle: view.draft.file ? "Importing " + Model.basename(view.draft.file)
                                        : view.draft.model.kind === "prepared" ? "Your imported model is shown" : ""
                                    options: Model.MODELS
                                    currentId: view.draft.file || view.draft.model.kind !== "builtin" ? "" : view.draft.model.id
                                    // A built-in object replaces an imported one.
                                    onPicked: id => view.setDraft(Model.chooseModel(view.draft, view.shown, id))
                                }
                                GooseRow {
                                    title: "Your own model"
                                    subtitle: view.draft.file || (view.draft.model.kind === "prepared" ? view.draft.model.path
                                                                                                        : "OBJ, STL, glTF or GLB")
                                    subtitleElide: Text.ElideMiddle
                                    trailing: GooseButton {
                                        objectName: "importModel"
                                        size: "sm"
                                        text: "Import…"
                                        iconName: "upload"
                                        enabled: !view.busy
                                        onClicked: view.chooseFile("model")
                                    }
                                }
                                SliderRow {
                                    title: "Spin"
                                    subtitle: "Below zero turns the other way"
                                    path: "modelOptions.spin_deg_s"
                                    amount: view.draft.modelOptions.spin_deg_s
                                    from: -30
                                    to: 30
                                    stepSize: 1
                                    format: v => v === 0 ? "Still" : Math.round(v) + "°/s"
                                }
                                SelectRow {
                                    title: "Spin axis"
                                    options: Model.SPIN_AXES
                                    currentId: view.draft.modelOptions.spin_axis
                                    path: "modelOptions.spin_axis"
                                }
                                SliderRow {
                                    title: "Yaw"
                                    path: "modelOptions.yaw_deg"
                                    amount: view.draft.modelOptions.yaw_deg
                                    from: -180
                                    to: 180
                                    stepSize: 1
                                    format: v => Math.round(v) + "°"
                                }
                                SliderRow {
                                    title: "Tilt"
                                    path: "modelOptions.tilt_deg"
                                    amount: view.draft.modelOptions.tilt_deg
                                    from: -89
                                    to: 89
                                    stepSize: 1
                                    format: v => Math.round(v) + "°"
                                }
                                SliderRow {
                                    title: "Roll"
                                    path: "modelOptions.roll_deg"
                                    amount: view.draft.modelOptions.roll_deg
                                    from: -180
                                    to: 180
                                    stepSize: 1
                                    format: v => Math.round(v) + "°"
                                }
                                SliderRow {
                                    title: "Zoom"
                                    path: "modelOptions.zoom"
                                    amount: view.draft.modelOptions.zoom
                                    from: 0.5
                                    to: 2
                                    format: v => v.toFixed(2) + "×"
                                }
                            }
                            GooseRowGroup {
                                Layout.fillWidth: true
                                title: "Light and characters"
                                notice: GooseNotice {
                                    visible: !!view.problems.light
                                    style: "inline"
                                    size: "sm"
                                    tone: "danger"
                                    text: view.problems.light || ""
                                }
                                SliderRow {
                                    title: "Light from the side"
                                    path: "modelOptions.light_x"
                                    amount: view.draft.modelOptions.light_x
                                    from: -1
                                    to: 1
                                    stepSize: 0.01
                                }
                                SliderRow {
                                    title: "Light from above"
                                    path: "modelOptions.light_y"
                                    amount: view.draft.modelOptions.light_y
                                    from: -1
                                    to: 1
                                    stepSize: 0.01
                                }
                                SliderRow {
                                    title: "Light from the front"
                                    path: "modelOptions.light_z"
                                    amount: view.draft.modelOptions.light_z
                                    from: -1
                                    to: 1
                                    stepSize: 0.01
                                }
                                GooseRow {
                                    title: "Character ramp"
                                    subtitle: view.problems.ramp || "Darkest to brightest, 2–16 characters"
                                    trailing: GooseTextField {
                                        Layout.preferredWidth: view.controlWidth
                                        size: "sm"
                                        mono: true
                                        text: view.draft.modelOptions.ramp
                                        error: !!view.problems.ramp
                                        enabled: !view.busy
                                        Accessible.name: "Character ramp"
                                        onTextEdited: view.edit("modelOptions.ramp", text)
                                    }
                                }
                                SelectRow {
                                    title: "Palette"
                                    options: Model.PALETTES
                                    currentId: view.draft.modelOptions.palette
                                    path: "modelOptions.palette"
                                }
                            }
                            RenderingGroup {
                                Layout.fillWidth: true
                                key: "modelOptions"
                            }
                        }

                        // ---- Playback / Image: a file of the user's.
                        ColumnLayout {
                            visible: view.shownTab === "adjust" && (view.draft.source === "gif" || view.draft.source === "loop"
                                                                    || view.draft.source === "image")
                            Layout.fillWidth: true
                            spacing: Theme.s6

                            GooseRowGroup {
                                Layout.fillWidth: true
                                title: "File"
                                GooseRow {
                                    iconName: view.draft.source === "gif" ? "film" : view.draft.source === "loop" ? "file-code" : "image"
                                    title: Model.draftLabel(view.draft) || "No file yet"
                                    subtitle: view.draft.file ? view.draft.file + " · applies with Apply" : view.draft.path
                                    subtitleElide: Text.ElideMiddle
                                    trailing: GooseButton {
                                        size: "sm"
                                        text: "Choose another…"
                                        iconName: "folder-open"
                                        enabled: !view.busy
                                        onClicked: view.chooseFile(view.draft.source)
                                    }
                                }
                                GooseRow {
                                    readonly property string info: view.draft.source === "loop"
                                        ? (hero.gridStatus.sourceLoaded ? hero.gridStatus.cols + " × " + hero.gridStatus.rows + " cells" : "")
                                        : hero.pixelSize.width > 0 ? hero.pixelSize.width + " × " + hero.pixelSize.height + " pixels" : ""
                                    visible: info.length > 0
                                    iconName: view.draft.source === "loop" ? "grid-2x2" : "maximize-2"
                                    title: view.draft.source === "loop" ? "Grid" : "Size"
                                    value: info
                                }
                            }
                            GooseRowGroup {
                                Layout.fillWidth: true
                                visible: view.draft.source === "gif" || view.draft.source === "loop"
                                title: "Playback"
                                description: "A fixed rate steps one frame of the file per interval; its own timing uses the file's delays."
                                GooseRow {
                                    id: timingRow
                                    readonly property bool custom: view.draft.mediaInterval !== null
                                        && !Model.FRAME_STOPS.some(stop => stop.ms === view.draft.mediaInterval)
                                    title: "Timing"
                                    trailing: GooseSelect {
                                        Layout.preferredWidth: view.controlWidth
                                        size: "sm"
                                        model: ["The file's own"].concat(Model.FRAME_STOPS.map(stop => stop.label)).concat(["Custom"])
                                        enabled: !view.busy
                                        Accessible.name: "Timing"
                                        Binding on currentIndex {
                                            value: view.draft.mediaInterval === null ? 0
                                                : timingRow.custom ? Model.FRAME_STOPS.length + 1
                                                : 1 + Model.FRAME_STOPS.findIndex(stop => stop.ms === view.draft.mediaInterval)
                                        }
                                        onActivated: index => view.edit("mediaInterval", index === 0 ? null
                                            : index <= Model.FRAME_STOPS.length ? Model.FRAME_STOPS[index - 1].ms : 250)
                                    }
                                }
                                GooseRow {
                                    visible: view.draft.mediaInterval !== null
                                             && !Model.FRAME_STOPS.some(stop => stop.ms === view.draft.mediaInterval)
                                    title: "Interval"
                                    subtitle: view.problems.mediaInterval || "Milliseconds per frame, 84–60000"
                                    trailing: GooseStepper {
                                        size: "sm"
                                        from: 84
                                        to: 60000
                                        stepSize: 10
                                        editable: true
                                        value: view.draft.mediaInterval || 250
                                        enabled: !view.busy
                                        Accessible.name: "Frame interval in milliseconds"
                                        onValueModified: view.edit("mediaInterval", value)
                                    }
                                }
                            }
                        }

                        // ---- Color: the grade.
                        GooseRowGroup {
                            visible: view.shownTab === "color"
                            Layout.fillWidth: true
                            title: "Color"
                            description: view.ascii ? "Tint the characters and the space between them." : "Tint and tone the picture."
                            headerTrailing: GooseButton {
                                size: "sm"
                                variant: "ghost"
                                text: "Reset"
                                iconName: "rotate-ccw"
                                enabled: !view.busy
                                onClicked: view.edit("grade", Model.defaultGrade())
                            }
                            ColorRow { title: "Shadows"; field: "shadow" }
                            ColorRow { title: "Midtones"; field: "midtone" }
                            ColorRow { title: "Highlights"; field: "highlight" }
                            SliderRow {
                                title: "Exposure"
                                path: "grade.exposure"
                                amount: view.draft.grade.exposure
                                from: -2
                                to: 2
                                format: v => (v > 0 ? "+" : "") + v.toFixed(2)
                            }
                            SliderRow {
                                title: "Contrast"
                                path: "grade.contrast"
                                amount: view.draft.grade.contrast
                                from: 0
                                to: 2
                            }
                            SliderRow {
                                title: "Saturation"
                                path: "grade.saturation"
                                amount: view.draft.grade.saturation
                                from: 0
                                to: 2
                            }
                            SliderRow {
                                title: "Temperature"
                                subtitle: "Cooler to the left, warmer to the right"
                                path: "grade.temperature"
                                amount: view.draft.grade.temperature
                                from: -1
                                to: 1
                                format: v => (v > 0 ? "+" : "") + v.toFixed(2)
                            }
                            SliderRow {
                                visible: view.ascii
                                title: "Glow"
                                path: "grade.glow"
                                amount: view.draft.grade.glow
                                format: v => Math.round(v * 100) + "%"
                            }
                        }

                        // ---- Interaction: how it answers the pointer.
                        GooseRowGroup {
                            visible: view.shownTab === "interaction"
                            Layout.fillWidth: true
                            title: "Interaction"
                            description: view.ascii
                                ? "How the wallpaper answers the pointer. Try it on the preview."
                                : "Pictures answer clicks on the desktop. Try it on the preview."
                            ChoiceRow {
                                title: "Energy"
                                options: Model.LEVELS
                                currentId: view.draft.interaction.level
                                path: "interaction.level"
                            }
                            ChoiceRow {
                                visible: view.draft.interaction.level !== "off"
                                title: "Input"
                                subtitle: view.interaction.input_mode === "desktop"
                                    ? "Windows keep their own clicks" : "The wallpaper stays click-through"
                                options: Model.INPUTS
                                currentId: view.draft.interaction.input_mode
                                path: "interaction.input_mode"
                            }
                            SelectRow {
                                visible: view.draft.interaction.level !== "off" && view.ascii
                                title: "Cursor"
                                options: Model.cursorOptions(view.draft.source)
                                currentId: view.interaction.cursor
                                path: "interaction.cursor"
                            }
                            ChoiceRow {
                                visible: view.interaction.input_mode === "desktop"
                                title: "Click"
                                options: Model.CLICKS
                                currentId: view.interaction.click
                                path: "interaction.click"
                            }
                            SelectRow {
                                visible: view.interaction.input_mode === "desktop" && view.ascii
                                title: "Drag"
                                options: Model.dragOptions(view.draft.source)
                                currentId: view.interaction.drag
                                path: "interaction.drag"
                            }
                            SliderRow {
                                visible: Model.hasEffect(view.interaction)
                                title: "Reach"
                                path: "interaction.radius"
                                amount: view.draft.interaction.radius
                                from: 16
                                to: 800
                                stepSize: 4
                                format: v => Math.round(v) + " px"
                            }
                            SliderRow {
                                visible: Model.hasEffect(view.interaction)
                                title: "Strength"
                                path: "interaction.strength"
                                amount: view.draft.interaction.strength
                                format: v => Math.round(v * 100) + "%"
                            }
                            SliderRow {
                                visible: Model.hasEffect(view.interaction)
                                title: "Fade"
                                path: "interaction.decay_ms"
                                amount: view.draft.interaction.decay_ms
                                from: 100
                                to: 5000
                                stepSize: 50
                                format: v => (v / 1000).toFixed(v < 1000 ? 2 : 1) + " s"
                                toValue: v => Math.round(v)
                            }
                        }
                    }
                }
            }

            // ---- Footer: the draft's state, Revert and Apply. Only while it carries work (a
            // draft to apply, an apply or action running, or its result for a moment).
            Item {
                id: footer
                Layout.fillWidth: true
                implicitHeight: Theme.controlMd + 2 * Theme.s3
                visible: view.footerShown

                // Only while the body runs under it.
                Rectangle {
                    readonly property var flick: body.contentItem
                    visible: !!flick && flick.contentHeight > flick.height + 1
                             && flick.contentY + flick.height < flick.contentHeight - 1
                    x: -view.pad
                    width: parent.width + 2 * view.pad
                    height: Theme.hairline
                    color: Theme.line
                }
                RowLayout {
                    anchors.fill: parent
                    spacing: Theme.s2

                    Item {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        // An apply's spinner is Apply's own; the line only says what runs.
                        GooseNotice {
                            objectName: "footerStatus"
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width
                            style: "inline"
                            size: "sm"
                            visible: text.length > 0
                            tone: view.footerStatus.tone
                            iconName: view.footerStatus.icon
                            maximumLines: 1
                            text: view.footerStatus.text
                        }
                    }
                    GooseButton {
                        objectName: "revertChanges"
                        visible: view.dirty
                        text: "Revert"
                        variant: "ghost"
                        iconName: "undo-2"
                        display: view.narrow ? AbstractButton.IconOnly : AbstractButton.TextBesideIcon
                        enabled: !view.busy
                        onClicked: view.revert()
                    }
                    GooseButton {
                        objectName: "applyChanges"
                        visible: view.dirty || view.busyKind === "apply"
                        text: "Apply"
                        variant: "primary"
                        // Never a dead Apply: a valid draft always has commands (a Flow member whose
                        // draft is its fallback leaves the group).
                        enabled: view.dirty && view.plan.valid && view.plan.commands.length > 0
                        busy: view.busy && view.busyKind === "apply"
                        onClicked: view.apply()
                    }
                }
            }
        }

        // ---- Motion: the global policy and each workspace's switch.
        ScrollView {
            id: motionPage
            objectName: "motionPage"
            visible: view.page === "motion" && view.loaded
            anchors.fill: parent
            contentWidth: availableWidth
            ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
            ScrollBar.vertical: GooseScrollBar {
                parent: motionPage
                x: motionPage.width - width
                y: motionPage.topPadding
                height: motionPage.availableHeight
            }

            Item {
                width: motionPage.availableWidth
                implicitHeight: motionColumn.implicitHeight + 2 * Theme.s6

                ColumnLayout {
                    id: motionColumn
                    x: view.pad
                    y: view.narrow ? Theme.s3 : Theme.s5
                    width: parent.width - 2 * view.pad
                    spacing: Theme.s6

                    RowLayout {
                        visible: view.narrow
                        Layout.fillWidth: true
                        GooseButton {
                            text: "Backgrounds"
                            iconName: "chevron-left"
                            variant: "ghost"
                            flushStart: true
                            onClicked: view.selectTarget(view.targetKey || "workspace:1")
                        }
                    }
                    GooseSectionHeader {
                        Layout.fillWidth: true
                        style: "page"
                        title: "Motion"
                        description: "When animated wallpapers move. The rest of the time they hold a still frame."
                    }
                    GooseRowGroup {
                        Layout.fillWidth: true
                        title: "Animate"
                        notice: GooseNotice {
                            visible: Theme.motionMode !== "subtle"
                            style: "inline"
                            size: "sm"
                            tone: "warning"
                            text: "Settings › Desktop › Animations is set to " + view.animationsLabel
                                  + ", so every wallpaper holds still until it is set to Subtle again."
                        }
                        Repeater {
                            model: Model.MODES
                            delegate: GooseRow {
                                required property var modelData
                                objectName: "mode-" + modelData.id
                                title: modelData.label
                                subtitle: modelData.detail
                                selected: view.mode === modelData.id
                                clickable: true
                                chevron: false
                                enabled: !view.busy || selected
                                onClicked: view.setMode(modelData.id)
                            }
                        }
                    }
                    GooseRowGroup {
                        Layout.fillWidth: true
                        title: "Workspaces"
                        description: "Pause one workspace without changing its wallpaper."
                        Repeater {
                            model: view.targets.workspaces.length
                            delegate: GooseRow {
                                id: motionRow
                                required property int index
                                readonly property var modelData: view.targets.workspaces[index]
                                                                 || ({key: "", id: 0, title: "", subtitle: "", shown: null, paused: false})
                                objectName: "motion-" + modelData.key
                                title: modelData.title
                                subtitle: modelData.subtitle
                                subtitleLines: 1
                                clickable: true
                                chevron: false
                                enabled: !view.busy
                                onClicked: view.setWorkspaceMotion(modelData.id, motionSwitch.checked === false)
                                leading: Thumb {
                                    wall: motionRow.modelData.shown
                                    capColor: view.rowSurface(motionRow, Theme.surface)
                                }
                                trailing: GooseSwitch {
                                    id: motionSwitch
                                    focusPolicy: Qt.NoFocus
                                    enabled: !view.busy
                                    checkable: false
                                    checked: !motionRow.modelData.paused
                                    Accessible.name: "Animate " + motionRow.modelData.title.toLowerCase()
                                    onClicked: view.setWorkspaceMotion(motionRow.modelData.id, !checked)
                                }
                            }
                        }
                    }
                    GooseNotice {
                        Layout.fillWidth: true
                        visible: view.doneText.length > 0 && view.busyKind !== "apply"
                        style: "inline"
                        size: "sm"
                        tone: "success"
                        text: view.doneText
                    }
                }
            }
        }
    }

    ColumnLayout {
        id: stageBlock
        parent: view.pinned ? pinnedSlot : inlineSlot
        width: parent ? parent.width : 0
        spacing: 0
        visible: view.page === "target"

            // ---- Stage: the live miniature and what it is.
            GridLayout {
                id: stage
                Layout.fillWidth: true
                columns: view.sideBySide ? 2 : 1
                columnSpacing: Theme.s5
                rowSpacing: Theme.s3
                visible: view.loaded || view.slowLoad

                Item {
                    id: heroBox
                    readonly property real boxWidth: !view.sideBySide ? Math.min(view.pageWidth, GooseMetrics.px(560))
                                                                      : Math.round(Math.min(GooseMetrics.px(460), view.pageWidth * 0.6))
                    Layout.preferredWidth: boxWidth
                    Layout.preferredHeight: Math.round(Math.min(boxWidth * view.canvas.height / Math.max(1, view.canvas.width),
                                                                GooseMetrics.px(300), view.height * 0.42))
                    Layout.alignment: Qt.AlignTop

                    GooseSkeleton {
                        anchors.fill: parent
                        visible: !view.loaded
                    }
                    ScenePreview {
                        id: hero
                        objectName: "heroPreview"
                        visible: view.loaded
                        anchors.centerIn: parent
                        width: Math.min(parent.width, parent.height * canvasWidth / Math.max(1, canvasHeight))
                        height: Math.min(parent.height, parent.width * canvasHeight / Math.max(1, canvasWidth))
                        // Moves while the window is in front, or under the pointer; otherwise it keeps its frame.
                        live: view.seen || hero.pointerInside
                        // The whole screen drawn at twice the miniature's size, not at its own: a full
                        // 2560 × 1440 layer redrawn every frame costs far more than the scene.
                        textureScale: 2
                        interactive: !view.busy
                        canvasWidth: view.canvas.width
                        canvasHeight: view.canvas.height
                        animation: Model.previewAnimation(view.draft)
                        grade: Model.previewGrade(view.draft)
                        interaction: view.interaction
                        posterPath: view.posterFor(view.draft)
                        stillsDir: view.assetsDir
                        gifPath: view.gifFor(view.draft)
                        mediaInterval: view.draft.mediaInterval || 0
                        posable: view.draft.source === "model" && !view.draft.file
                        onPoseDragged: (dx, dy) => {
                            const options = view.draft.modelOptions
                            let next = Model.withValue(view.draft, "modelOptions.yaw_deg",
                                                       Math.round(Math.max(-180, Math.min(180, options.yaw_deg + dx * 0.6))))
                            next = Model.withValue(next, "modelOptions.tilt_deg",
                                                   Math.round(Math.max(-89, Math.min(89, options.tilt_deg - dy * 0.6))))
                            view.setDraft(next)
                        }

                        // Nothing to draw yet: a file to choose, a model to prepare, or one that failed.
                        ColumnLayout {
                            readonly property string message: Model.needsFile(view.draft) ? "Choose a file to see it here."
                                : view.draft.source === "model" && view.draft.file ? "The model is prepared when you apply it."
                                : hero.failed ? "Can't show this file."
                                : ""
                            anchors.centerIn: parent
                            width: parent.width - 2 * Theme.s4
                            visible: message.length > 0
                            spacing: Theme.s2
                            GooseIcon {
                                Layout.alignment: Qt.AlignHCenter
                                name: hero.failed ? "circle-alert" : view.draft.source === "model" ? "box" : "folder-open"
                                size: Theme.iconXl
                                stroke: Theme.iconStroke
                                color: Theme.textSubtle
                            }
                            Text {
                                Layout.fillWidth: true
                                text: parent.message
                                textFormat: Text.PlainText
                                wrapMode: Text.Wrap
                                horizontalAlignment: Text.AlignHCenter
                                color: Theme.textMuted
                                font.family: Theme.font
                                font.pixelSize: Theme.fontSmall
                            }
                        }
                        // The grid it draws, or the picture's size.
                        Rectangle {
                            readonly property string info: hero.ascii && hero.sourceReady
                                ? hero.gridStatus.cols + " × " + hero.gridStatus.rows + " cells · " + hero.gridStatus.fontPx + " px"
                                : ""
                            visible: info.length > 0
                            x: Theme.s2
                            y: parent.height - height - Theme.s2
                            width: infoText.implicitWidth + 2 * Theme.s2
                            height: infoText.implicitHeight + Theme.s1
                            radius: Theme.radiusSm
                            color: Theme.alpha(Theme.overlay, 0.86)
                            Text {
                                id: infoText
                                anchors.centerIn: parent
                                text: parent.info
                                textFormat: Text.PlainText
                                color: Theme.textMuted
                                font.family: Theme.font
                                font.pixelSize: Theme.fontCaption
                                font.features: { "tnum": 1 }
                            }
                        }
                        GooseButton {
                            visible: hero.slow
                            x: parent.width - width - Theme.s2
                            y: Theme.s2
                            size: "sm"
                            text: "Next frame"
                            iconName: "chevron-right"
                            enabled: !view.busy
                            onClicked: hero.step()
                        }
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignTop
                    spacing: Theme.s1

                    Text {
                        Layout.fillWidth: true
                        visible: view.loaded
                        text: view.target ? view.target.title : ""
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        color: Theme.text
                        font.family: Theme.font
                        font.pixelSize: Theme.fontTitle
                        font.weight: Theme.weightSemibold
                        font.letterSpacing: Theme.trackingTight
                    }
                    Text {
                        Layout.fillWidth: true
                        visible: view.loaded
                        text: Model.draftLabel(view.draft) + " · " + Model.kindLabel(view.draft.source)
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        color: Theme.textMuted
                        font.family: Theme.font
                        font.pixelSize: Theme.fontBody
                    }
                    Text {
                        Layout.fillWidth: true
                        visible: view.loaded && text.length > 0
                        text: !view.target ? ""
                            : view.target.kind === "workspace" ? view.target.where || "Not on a screen right now"
                            : view.target.kind === "default" ? "Workspaces without their own wallpaper"
                            : Model.sentence(Model.countWords((view.target.slots || []).map(slot =>
                                  "workspace " + slot.workspace + " on " + (slot.monitor ? Model.monitorLabel(slot.monitor) : slot.connector))))
                        textFormat: Text.PlainText
                        wrapMode: Text.Wrap
                        maximumLineCount: 2
                        elide: Text.ElideRight
                        color: Theme.textSubtle
                        font.family: Theme.font
                        font.pixelSize: Theme.fontSmall
                    }
                    GooseSkeleton {
                        visible: !view.loaded
                        Layout.preferredWidth: GooseMetrics.px(140)
                        Layout.preferredHeight: Theme.s5
                    }
                    GooseSkeleton {
                        visible: !view.loaded
                        Layout.topMargin: Theme.s1
                        Layout.preferredWidth: GooseMetrics.px(200)
                        Layout.preferredHeight: Theme.s3
                    }

                    // For a saved wallpaper that moves (a GIF too): what the desktop does, not the draft.
                    GooseSwitch {
                        id: animateSwitch
                        objectName: "animateWorkspace"
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.s3
                        visible: view.loaded && !!view.target && view.target.kind === "workspace" && view.savedAnimates
                        text: "Animate on this workspace"
                        description: view.target && view.target.paused ? "Paused: shows a still frame" : ""
                        enabled: !view.busy
                        checkable: false
                        checked: !!view.target && !view.target.paused
                        onClicked: view.setWorkspaceMotion(view.target.id, !checked)
                    }
                    Flow {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.s2
                        Layout.leftMargin: -leadInset
                        readonly property int leadInset: useDefault.visible ? useDefault.leadInset
                                                         : editGroup.visible ? editGroup.leadInset : removeGroup.leadInset
                        visible: view.loaded
                        spacing: Theme.s1
                        GooseButton {
                            id: useDefault
                            objectName: "useDefault"
                            visible: !!view.target && view.target.kind === "workspace" && (view.target.own || !!view.target.flowId)
                            size: "sm"
                            variant: "ghost"
                            text: "Use the default"
                            iconName: "rotate-ccw"
                            enabled: !view.busy
                            onClicked: resetDialog.ask(view.target)
                        }
                        GooseButton {
                            id: editGroup
                            visible: !!view.target && view.target.kind === "workspace" && !!view.target.flowId
                            size: "sm"
                            variant: "ghost"
                            text: "Edit the group"
                            iconName: "link"
                            enabled: !view.busy
                            onClicked: view.selectTarget("flow:" + view.target.flowId)
                        }
                        GooseButton {
                            id: removeGroup
                            objectName: "removeFlow"
                            visible: !!view.target && view.target.kind === "flow"
                            size: "sm"
                            variant: "ghost"
                            text: "Remove group"
                            iconName: "trash"
                            enabled: !view.busy
                            onClicked: removeFlowDialog.ask(view.target)
                        }
                    }
                }
            }

            // Why a workspace in a Flow group, or with motion held globally, may surprise.
            ColumnLayout {
                readonly property bool flowShown: view.loaded && !!view.target && view.target.kind === "workspace" && !!view.target.flowId
                // About the desktop, so it follows the saved wallpaper (a GIF holds still too).
                readonly property bool modeShown: view.loaded && view.savedAnimates && (view.mode === "off" || Theme.motionMode !== "subtle")
                readonly property bool sourceShown: !!view.problems.source
                Layout.fillWidth: true
                Layout.topMargin: Theme.s4
                visible: flowShown || modeShown || sourceShown
                spacing: Theme.s2
                // In a group of two, a change here ends the group: say what happens to the other workspace.
                GooseNotice {
                    id: flowNote
                    objectName: "flowNote"
                    visible: parent.flowShown
                    style: "inline"
                    size: "sm"
                    iconName: "link"
                    text: !view.target ? ""
                        : view.flowWords(view.target) + (view.target.endsGroup
                            ? " Applying a change here ends the group: " + Model.partnersAfter(view.target) + "."
                            : " Applying a change here gives it its own wallpaper and takes it out of the group.")
                }
                GooseNotice {
                    id: modeNote
                    visible: parent.modeShown
                    style: "inline"
                    size: "sm"
                    tone: "warning"
                    text: view.mode === "off" ? "Wallpapers hold still: Motion is set to Never."
                        : "Wallpapers hold still while Settings › Desktop › Animations is set to " + view.animationsLabel + "."
                    actions: GooseButton {
                        visible: view.mode === "off"
                        size: "sm"
                        variant: "ghost"
                        text: "Change"
                        onClicked: view.selectTarget("motion")
                    }
                }
                GooseNotice {
                    id: sourceNote
                    visible: parent.sourceShown
                    style: "inline"
                    size: "sm"
                    tone: "danger"
                    text: view.problems.source || ""
                }
            }

            // A change that didn't apply: the reason, and another go. It belongs to the whole
            // target, so it sits above the tabs rather than inside one.
            GooseNotice {
                id: applyNotice
                objectName: "applyError"
                Layout.fillWidth: true
                Layout.topMargin: Theme.s4
                visible: view.applyError.length > 0 && view.loaded
                tone: "danger"
                heading: "That change didn't apply"
                text: view.applyError
                maximumLines: 3
                actionText: view.dirty ? "Try again" : ""
                actionIconName: "refresh-cw"
                onActionTriggered: view.apply()
                actions: GooseIconButton {
                    size: "sm"
                    iconName: "x"
                    hint: "Dismiss"
                    onClicked: view.dismissError()
                }
            }

            GooseTabs {
                id: tabBar
                objectName: "pickerTabs"
                Layout.fillWidth: true
                Layout.topMargin: Theme.s4
                visible: view.loaded
                model: view.tabs
                objectNamePrefix: "tab-"
                Accessible.name: "Wallpaper settings"
                onActivated: (index, id) => view.tab = id
                Binding on currentIndex { value: view.tabs.findIndex(entry => entry.id === view.shownTab) }
            }
    }

    // ---- Dialogs

    GooseDialog {
        id: discardDialog
        objectName: "discardDialog"
        title: "Discard your changes?"
        text: "Your changes to " + view.targetName + " haven't been applied."
        acceptText: "Discard"
        rejectText: "Keep editing"
        tone: "destructive"
        onAccepted: {
            view.resetDraft()
            if (view.pendingClose)
                view.closeRequested()
            else if (view.pendingKey)
                view.switchTo(view.pendingKey)
            view.pendingKey = ""
            view.pendingClose = false
        }
        onRejected: {
            view.pendingKey = ""
            view.pendingClose = false
        }
    }
    // The destructive dialogs keep the target they opened for: the launcher may show another
    // one (IPC `open`) while they wait.
    GooseDialog {
        id: resetDialog
        objectName: "resetDialog"
        property var subject: null
        function ask(target) {
            subject = target
            open()
        }
        readonly property string fallback: subject ? "the default, " + subject.defaultLabel : ""
        title: subject ? "Use the default on workspace " + subject.id + "?" : ""
        text: !subject ? ""
            : !subject.flowId ? "Its own wallpaper, colors and interaction are removed."
            : subject.endsGroup
            ? "It shows " + fallback + ". This ends the flow group " + subject.flowId + ": "
              + Model.partnersAfter(subject) + "." + (subject.own ? " Its own saved wallpaper is removed too." : "")
            : "It leaves the flow group " + subject.flowId + " and shows " + fallback + "."
              + (subject.own ? " Its own saved wallpaper is removed too." : "")
        acceptText: "Use the default"
        tone: "destructive"
        onAccepted: {
            if (subject)
                view.runCommands([["workspace", "reset", String(subject.id)]],
                                 "Workspace " + subject.id + " uses the default", "replace", "")
        }
    }
    GooseDialog {
        id: removeFlowDialog
        objectName: "removeFlowDialog"
        property var subject: null
        function ask(target) {
            subject = target
            open()
        }
        title: subject ? "Remove the flow group " + subject.id + "?" : ""
        text: subject ? Model.sentence(view.targetNameOf(subject)) + " go back to their own wallpapers or the default." : ""
        acceptText: "Remove group"
        tone: "destructive"
        onAccepted: {
            if (subject)
                view.runCommands([["flow", "remove", String(subject.id)]], "Removed " + subject.id, "replace", "default")
        }
    }
    // Apply on a member of a two-workspace Flow group: the group ends, so the other workspace changes too.
    GooseDialog {
        id: endGroupDialog
        objectName: "endGroupDialog"
        property var subject: null
        property var commands: []
        property string name: ""
        function ask(target, list, targetName) {
            subject = target
            commands = list
            name = targetName
            open()
        }
        title: subject ? "End the flow group " + subject.flowId + "?" : ""
        text: subject ? "With this change workspace " + subject.id + " leaves the group, so "
                        + Model.partnersAfter(subject) + "." : ""
        acceptText: "Apply and end group"
        tone: "destructive"
        onAccepted: view.runApply(commands, name)
    }
    GoosePopup {
        id: addWorkspace
        objectName: "addWorkspaceDialog"
        readonly property int suggestion: {
            const listed = view.targets.workspaces.map(entry => entry.id)
            let id = 1
            while (listed.includes(id) && id < 999)
                id++
            return id
        }
        modal: true
        title: "Another workspace"
        subtitle: "Give a workspace its own wallpaper, even before you open it."
        preferredWidth: GooseMetrics.px(360)
        onAboutToShow: number.value = suggestion
        onSubmitted: choose()
        function choose() {
            close()
            view.selectTarget("workspace:" + number.value)
        }
        GooseField {
            Layout.fillWidth: true
            label: "Workspace number"
            helper: "Super and a number key go to workspaces 1 to 10."
            GooseStepper {
                id: number
                Layout.fillWidth: true
                from: 1
                to: 999
                editable: true
                Accessible.name: "Workspace number"
            }
        }
        footer: [
            GooseButton { text: "Cancel"; variant: "ghost"; onClicked: addWorkspace.close() },
            GooseButton { text: "Choose"; variant: "primary"; onClicked: addWorkspace.choose() }
        ]
    }
    FlowDialog {
        id: flowDialog
        objectName: "flowDialog"
        monitors: view.monitors
        flows: view.config && view.config.flows ? Object.keys(view.config.flows) : []
        taken: {
            const map = {}
            const groups = view.config && view.config.flows ? view.config.flows : {}
            for (const name of Object.keys(groups))
                for (const id of groups[name].workspace_ids)
                    map[id] = name
            return map
        }
        own: view.config && view.config.workspaces ? Object.keys(view.config.workspaces).map(Number) : []
        draft: view.draft
        busy: view.busy
        onCreate: (commands, name) => view.runCommands(commands, "Created " + name, "replace", "flow:" + name)
    }
}
