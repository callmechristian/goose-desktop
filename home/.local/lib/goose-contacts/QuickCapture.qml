pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell.Io
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "CaptureLogic.js" as Capture
import "PersonLogic.js" as Person
import "ItemTools.js" as Tools

// Quick capture (CONTACTS-HUB.md 11.3, mockup capture.png): the box on a profile where the user types or dictates what they
// know about someone. Haiku turns it into field suggestions (op capture), shown as tappable chips under the text, whose
// recognised words are underlined and numbered in their category colour. A side panel shows the Known sunburst going from N to
// N+k with the new segments outlined and how the details will appear on the profile. Accepting goes through profile-apply, the
// toast "Added 4 details · Undo" through capture-undo. The gaps chips under the empty box pre-fill it ("Introduced by: ").
//
// The capture itself runs as its own backend process (a model call takes seconds; the shared request queue stays free); every
// other call (profile-apply, capture-edit, capture-undo, dictation) goes through the store's queue.
// Dictation: the mic starts the desktop dictation (op dictation toggle); when its transcript is ready the box takes it in at
// the caret. See capture.py for how that is wired.
Rectangle {
    id: box
    property var contact: null
    property var schema: ({sections: [], fields: [], vocab: {}, known_total: 0, reference: {countries: [], languages: []}})
    property var store: null
    property bool compact: false

    // "input" (typing) | "reading" (Haiku) | "results" (chips)
    property string mode: "input"
    property var chips: []                 // the capture reply's suggestions, minus the dismissed
    property var states: ({})              // chip id -> "accepted" | "busy"
    property var known: ({before: 0, after: 0, total: 0, new_keys: [], keys_before: [], keys_after: []})
    property string captureId: ""
    property string shownText: ""          // the (trimmed) text that was sent; the chips' spans index into it
    readonly property string html: "<p style=\"margin:0; line-height:165%; white-space:pre-wrap\">"
        + shownText.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/\n/g, "<br>") + "</p>"
    property int tookMs: 0
    property string errorText: ""
    property string toastText: ""
    property string undoId: ""
    property bool gapsMore: false
    // dictation: "idle" | "recording" | "transcribing"
    property string dictPhase: "idle"
    property string dictId: ""
    property real dictLevel: 0
    property bool pollBusy: false
    property bool decideBusy: false
    // CONTACTS-HUB.md 12.2: where the pasted text came from (web, linkedin, facebook, instagram, github, other), "" for the user's own words
    property string lookupSource: ""
    readonly property var sourceLabels: ({web: "the web", linkedin: "LinkedIn", facebook: "Facebook", instagram: "Instagram", github: "GitHub", other: "another site"})

    readonly property string uid: contact ? contact.uid : ""
    readonly property string first: Person.firstName(contact)
    readonly property bool person: contact ? (contact.kind || "person") !== "business" : false
    readonly property bool wide: width >= GooseMetrics.px(760)
    readonly property bool big: ta.activeFocus || ta.text.length > 0 || mode !== "input" || dictPhase !== "idle"
    readonly property var pendingChips: chips.filter(chip => !states[chip.id])
    readonly property int acceptedCount: chips.filter(chip => states[chip.id] === "accepted").length
    readonly property var reach: Capture.reach(known, chips)
    readonly property var missing: contact && contact.profile && contact.profile.known ? contact.profile.known.missing : []
    readonly property var gaps: Capture.gaps(schema, missing, gapsMore ? 60 : 9)

    visible: person && contact !== null
    Layout.fillWidth: true
    implicitHeight: column.implicitHeight
    radius: GooseMetrics.px(compact ? 14 : 16)
    color: "#121517"
    border.width: GooseMetrics.border
    border.color: P.line
    objectName: "quickCapture"

    onUidChanged: reset()
    onChipsChanged: reflow.restart()

    function reset(): void {
        mode = "input";
        chips = [];
        states = ({});
        errorText = "";
        toastText = "";
        undoId = "";
        captureId = "";
        decideBusy = false;
        lookupSource = "";
        ta.text = "";
    }
    function sectionColor(key) {
        const section = (schema.sections || []).find(entry => entry.key === key);
        return section ? section.color : "#9AADB8";
    }
    function fieldLabel(key) {
        if (key === "country") return "Lives in";
        const field = Person.fieldOf(schema, key);
        return field ? field.label : key;
    }
    function failure(reply, fallback): string {
        return reply && reply.error && reply.error.message ? reply.error.message : fallback;
    }

    // ---- the capture call ------------------------------------------------------------------------------------------------
    function submit(): void {
        const text = ta.text.trim();
        if (mode !== "input" || !text.length || !uid.length || !store) return;
        errorText = "";
        toastText = "";
        shownText = text;
        mode = "reading";
        const request = {uid: uid, text: text};
        if (lookupSource.length) request.source = lookupSource;
        proc.command = [store.pythonPath, store.backendPath, "capture", "--json", JSON.stringify(request)];
        proc.running = true;
        killTimer.restart();
    }
    function captured(output): void {
        killTimer.stop();
        if (mode !== "reading") return;
        let reply = null;
        try { reply = JSON.parse(output); } catch (_) { reply = null; }
        if (!reply || !reply.ok) {
            mode = "input";
            errorText = failure(reply, "Could not read that. Try again.");
            return;
        }
        if (reply.uid !== uid) { mode = "input"; return; }
        captureId = reply.capture_id;
        shownText = reply.text;
        known = reply.known;
        tookMs = reply.took_ms || 0;
        chips = reply.suggestions;
        states = ({});
        mode = "results";
        if (!chips.length) errorText = "Nothing to add there. Say it in a different way, or add it by hand.";
        reflow.restart();
    }
    Process {
        id: proc
        stdout: StdioCollector { onStreamFinished: box.captured(text) }
    }
    Timer {
        id: killTimer
        interval: 130000
        onTriggered: {
            if (box.mode !== "reading") return;
            proc.running = false;
            box.mode = "input";
            box.errorText = "Reading took too long. Try again.";
        }
    }

    // ---- deciding chips ---------------------------------------------------------------------------------------------------
    function mark(id, value): void {
        const next = Object.assign({}, states);
        if (value) next[id] = value; else delete next[id];
        states = next;
    }
    function decide(items, quiet): void {
        if (!store || !items.length) return;
        decideBusy = true;
        for (const item of items) if (item.accept) mark(item.id, "busy");
        store.ask("profile-apply", {items: items}, reply => {
            decideBusy = false;
            for (const item of items) if (item.accept) mark(item.id, "");
            if (!reply.ok) { errorText = failure(reply, "Nothing was changed."); return; }
            for (const id of reply.accepted || []) mark(id, "accepted");
            const dismissed = reply.dismissed || [];
            if (dismissed.length) chips = chips.filter(chip => dismissed.indexOf(chip.id) < 0);
            const problems = (reply.skipped || []).length + (reply.failed || []).length;
            if (problems) errorText = "Not everything was saved: the card changed meanwhile. Read the note again.";
            else if (!quiet) errorText = "";
            if ((reply.accepted || []).length) {
                toastText = Capture.toastText(acceptedCount);
                undoId = captureId;
                toastTimer.restart();
            }
            if (!quiet && store && uid.length) { store.open(uid); store.refresh(); }
        });
    }
    function accept(id): void { decide([{id: id, accept: true}], false); }
    function dismiss(id): void { decide([{id: id, dismiss: true}], true); }
    function acceptAll(): void {
        if (decideBusy) return;
        decide(pendingChips.map(chip => ({id: chip.id, accept: true})), false);
    }
    function editText(): void {
        const open = pendingChips;
        if (open.length && store) {
            const ids = open.map(chip => chip.id);
            store.ask("profile-apply", {items: ids.map(id => ({id: id, dismiss: true}))}, reply => {});
        }
        chips = chips.filter(chip => states[chip.id] === "accepted");
        ta.text = shownText;
        mode = "input";
        errorText = "";
        ta.forceActiveFocus();
        ta.cursorPosition = ta.length;
    }
    // "Paste what you found": the text comes from `source`; with a text it is read at once, without one the box is
    // opened for typing or dictating, and either way the log entry says where it came from.
    function startFrom(source, text): void {
        if (mode !== "input") finish();
        lookupSource = source;
        errorText = "";
        const pasted = String(text || "").trim();
        if (pasted.length) {
            ta.text = pasted.slice(0, 2000);
            submit();
        } else {
            ta.forceActiveFocus();
        }
    }
    function finish(): void {
        lookupSource = "";
        mode = "input";
        chips = [];
        states = ({});
        ta.text = "";
        errorText = "";
    }
    function undo(): void {
        if (!store || !undoId.length) return;
        const id = undoId;
        const count = acceptedCount;
        store.ask("capture-undo", {capture_id: id}, reply => {
            if (!reply.ok) { errorText = failure(reply, "Could not undo."); return; }
            toastText = "Put back " + Capture.details(count);
            undoId = "";
            states = ({});
            toastTimer.restart();
            mode = "input";
            chips = [];
            if (store && uid.length) { store.open(uid); store.refresh(); }
        });
    }
    function replaceChip(view): void {
        chips = chips.map(chip => chip.id === view.id ? view : chip);
    }
    function pickType(id, type): void {
        if (!store) return;
        store.ask("capture-edit", {suggestion_id: id, type: type}, reply => {
            if (reply.ok) replaceChip(reply.suggestion); else errorText = failure(reply, "Could not change that.");
        });
    }
    function editPlace(id): void {
        const chip = chips.find(entry => entry.id === id);
        if (!chip) return;
        place.targetId = id;
        place.askCity = chip.field !== "nationality";
        place.title = chip.field === "birthplace" ? "Born in" : fieldLabel(chip.field) === "Country" ? "Where?" : fieldLabel(chip.field);
        place.openFor(chip.resolved || {city: "", country: chip.value && chip.value.value ? chip.value.value : ""});
    }
    function placeChosen(id, city, country): void {
        if (!store) return;
        store.ask("capture-edit", {suggestion_id: id, city: city, country: country}, reply => {
            if (reply.ok) { replaceChip(reply.suggestion); errorText = ""; } else errorText = failure(reply, "That place did not work.");
        });
    }
    Timer { id: toastTimer; interval: 20000; onTriggered: { box.toastText = ""; box.undoId = ""; } }

    // ---- gaps ---------------------------------------------------------------------------------------------------------------
    function usePrompt(prompt): void {
        if (mode !== "input") return;
        ta.text = Capture.withPrompt(ta.text, prompt);
        ta.forceActiveFocus();
        ta.cursorPosition = ta.length;
    }

    // ---- dictation ----------------------------------------------------------------------------------------------------------
    function micClicked(): void {
        if (mode !== "input" || !store || dictPhase === "transcribing") return;
        errorText = "";
        store.ask("dictation", {action: "toggle"}, reply => {
            if (!reply.ok) { errorText = failure(reply, "Dictation is not available."); dictPhase = "idle"; dictId = ""; return; }
            dictId = reply.request_id || "";
            dictPhase = reply.phase === "idle" ? "idle" : reply.phase;
            if (dictId.length) pollTimer.restart();
            ta.forceActiveFocus();
        });
    }
    function takeDictation(text): void {
        const spoken = String(text || "").trim();
        if (!spoken.length) return;
        const before = ta.text.length ? ta.text.charAt(Math.min(ta.cursorPosition, ta.text.length) - 1) : "";
        ta.insert(ta.cursorPosition, (before.length && !/\s/.test(before) ? " " : "") + spoken);
        ta.forceActiveFocus();
    }
    Timer {
        id: pollTimer
        interval: 400
        repeat: true
        running: box.dictId.length > 0
        onTriggered: {
            if (box.pollBusy || !box.store) return;
            box.pollBusy = true;
            const token = box.dictId;
            box.store.ask("dictation", {action: "poll", request_id: token}, reply => {
                box.pollBusy = false;
                if (box.dictId !== token) return;
                if (!reply.ok) { box.dictPhase = "idle"; box.dictId = ""; box.errorText = box.failure(reply, "Dictation stopped."); return; }
                box.dictLevel = reply.level || 0;
                if (reply.phase === "ready") {
                    box.takeDictation(reply.text);
                    box.store.ask("dictation", {action: "done", request_id: token, text: reply.text || ""}, done => {});
                    box.dictPhase = "idle";
                    box.dictId = "";
                } else if (reply.phase === "idle" || reply.phase === "error") {
                    if (reply.error) box.errorText = reply.error;
                    box.dictPhase = "idle";
                    box.dictId = "";
                } else {
                    box.dictPhase = reply.phase;
                }
            });
        }
    }

    // ---- test hook (profileDump) ---------------------------------------------------------------------------------------------
    function dump(): string {
        return JSON.stringify({mode: mode, text: ta.text, error: errorText, toast: toastText, undo: undoId, capture: captureId,
            dictation: dictPhase, source: lookupSource, tookMs: tookMs, focus: ta.activeFocus, big: big, reach: reach,
            chips: chips.map(chip => ({id: chip.id, field: chip.field, label: chip.label, sub: chip.sub, op: chip.op, state: states[chip.id] || "",
                span: chip.span16, number: Capture.numberOf(chips, chip.id), type: chip.entry_type || "", gain: chip.gain})),
            gaps: gaps.chips.map(chip => chip.label), more: gaps.more, segments: segs.length});
    }
    function partRect(name): string {
        return Tools.rect(Tools.find(box, name) || Tools.find(place.contentItem, name));
    }

    // ---- the numbered spans over the text ------------------------------------------------------------------------------------
    property var segs: []
    function layoutSegments(): void {
        if (mode === "input" || !chips.length) { segs = []; return; }
        const found = [];
        const list = Capture.spans(chips, shownText.length);
        for (let each = 0; each < list.length; each++) {
            const span = list[each];
            const chip = chips.find(entry => entry.id === span.id);
            const color = sectionColor(chip.section);
            let line = null;
            let first = true;
            const flush = () => {
                if (!line) return;
                found.push({x: line.x0, y: line.y, w: Math.max(GooseMetrics.px(6), line.x1 - line.x0), h: line.h, color: color,
                            number: first ? each + 1 : 0, id: span.id});
                first = false;
                line = null;
            };
            for (let at = span.start; at < span.end; at++) {
                const here = view.positionToRectangle(at);
                const next = view.positionToRectangle(at + 1);
                const right = Math.abs(next.y - here.y) < 2 && at + 1 <= shownText.length ? next.x : here.x + metrics.advanceWidth(shownText.charAt(at));
                if (line && Math.abs(line.y - here.y) > 2) flush();
                if (!line) line = {x0: here.x, y: here.y, h: here.height, x1: right};
                else line.x1 = right;
            }
            flush();
        }
        segs = found;
    }
    Timer { id: reflow; interval: 30; onTriggered: box.layoutSegments() }
    FontMetrics { id: metrics; font: view.font }

    ColumnLayout {
        id: column
        anchors { left: parent.left; right: parent.right; top: parent.top }
        spacing: 0

        // header
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: GooseMetrics.px(38)
            Rectangle { anchors { left: parent.left; right: parent.right; bottom: parent.bottom } height: GooseMetrics.border; color: P.line }
            RowLayout {
                anchors { fill: parent; leftMargin: GooseMetrics.px(14); rightMargin: GooseMetrics.px(14) }
                spacing: GooseMetrics.px(8)
                PIcon { name: "sparkles"; size: GooseMetrics.px(14); stroke: 1.9; color: P.accentText }
                MonoLabel { text: "Quick capture"; color: P.muted; font.pixelSize: GooseMetrics.px(10.5); font.letterSpacing: 1.3 }
                Item { Layout.fillWidth: true }
                MonoLabel {
                    visible: box.mode === "input" && !box.compact
                    text: "Haiku turns it into fields"
                    color: P.subtle
                }
            }
        }

        GridLayout {
            Layout.fillWidth: true
            Layout.margins: GooseMetrics.px(box.compact ? 12 : 14)
            columns: box.wide && box.mode === "results" ? 2 : 1
            columnSpacing: GooseMetrics.px(16)
            rowSpacing: GooseMetrics.px(14)

            // ---- left: the box, gaps, chips, actions
            ColumnLayout {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignTop
                spacing: GooseMetrics.px(12)

                Rectangle {
                    id: field
                    Layout.fillWidth: true
                    implicitHeight: inner.implicitHeight + GooseMetrics.px(box.big ? 30 : 0)
                    radius: GooseMetrics.px(box.big ? 16 : 14)
                    color: "#0E1012"
                    border.width: GooseMetrics.border
                    border.color: box.big ? P.accentLine : P.lineStrong
                    objectName: "captureBox"
                    Rectangle {          // the soft Ember halo of a box in use
                        anchors.fill: parent
                        anchors.margins: -GooseMetrics.px(3)
                        z: -1
                        visible: box.big
                        radius: parent.radius + GooseMetrics.px(3)
                        color: "transparent"
                        border.width: GooseMetrics.px(3)
                        border.color: Qt.rgba(0.851, 0.545, 0.373, 0.08)
                    }
                    ColumnLayout {
                        id: inner
                        anchors { left: parent.left; right: parent.right; top: parent.top; margins: GooseMetrics.px(box.big ? 16 : 0) }
                        anchors.topMargin: GooseMetrics.px(box.big ? 14 : 0)
                        spacing: GooseMetrics.px(4)
                        RowLayout {
                            visible: box.big
                            spacing: GooseMetrics.px(8)
                            PIcon { name: "pen-line"; size: GooseMetrics.px(13); stroke: 2; color: P.subtle }
                            MonoLabel { text: "What do you know about " + box.first + "?"; color: P.subtle; font.pixelSize: GooseMetrics.px(10) }
                            Rectangle {
                                visible: box.lookupSource.length > 0
                                objectName: "captureSourceTag"
                                implicitHeight: GooseMetrics.px(22)
                                implicitWidth: tagRow.implicitWidth + GooseMetrics.px(16)
                                radius: height / 2
                                color: P.accentSoft
                                border.width: GooseMetrics.border
                                border.color: P.accentLine
                                Row {
                                    id: tagRow
                                    anchors.centerIn: parent
                                    spacing: GooseMetrics.px(5)
                                    Text { anchors.verticalCenter: parent.verticalCenter; text: "From " + (box.sourceLabels[box.lookupSource] || ""); color: P.accentText; font.family: Style.font; font.pixelSize: GooseMetrics.px(11.5); font.weight: Font.Bold }
                                    PIcon { visible: box.mode === "input"; anchors.verticalCenter: parent.verticalCenter; name: "x"; size: GooseMetrics.px(10); stroke: 2.6; color: P.accentText }
                                }
                                MouseArea { anchors.fill: parent; enabled: box.mode === "input"; cursorShape: Qt.PointingHandCursor; onClicked: box.lookupSource = "" }
                            }
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: GooseMetrics.px(10)
                            PIcon { visible: !box.big; Layout.leftMargin: GooseMetrics.px(16); name: "pen-line"; size: GooseMetrics.px(17); stroke: 1.8; color: P.subtle }
                            Item {
                                Layout.fillWidth: true
                                implicitHeight: Math.max(GooseMetrics.px(52), box.mode === "input" ? ta.implicitHeight : view.implicitHeight)
                                TextArea {
                                    id: ta
                                    objectName: "captureInput"
                                    anchors { left: parent.left; right: parent.right; verticalCenter: box.big ? undefined : parent.verticalCenter; top: box.big ? parent.top : undefined }
                                    wrapMode: TextEdit.Wrap
                                    visible: box.mode === "input"
                                    placeholderText: "What do you know about " + box.first + "?"
                                    placeholderTextColor: P.subtle
                                    color: P.text
                                    opacity: box.mode === "reading" ? 0.65 : 1
                                    selectByMouse: true
                                    background: null
                                    leftPadding: 0
                                    rightPadding: 0
                                    topPadding: box.big ? GooseMetrics.px(18) : GooseMetrics.px(4)
                                    bottomPadding: GooseMetrics.px(4)
                                    font.family: Style.font
                                    font.pixelSize: GooseMetrics.px(box.big ? 21 : 15)
                                    font.weight: Font.Medium
                                    font.letterSpacing: box.big ? -0.3 : 0
                                    onTextChanged: reflow.restart()
                                    onWidthChanged: reflow.restart()
                                    onContentHeightChanged: reflow.restart()
                                    Keys.onPressed: event => {
                                        if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter) && (event.modifiers & Qt.ControlModifier)) {
                                            box.submit();
                                            event.accepted = true;
                                        }
                                    }
                                }
                                // the read-only copy of the text that the underlines sit on (rich text for the airy line height)
                                TextEdit {
                                    id: view
                                    objectName: "captureText"
                                    visible: box.mode !== "input"
                                    anchors { left: parent.left; right: parent.right; top: parent.top }
                                    textFormat: TextEdit.RichText
                                    readOnly: true
                                    selectByMouse: false
                                    wrapMode: TextEdit.Wrap
                                    color: P.text
                                    opacity: box.mode === "reading" ? 0.65 : 1
                                    topPadding: GooseMetrics.px(18)
                                    bottomPadding: GooseMetrics.px(4)
                                    leftPadding: 0
                                    rightPadding: 0
                                    font.family: Style.font
                                    font.pixelSize: GooseMetrics.px(21)
                                    font.weight: Font.Medium
                                    font.letterSpacing: -0.3
                                    text: box.html
                                    onTextChanged: reflow.restart()
                                    onWidthChanged: reflow.restart()
                                    onContentHeightChanged: reflow.restart()
                                }
                                // underlines and numbers of the recognised words
                                Repeater {
                                    model: box.segs
                                    delegate: Item {
                                        id: seg
                                        required property var modelData
                                        x: modelData.x; y: modelData.y; width: modelData.w; height: modelData.h
                                        objectName: "captureSpan_" + modelData.id
                                        Rectangle {
                                            anchors { left: parent.left; right: parent.right; bottom: parent.bottom; bottomMargin: GooseMetrics.px(2) }
                                            height: GooseMetrics.px(3); radius: GooseMetrics.px(2)
                                            color: seg.modelData.color
                                        }
                                        Rectangle {
                                            visible: seg.modelData.number > 0
                                            x: 0; y: -GooseMetrics.px(11)
                                            width: Math.max(GooseMetrics.px(18), numText.implicitWidth + GooseMetrics.px(10)); height: GooseMetrics.px(16)
                                            radius: GooseMetrics.px(5)
                                            color: seg.modelData.color
                                            Text { id: numText; anchors.centerIn: parent; text: seg.modelData.number; color: "#14100c"; font.family: Style.mono; font.pixelSize: GooseMetrics.px(10); font.weight: Font.Bold }
                                        }
                                    }
                                }
                            }
                            MicButton { visible: !box.big; Layout.rightMargin: GooseMetrics.px(8); strong: true }
                        }
                        // toolbar of the open box: mic, waveform, state
                        RowLayout {
                            visible: box.big
                            Layout.fillWidth: true
                            Layout.topMargin: GooseMetrics.px(4)
                            spacing: GooseMetrics.px(10)
                            MicButton { strong: false }
                            Row {
                                id: wave
                                visible: !box.compact || box.dictPhase === "recording"
                                spacing: GooseMetrics.px(2)
                                Layout.alignment: Qt.AlignVCenter
                                property real tick: 0
                                Timer { interval: 90; repeat: true; running: box.dictPhase === "recording"; onTriggered: wave.tick += 1 }
                                Repeater {
                                    model: [6, 10, 16, 9, 20, 12, 7, 15, 19, 11, 6, 13, 17, 8, 5]
                                    delegate: Rectangle {
                                        required property int modelData
                                        required property int index
                                        readonly property real live: box.dictPhase === "recording"
                                            ? 0.35 + 0.65 * Math.abs(Math.sin(wave.tick * 0.9 + index * 1.3)) * (0.4 + box.dictLevel) : 1
                                        width: GooseMetrics.px(3); height: Math.max(GooseMetrics.px(3), GooseMetrics.px(modelData) * live); radius: GooseMetrics.px(2)
                                        anchors.verticalCenter: parent ? parent.verticalCenter : undefined
                                        color: box.dictPhase === "recording" ? "#F2889B" : P.accent
                                        opacity: box.dictPhase === "idle" ? 0.4 : 0.85
                                        Behavior on height { NumberAnimation { duration: 80 } }
                                    }
                                }
                            }
                            MonoLabel {
                                visible: !box.compact || box.dictPhase !== "idle"
                                text: box.dictPhase === "recording" ? "Listening · tap to stop" : box.dictPhase === "transcribing" ? "Transcribing…" : "Dictate"
                                color: box.dictPhase === "recording" ? "#F2889B" : P.subtle
                                objectName: "captureDictLabel"
                            }
                            Item { Layout.fillWidth: true }
                            Row {
                                visible: box.mode === "results"
                                spacing: GooseMetrics.px(7)
                                PIcon { anchors.verticalCenter: parent.verticalCenter; name: "sparkles"; size: GooseMetrics.px(13); stroke: 2; color: P.accentText }
                                MonoLabel { anchors.verticalCenter: parent.verticalCenter; text: box.compact ? box.chips.length + " suggestions" : Capture.readLine(box.tookMs, box.chips.length); color: P.accentText; objectName: "captureReadLine" }
                            }
                            Row {
                                visible: box.mode === "reading"
                                spacing: GooseMetrics.px(7)
                                objectName: "captureReading"
                                PIcon {
                                    id: readIcon
                                    anchors.verticalCenter: parent.verticalCenter
                                    name: "sparkles"; size: GooseMetrics.px(13); stroke: 2; color: P.accentText
                                    SequentialAnimation on opacity { running: box.mode === "reading"; loops: Animation.Infinite; NumberAnimation { to: 0.25; duration: 520 } NumberAnimation { to: 1; duration: 520 } }
                                }
                                MonoLabel { anchors.verticalCenter: parent.verticalCenter; text: "Reading…"; color: P.accentText }
                            }
                            Row {
                                visible: box.mode === "input" && ta.text.trim().length > 0
                                spacing: GooseMetrics.px(8)
                                MonoLabel { anchors.verticalCenter: parent.verticalCenter; text: "Ctrl + Enter"; color: P.subtle }
                                Rectangle {
                                    id: readButton
                                    objectName: "captureRead"
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: readRow.implicitWidth + GooseMetrics.px(22); height: GooseMetrics.px(32); radius: GooseMetrics.px(10)
                                    color: readArea.containsMouse ? "#E49B70" : P.accent
                                    Row {
                                        id: readRow
                                        anchors.centerIn: parent
                                        spacing: GooseMetrics.px(6)
                                        PIcon { anchors.verticalCenter: parent.verticalCenter; name: "sparkles"; size: GooseMetrics.px(14); stroke: 2.2; color: P.onAccent }
                                        Text { anchors.verticalCenter: parent.verticalCenter; text: "Read"; color: P.onAccent; font.family: Style.font; font.pixelSize: GooseMetrics.px(13); font.weight: Font.Bold }
                                    }
                                    MouseArea { id: readArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: box.submit() }
                                }
                            }
                        }
                    }
                    // a slow glow along the bottom edge while Haiku reads
                    Rectangle {
                        visible: box.mode === "reading"
                        anchors { left: parent.left; right: parent.right; bottom: parent.bottom; leftMargin: parent.radius; rightMargin: parent.radius }
                        height: GooseMetrics.px(2)
                        color: P.accent
                        SequentialAnimation on opacity { running: box.mode === "reading"; loops: Animation.Infinite; NumberAnimation { to: 0.15; duration: 700 } NumberAnimation { to: 0.8; duration: 700 } }
                    }
                }

                // an error or a hint, one quiet line
                RowLayout {
                    visible: box.errorText.length > 0
                    Layout.fillWidth: true
                    spacing: GooseMetrics.px(8)
                    PIcon { name: "circle-dot"; size: GooseMetrics.px(13); stroke: 2; color: "#F2889B" }
                    Text { Layout.fillWidth: true; text: box.errorText; color: "#F7B6C2"; font.family: Style.font; font.pixelSize: GooseMetrics.px(12.5); wrapMode: Text.WordWrap; objectName: "captureError" }
                }

                // gaps: unknown fields that start the box off
                Flow {
                    visible: box.mode === "input" && box.gaps.chips.length > 0
                    Layout.fillWidth: true
                    spacing: GooseMetrics.px(7)
                    objectName: "captureGaps"
                    MonoLabel { height: GooseMetrics.px(28); verticalAlignment: Text.AlignVCenter; text: "Start with"; rightPadding: GooseMetrics.px(4) }
                    Repeater {
                        model: box.gaps.chips
                        delegate: Item {
                            id: gap
                            required property var modelData
                            width: gapRow.implicitWidth + GooseMetrics.px(22); height: GooseMetrics.px(28)
                            objectName: "captureGap_" + modelData.key
                            DashedRect { anchors.fill: parent; radius: height / 2; dash: P.accentLine; fill: gapArea.containsMouse ? P.accentSoft : "transparent" }
                            Row {
                                id: gapRow
                                anchors.centerIn: parent
                                spacing: GooseMetrics.px(6)
                                PIcon { anchors.verticalCenter: parent.verticalCenter; name: gap.modelData.icon; size: GooseMetrics.px(13); stroke: 2; color: P.accentText }
                                Text { anchors.verticalCenter: parent.verticalCenter; text: gap.modelData.label; color: P.accentText; font.family: Style.font; font.pixelSize: GooseMetrics.px(12); font.weight: Font.DemiBold }
                            }
                            MouseArea { id: gapArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: box.usePrompt(gap.modelData.prompt) }
                        }
                    }
                    Rectangle {
                        visible: box.gaps.more > 0
                        width: moreText.implicitWidth + GooseMetrics.px(22); height: GooseMetrics.px(28); radius: height / 2
                        color: moreArea.containsMouse ? P.controlHover : "transparent"
                        border.width: GooseMetrics.border; border.color: P.line
                        objectName: "captureGapsMore"
                        Text { id: moreText; anchors.centerIn: parent; text: "+ " + box.gaps.more + " more"; color: P.subtle; font.family: Style.font; font.pixelSize: GooseMetrics.px(12); font.weight: Font.DemiBold }
                        MouseArea { id: moreArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: box.gapsMore = true }
                    }
                }

                // the chips
                CaptureChips {
                    visible: box.mode === "results" && box.chips.length > 0
                    Layout.fillWidth: true
                    chips: box.chips
                    states: box.states
                    schema: box.schema
                    locked: box.decideBusy
                    onAcceptRequested: id => box.accept(id)
                    onDismissRequested: id => box.dismiss(id)
                    onPlaceRequested: id => box.editPlace(id)
                    onTypeRequested: (id, type) => box.pickType(id, type)
                }

                // actions
                RowLayout {
                    visible: box.mode === "results"
                    Layout.fillWidth: true
                    spacing: GooseMetrics.px(10)
                    objectName: "captureActions"
                    Rectangle {
                        id: allButton
                        objectName: "captureAcceptAll"
                        visible: box.pendingChips.length > 0
                        Layout.preferredHeight: GooseMetrics.px(50)
                        Layout.preferredWidth: allRow.implicitWidth + GooseMetrics.px(42)
                        radius: GooseMetrics.px(14)
                        color: allArea.down ? "#C57A50" : allArea.containsMouse ? "#E49B70" : P.accent
                        opacity: box.decideBusy ? 0.6 : 1
                        Row {
                            id: allRow
                            anchors.centerIn: parent
                            spacing: GooseMetrics.px(10)
                            PIcon { anchors.verticalCenter: parent.verticalCenter; name: "check"; size: GooseMetrics.px(20); stroke: 2.8; color: P.onAccent }
                            Text { anchors.verticalCenter: parent.verticalCenter; text: "Accept all " + box.pendingChips.length; color: P.onAccent; font.family: Style.font; font.pixelSize: GooseMetrics.px(16); font.weight: Font.Bold }
                            KeyCap { visible: !box.compact; anchors.verticalCenter: parent.verticalCenter; label: "Ctrl + Enter"; onAccent: true }
                        }
                        MouseArea { id: allArea; anchors.fill: parent; hoverEnabled: true; enabled: !box.decideBusy; cursorShape: Qt.PointingHandCursor; onClicked: box.acceptAll() }
                    }
                    Rectangle {
                        id: doneButton
                        objectName: "captureDone"
                        visible: box.pendingChips.length === 0
                        Layout.preferredHeight: GooseMetrics.px(50)
                        Layout.preferredWidth: doneRow.implicitWidth + GooseMetrics.px(42)
                        radius: GooseMetrics.px(14)
                        color: doneArea.containsMouse ? "#E49B70" : P.accent
                        Row {
                            id: doneRow
                            anchors.centerIn: parent
                            spacing: GooseMetrics.px(10)
                            PIcon { anchors.verticalCenter: parent.verticalCenter; name: "plus"; size: GooseMetrics.px(18); stroke: 2.6; color: P.onAccent }
                            Text { anchors.verticalCenter: parent.verticalCenter; text: "Something else"; color: P.onAccent; font.family: Style.font; font.pixelSize: GooseMetrics.px(15); font.weight: Font.Bold }
                        }
                        MouseArea { id: doneArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: box.finish() }
                    }
                    Rectangle {
                        id: editButton
                        objectName: "captureEdit"
                        Layout.preferredHeight: GooseMetrics.px(50)
                        Layout.preferredWidth: editRow.implicitWidth + GooseMetrics.px(36)
                        radius: GooseMetrics.px(14)
                        color: editArea.containsMouse ? P.controlHover : P.control
                        border.width: GooseMetrics.border; border.color: P.lineStrong
                        Row {
                            id: editRow
                            anchors.centerIn: parent
                            spacing: GooseMetrics.px(8)
                            PIcon { anchors.verticalCenter: parent.verticalCenter; name: "pencil"; size: GooseMetrics.px(16); stroke: 2; color: P.muted }
                            Text { anchors.verticalCenter: parent.verticalCenter; text: "Edit text"; color: P.muted; font.family: Style.font; font.pixelSize: GooseMetrics.px(15); font.weight: Font.DemiBold }
                        }
                        MouseArea { id: editArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: box.editText() }
                    }
                    Item { Layout.fillWidth: true }
                    Row {
                        visible: !box.compact && box.pendingChips.length > 0
                        spacing: GooseMetrics.px(8)
                        PIcon { anchors.verticalCenter: parent.verticalCenter; name: "mouse-pointer-2"; size: GooseMetrics.px(15); stroke: 1.8; color: P.subtle }
                        Text { anchors.verticalCenter: parent.verticalCenter; text: "or tap each chip"; color: P.subtle; font.family: Style.font; font.pixelSize: GooseMetrics.px(13) }
                    }
                }

                // the toast: what was just added, and the way back
                Rectangle {
                    visible: box.toastText.length > 0
                    Layout.preferredHeight: GooseMetrics.px(40)
                    Layout.preferredWidth: toastRow.implicitWidth + GooseMetrics.px(28)
                    radius: GooseMetrics.px(12)
                    color: "#1A1E21"
                    border.width: GooseMetrics.border; border.color: P.rgba("#A8B99A", 0.5)
                    objectName: "captureToast"
                    Row {
                        id: toastRow
                        anchors.centerIn: parent
                        spacing: GooseMetrics.px(10)
                        PIcon { anchors.verticalCenter: parent.verticalCenter; name: "check"; size: GooseMetrics.px(16); stroke: 2.6; color: "#A8B99A" }
                        Text { anchors.verticalCenter: parent.verticalCenter; text: box.toastText + (box.undoId.length ? " · " : ""); color: P.text; font.family: Style.font; font.pixelSize: GooseMetrics.px(14); font.weight: Font.DemiBold; objectName: "captureToastText" }
                        Rectangle {
                            visible: box.undoId.length > 0
                            anchors.verticalCenter: parent.verticalCenter
                            width: undoRow.implicitWidth + GooseMetrics.px(16); height: GooseMetrics.px(26); radius: GooseMetrics.px(8)
                            color: undoArea.containsMouse ? P.rgba("#FFFFFF", 0.12) : P.rgba("#FFFFFF", 0.06)
                            objectName: "captureUndo"
                            Row {
                                id: undoRow
                                anchors.centerIn: parent
                                spacing: GooseMetrics.px(5)
                                PIcon { anchors.verticalCenter: parent.verticalCenter; name: "undo-2"; size: GooseMetrics.px(13); stroke: 2.2; color: P.accentText }
                                Text { anchors.verticalCenter: parent.verticalCenter; text: "Undo"; color: P.accentText; font.family: Style.font; font.pixelSize: GooseMetrics.px(13); font.weight: Font.Bold }
                            }
                            MouseArea { id: undoArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: box.undo() }
                        }
                    }
                }
            }

            // ---- right: what it adds to the profile
            CaptureAfter {
                visible: box.mode === "results" && box.chips.length > 0
                Layout.fillWidth: !box.wide
                Layout.preferredWidth: box.wide ? GooseMetrics.px(330) : -1
                Layout.alignment: Qt.AlignTop
                schema: box.schema
                chips: box.chips
                reach: box.reach
                compact: box.compact
            }
        }
    }

    CapturePlace {
        id: place
        parent: Overlay.overlay
        schema: box.schema
        property string targetId: ""
        onChosen: (city, country) => box.placeChosen(targetId, city, country)
    }

    Shortcut {
        sequences: ["Ctrl+Return", "Ctrl+Enter"]
        enabled: box.visible && box.mode === "results" && box.pendingChips.length > 0 && !box.decideBusy
        onActivated: box.acceptAll()
    }

    component MicButton: Rectangle {
        id: mic
        property bool strong: false
        readonly property bool on: box.dictPhase !== "idle"
        Layout.preferredWidth: GooseMetrics.px(strong ? 38 : 44)
        Layout.preferredHeight: GooseMetrics.px(strong ? 38 : 44)
        radius: GooseMetrics.px(strong ? 11 : 14)
        color: on ? P.rgba("#F2889B", 0.2) : strong ? (micArea.containsMouse ? "#E49B70" : P.accent) : micArea.containsMouse ? P.controlHover : P.control
        border.width: GooseMetrics.border
        border.color: on ? "#F2889B" : strong ? "transparent" : P.accentLine
        objectName: strong ? "captureMicCompact" : "captureMic"
        opacity: box.mode === "input" ? 1 : 0.5
        Rectangle {          // the ring that breathes while listening
            anchors.centerIn: parent
            visible: box.dictPhase === "recording"
            width: parent.width + GooseMetrics.px(8); height: parent.height + GooseMetrics.px(8); radius: parent.radius + GooseMetrics.px(4)
            color: "transparent"; border.width: GooseMetrics.px(2); border.color: "#F2889B"
            SequentialAnimation on opacity { running: box.dictPhase === "recording"; loops: Animation.Infinite; NumberAnimation { to: 0.15; duration: 650 } NumberAnimation { to: 0.8; duration: 650 } }
        }
        PIcon {
            id: micIcon
            anchors.centerIn: parent
            name: box.dictPhase === "transcribing" ? "loader-circle" : "mic"
            size: GooseMetrics.px(strong ? 18 : 19); stroke: 2
            color: mic.on ? "#F7B6C2" : mic.strong ? P.onAccent : P.accentText
            NumberAnimation on rotation {
                running: box.dictPhase === "transcribing"; loops: Animation.Infinite; from: 0; to: 360; duration: 1100
                onRunningChanged: if (!running) micIcon.rotation = 0
            }
        }
        MouseArea {
            id: micArea
            anchors.fill: parent
            hoverEnabled: true
            enabled: box.mode === "input"
            cursorShape: Qt.PointingHandCursor
            onClicked: box.micClicked()
        }
    }
}
