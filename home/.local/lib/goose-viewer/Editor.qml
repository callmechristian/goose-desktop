pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import Quickshell
import "EditLogic.js" as Edit
import "style"

// The Edit screen (crop and mark up): the top bar, the picture fitted between the bars, the crop over it, the
// mark up drawn on it, the floating toolbar, and everything that changes while editing. Viewer.qml owns one
// (`editor`), shows it in `edit` mode and runs the saving; nothing here touches the files.
//
// All state is in edit pixels (EditLogic.js): the picture as it was on screen when editing began, turned by `quarter`
// and mirrored when `flipped`, at full size. The editor shows and edits it in that orientation, and the save
// writes it that way. There is no zoom, pan, rotate or flip in here.
//
// Pointer: one MouseArea over the picture (preventStealing, no drag-and-drop of any kind: 2026-11-12). Crop drags
// move or resize the crop or start a new one; the other tools draw. An op or a crop gesture is one undo entry.
// Saving: the drawn ops (not the blurs) are rendered by `exporter`, the same Annotations item the screen draws
// them with, into a transparent PNG in $XDG_RUNTIME_DIR/goose-viewer, which the helper lays over the picture.
Item {
    id: editor

    // ---- In (Viewer sets them)
    property string path: ""
    property string fileName: ""
    property string source: ""              // the picture's file URL, with its revision

    // ---- The session
    property bool active: false
    property int session: 0                 // counts begin()s: an answer that comes late knows if it is still wanted
    property int natW: 0                    // the picture's natural size as the viewer decoded it
    property int natH: 0
    property int quarter: 0                 // the view's turn when editing began, 0..3 clockwise
    property bool flipped: false            // and its left-right mirror, applied after the turn

    // ---- What is being edited
    property string tool: "crop"
    property string ink: "ember"
    property string ratio: "free"
    property bool ratioTurned: false
    property var crop: ({x: 0, y: 0, w: 1, h: 1})
    property var ops: []
    property var history: Edit.newHistory()
    property var liveOp: null               // the op being drawn by the pointer
    property var textDraft: null            // {x, y} in edit pixels while a text is being typed
    property bool confirm: false            // "Discard your edits?" is asked
    property string saving: ""              // "" | "copy" | "overwrite"
    property var gesture: null
    property string hoverHandle: "new"

    readonly property var oriented: Edit.orientedSize(natW, natH, quarter)
    readonly property int picW: oriented.w
    readonly property int picH: oriented.h
    readonly property bool typing: textDraft !== null
    readonly property real ratioNow: Edit.ratioValue(ratio, ratioTurned, picW, picH)
    readonly property bool dirty: Edit.isDirty({crop: crop, ops: ops}, picW, picH)
    readonly property bool canUndo: history.past.length > 0
    readonly property bool canRedo: history.future.length > 0
    readonly property string overwriteReason: Edit.overwriteReason(path)
    readonly property bool canOverwrite: overwriteReason.length === 0
    readonly property string turnReason: ratio === "free" ? "Pick a ratio to turn it" : ratio === "1:1" ? "A square looks the same turned" : ""
    readonly property var fit: Edit.fitRect(picW, picH, area.width, area.height, 16)
    readonly property real unit: fit.k
    readonly property var blurOps: Edit.blurs(ops)
    readonly property real barsHeight: toolbar.height + 2 * Theme.s4    // what a toast must clear at the bottom
    readonly property real minCrop: Math.max(Edit.MIN_CROP, Math.ceil(Edit.HANDLE_PX / unit))

    signal action(string name)              // a button was pressed: Viewer.act runs it
    signal refocus()                        // a text field went away: the viewer takes the keys back

    visible: active

    // ---- Session

    function begin(options) {
        ++session;
        path = options.path;
        natW = options.natW;
        natH = options.natH;
        quarter = options.quarter;
        flipped = options.flipped;
        crop = Edit.fullCrop(picW, picH);
        ops = [];
        history = Edit.newHistory();
        liveOp = null;
        textDraft = null;
        gesture = null;
        confirm = false;
        saving = "";
        tool = Edit.isTool(options.tool) ? options.tool : "crop";
        ink = "ember";
        ratio = "free";
        ratioTurned = false;
        hoverHandle = "new";
        active = true;
    }
    function end() {
        active = false;
        textDraft = null;
        liveOp = null;
        gesture = null;
        confirm = false;
        saving = "";
        ops = [];
        history = Edit.newHistory();
        exportGuard.stop();
        exportTimer.stop();
        exporter.exporting = false;
        exportCallback = null;
    }
    function statusObject() {
        return {tool: tool, ink: ink, ratio: ratio, ratioTurned: ratioTurned, crop: Edit.cropFrom(crop),
                ops: ops.length, kinds: ops.map(op => op.kind), undo: history.past.length, redo: history.future.length,
                dirty: dirty, saving: saving !== "", savingMode: saving, canOverwrite: canOverwrite, confirm: confirm,
                typing: typing, quarter: quarter, flip: flipped, width: picW, height: picH};
    }

    // ---- Changes

    function stateNow() {
        return {crop: crop, ratio: ratio, turned: ratioTurned, ops: ops};
    }
    function applyState(state) {
        crop = state.crop;
        ratio = state.ratio;
        ratioTurned = state.turned;
        ops = state.ops;
    }
    function setTool(id) {
        if (!Edit.isTool(id))
            return false;
        commitText();
        tool = id;
        return true;
    }
    function setInk(name) {
        if (!Edit.isInk(name))
            return false;
        ink = name;
        return true;
    }
    // Picking a ratio fits the largest crop of that shape on the current crop's centre. It is one undo entry when it
    // changes anything.
    function setRatio(id) {
        if (!Edit.isRatio(id))
            return false;
        commitText();
        tool = "crop";
        const next = Edit.fitRatio(crop, Edit.ratioValue(id, false, picW, picH), picW, picH);
        if (id === ratio && !ratioTurned && Edit.sameCrop(next, crop))
            return true;
        history = Edit.record(history, stateNow());
        ratio = id;
        ratioTurned = false;
        crop = next;
        return true;
    }
    // Rotate the crop: the same area the other way round (4:3 becomes 3:4), kept inside the picture.
    function turnRatio() {
        if (turnReason.length > 0)
            return false;
        commitText();
        history = Edit.record(history, stateNow());
        ratioTurned = !ratioTurned;
        crop = Edit.turnCrop(crop, picW, picH);
        return true;
    }
    // The test hook "x,y,w,h": clamped like a drag would be (the picture's bounds, the smallest crop), the ratio not applied.
    function setCropText(text) {
        const wanted = Edit.parseCrop(text);
        if (!wanted)
            return false;
        const next = Edit.normalizeCrop(wanted, picW, picH);
        if (!Edit.sameCrop(next, crop)) {
            history = Edit.record(history, stateNow());
            crop = next;
        }
        return true;
    }
    function addOp(raw) {
        const result = Edit.validateOp(raw, picW, picH, ink);
        if (!result.op)
            return false;
        history = Edit.record(history, stateNow());
        ops = ops.concat([result.op]);
        return true;
    }
    function addOpJson(text) {
        let raw = null;
        try {
            raw = JSON.parse(text);
        } catch (error) {
            return false;
        }
        return addOp(raw);
    }
    function undo() {
        const result = Edit.undo(history, stateNow());
        if (!result)
            return false;
        history = result.history;
        applyState(result.state);
        return true;
    }
    function redo() {
        const result = Edit.redo(history, stateNow());
        if (!result)
            return false;
        history = result.history;
        applyState(result.state);
        return true;
    }

    // ---- Text

    // Enter, a click elsewhere or any other action ends the text: it becomes an op (nothing when it is empty).
    function commitText() {
        const draft = textDraft;
        if (!draft)
            return;
        const value = textLoader.item ? textLoader.item.value : "";
        textDraft = null;
        addOp({kind: "text", ink: ink, points: [{x: draft.x, y: draft.y}], text: value});
        refocus();
    }
    function cancelText() {
        if (!textDraft)
            return;
        textDraft = null;
        refocus();
    }

    // ---- Pointer (screen pixels in the picture's frame)

    function clampPoint(x, y) {
        return {x: Math.max(0, Math.min(picW, x)), y: Math.max(0, Math.min(picH, y))};
    }
    function cropRect() {
        return {x: crop.x * unit, y: crop.y * unit, w: crop.w * unit, h: crop.h * unit};
    }
    function pointerPress(px, py) {
        if (saving !== "" || confirm)
            return;
        if (textDraft) {
            commitText();
            return;
        }
        const at = clampPoint(px / unit, py / unit);
        if (tool === "crop") {
            const handle = Edit.hitCrop(px, py, cropRect(), GooseMetrics.px(Edit.HANDLE_PX) / 2);
            gesture = {kind: "crop", handle: handle, start: handle === "new" ? {x: at.x, y: at.y, w: 0, h: 0} : Edit.cropFrom(crop),
                       fromX: px / unit, fromY: py / unit, screenX: px, screenY: py, moved: false, before: Edit.snapshot(stateNow())};
        } else if (tool === "text") {
            textDraft = {x: at.x, y: at.y};
        } else {
            gesture = {kind: tool, start: at, points: [at]};
            liveOp = {kind: tool, ink: ink, width: Edit.opWidth(tool, picW, picH), points: [at, at], text: "", size: 0};
        }
    }
    function pointerMove(px, py) {
        const g = gesture;
        if (!g) {
            if (tool === "crop")
                hoverHandle = Edit.hitCrop(px, py, cropRect(), GooseMetrics.px(Edit.HANDLE_PX) / 2);
            return;
        }
        if (g.kind === "crop") {
            // A click on the dimmed outside starts nothing until the pointer has really moved.
            if (g.handle === "new" && !g.moved) {
                if (Math.abs(px - g.screenX) < GooseMetrics.px(4) && Math.abs(py - g.screenY) < GooseMetrics.px(4))
                    return;
                g.moved = true;
            }
            crop = Edit.dragCrop(g.handle, g.start, px / unit - g.fromX, py / unit - g.fromY, ratioNow, picW, picH, minCrop);
            return;
        }
        const at = clampPoint(px / unit, py / unit);
        if (g.kind === "pen" || g.kind === "highlighter") {
            const last = g.points[g.points.length - 1];
            if (Math.abs(at.x - last.x) < 2 / unit && Math.abs(at.y - last.y) < 2 / unit)
                return;
            g.points.push(at);
            liveOp = {kind: liveOp.kind, ink: liveOp.ink, width: liveOp.width, points: g.points.slice(), text: "", size: 0};
        } else {
            liveOp = {kind: liveOp.kind, ink: liveOp.ink, width: liveOp.width, points: [g.start, at], text: "", size: 0};
        }
    }
    function pointerRelease() {
        const g = gesture;
        gesture = null;
        if (!g)
            return;
        if (g.kind === "crop") {
            if (!Edit.sameCrop(crop, g.before.crop))
                history = Edit.record(history, g.before);
            return;
        }
        const drawn = liveOp;
        liveOp = null;
        if (drawn)
            addOp({kind: drawn.kind, ink: drawn.ink, points: drawn.points});
    }
    function pointerCancel() {
        const g = gesture;
        gesture = null;
        liveOp = null;
        if (g && g.kind === "crop")
            crop = g.before.crop;
    }
    readonly property int cursor: {
        const handle = gesture && gesture.kind === "crop" ? gesture.handle : hoverHandle;
        if (tool === "crop")
            return Qt[Edit.cursorName(handle)];
        return tool === "text" ? Qt.IBeamCursor : Qt.CrossCursor;
    }

    // ---- Saving: the overlay PNG

    property var exportCallback: null
    property string exportPath: ""
    property int exportCount: 0

    // Renders the drawn ops (not the blurs) over nothing, as the crop's pixels, into a PNG; calls done("") when there is
    // nothing to draw, done(path) when the PNG is written and done(null) when it could not be made.
    function exportOverlay(done) {
        if (!Edit.needsOverlay(ops)) {
            done("");
            return;
        }
        const runtime = Quickshell.env("XDG_RUNTIME_DIR");
        if (!runtime || runtime.length === 0) {
            done(null);
            return;
        }
        exportPath = runtime + "/goose-viewer/edit-" + Quickshell.processId + "-" + (++exportCount) + ".png";
        exportCallback = done;
        exporter.plan = Edit.exportSize(crop);
        exporter.exporting = true;
        exportTimer.restart();
        exportGuard.restart();
    }
    function grabExport() {
        const plan = exporter.plan;
        const ok = exporter.grabToImage(result => {
            if (editor.exportCallback === null)
                return;
            const saved = result.saveToFile(editor.exportPath);
            editor.finishExport(saved ? editor.exportPath : null);
        }, Qt.size(plan.w, plan.h));
        if (!ok)
            finishExport(null);
    }
    function finishExport(result) {
        exportGuard.stop();
        exportTimer.stop();
        exporter.exporting = false;
        const done = exportCallback;
        exportCallback = null;
        if (done)
            done(result);
    }
    // One frame to lay the export item out and draw it before it is grabbed.
    Timer {
        id: exportTimer
        interval: 150
        onTriggered: editor.grabExport()
    }
    Timer {
        id: exportGuard
        interval: 8000
        onTriggered: editor.finishExport(null)
    }

    // The ink as it will be saved. It is in the window's tree and visible, but sits outside the window while it is
    // exporting, and holds nothing otherwise; its background is transparent.
    Annotations {
        id: exporter
        property bool exporting: false
        property var plan: ({s: 1, w: 1, h: 1})
        visible: true
        clip: true
        ops: exporting ? editor.ops : []
        unit: plan.s
        shiftX: editor.crop.x
        shiftY: editor.crop.y
        width: exporting ? plan.w : 0
        height: exporting ? plan.h : 0
        x: exporting ? -width - 64 : 0
        y: 0
    }

    // ---- The picture between the bars

    Item {
        id: area
        x: Theme.s6
        y: topBar.height + Theme.s4
        width: Math.max(0, editor.width - 2 * Theme.s6)
        height: Math.max(0, editor.height - y - toolbar.height - 2 * Theme.s4)
    }
    Item {
        id: frame
        x: area.x + editor.fit.x
        y: area.y + editor.fit.y
        width: editor.picW * editor.unit
        height: editor.picH * editor.unit
        visible: editor.active && editor.picW > 0

        OrientedPicture {
            source: editor.active ? editor.source : ""
            natW: editor.natW
            natH: editor.natH
            quarter: editor.quarter
            flipped: editor.flipped
            unit: editor.unit
        }
        Repeater {
            model: editor.blurOps
            delegate: BlurPreview {
                required property var modelData
                rect: Edit.opRect(modelData)
                source: editor.source
                natW: editor.natW
                natH: editor.natH
                quarter: editor.quarter
                flipped: editor.flipped
                unit: editor.unit
            }
        }
        BlurPreview {
            visible: editor.liveOp !== null && editor.liveOp.kind === "blur"
            rect: editor.liveOp !== null && editor.liveOp.kind === "blur" ? Edit.opRect(editor.liveOp) : ({x: 0, y: 0, w: 0, h: 0})
            source: visible ? editor.source : ""
            natW: editor.natW
            natH: editor.natH
            quarter: editor.quarter
            flipped: editor.flipped
            unit: editor.unit
        }
        Annotations {
            ops: editor.ops
            live: editor.liveOp
            unit: editor.unit
        }
        CropOverlay {
            anchors.fill: parent
            crop: editor.crop
            unit: editor.unit
            thirds: editor.tool === "crop"
        }

        // A text being typed: a field on the chip it will become.
        Loader {
            id: textLoader
            active: editor.textDraft !== null
            x: editor.textDraft !== null ? editor.textDraft.x * editor.unit : 0
            y: editor.textDraft !== null ? editor.textDraft.y * editor.unit : 0
            sourceComponent: Rectangle {
                id: chip
                readonly property real px: Math.max(8, Math.round(Edit.textSize(editor.picW, editor.picH) * editor.unit))
                property alias value: input.text
                width: Math.max(input.implicitWidth, px * 4) + px
                height: input.implicitHeight + px * 0.56
                radius: px * 0.3
                color: Theme.overlay
                border.width: Theme.hairline
                border.color: Theme.accentLine

                TextInput {
                    id: input
                    x: chip.px * 0.5
                    y: chip.px * 0.28
                    width: chip.width - chip.px
                    color: Theme.ink(editor.ink)
                    selectionColor: Theme.selection
                    selectedTextColor: Theme.text
                    font.family: Theme.font
                    font.pixelSize: chip.px
                    font.weight: Theme.weightMedium
                    maximumLength: Edit.MAX_TEXT
                    clip: true
                    Accessible.name: "Text to add to the picture"
                    Component.onCompleted: forceActiveFocus()
                    onAccepted: editor.commitText()
                    Keys.onEscapePressed: event => {
                        event.accepted = true;
                        editor.cancelText();
                    }
                    onActiveFocusChanged: if (!activeFocus) editor.commitText()
                }
            }
        }

        MouseArea {
            id: pointer
            readonly property real slop: GooseMetrics.px(12)
            x: -slop
            y: -slop
            width: frame.width + 2 * slop
            height: frame.height + 2 * slop
            enabled: editor.active && editor.saving === "" && !editor.confirm
            hoverEnabled: true
            preventStealing: true
            acceptedButtons: Qt.LeftButton
            cursorShape: editor.cursor
            onPressed: mouse => editor.pointerPress(mouse.x - slop, mouse.y - slop)
            onPositionChanged: mouse => editor.pointerMove(mouse.x - slop, mouse.y - slop)
            onReleased: editor.pointerRelease()
            onCanceled: editor.pointerCancel()
        }
    }

    // ---- The bars

    EditTopBar {
        id: topBar
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        fileName: editor.fileName
        canUndo: editor.canUndo
        canRedo: editor.canRedo
        saving: editor.saving
        overwriteReason: editor.overwriteReason
        onAction: name => editor.action(name)
    }
    // The question under the top bar when Cancel is pressed with changes.
    Rectangle {
        id: confirmBar
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: topBar.bottom
        height: GooseMetrics.px(48)
        visible: editor.confirm
        color: Theme.overlay
        z: 2

        Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            height: Theme.hairline
            color: Theme.line
        }
        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: Theme.s4
            anchors.rightMargin: Theme.s3
            spacing: Theme.s2

            Text {
                Layout.fillWidth: true
                text: "Discard your edits?"
                textFormat: Text.PlainText
                color: Theme.text
                font.family: Theme.font
                font.pixelSize: Theme.fontBody
                font.weight: Theme.weightMedium
            }
            ViewerTextButton {
                objectName: "editKeepButton"
                variant: "secondary"
                text: "Keep editing"
                label: "Keep editing"
                keys: "Esc"
                onClicked: editor.action("editKeep")
            }
            ViewerTextButton {
                objectName: "editDiscardButton"
                variant: "danger"
                text: "Discard"
                label: "Discard my edits"
                onClicked: editor.action("editDiscard")
            }
        }
    }
    EditToolbar {
        id: toolbar
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Theme.s4
        width: implicitWidth
        height: implicitHeight
        tool: editor.tool
        ink: editor.ink
        ratio: editor.ratio
        turnReason: editor.turnReason
        enabled: editor.saving === "" && !editor.confirm
        onAction: name => editor.action(name)
    }
}
