pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import "style"
import "Search.js" as Search
import "Protocol.js" as Protocol

// GoOSe command palette: apps, home files and desktop actions, the keyboard shortcuts guide,
// and every other desktop menu (a "pick"). A host gives it desktop-commands' rows,
// {entries: [{label, icon, id?, title?, subtitle?, category?, keys?, kind?, context?}], message,
// placeholder, mode?}, and hears back the chosen entry index (`picked`, -1 when dismissed):
// main.qml runs it once (GOOSE_PICKER_DATA in, a "GOOSE_PICK:<index>" line out), resident.qml
// stays loaded and opens it again on every key press. Search.filter decides what matches and in
// which order; Search.describe takes each entry's structured fields as they are (an older
// label-only entry is split into the same parts) and Search.present lays the rows out. mode
// "keys" is the keyboard shortcuts guide: sections by category, every key combination, and rows
// that are only listed (a click or the arrows move the cursor, Enter does nothing, and closing
// answers -1).
// mode "pick" shows a desktop menu's own rows in the same look (resident.qml's socket, for
// goose-pick): its title is the rows' group label, its verb Enter's, and besides a row's index
// (`picked`) it can answer typed text (`typed`): a row for the typed text ("allow"), Shift+Enter,
// or a text prompt with no rows ("only"). A pick answers the moment it is chosen; a mode
// palette's row runs once the palette has faded, so nothing launches under it, unless the host
// takes it at once (answersAtOnce: the resident's desktop actions open no window). Closing gives
// the keyboard back at once: the fade (and a pick's short linger, for the menu its caller may
// open next) is only seen.
Scope {
    id: root
    // Stays loaded between opens (resident.qml): closing hides the window instead of quitting.
    property bool resident: false
    signal picked(int index)
    signal typed(string text)
    property var source: ({})          // the payload or pick request the rows came from
    property var entries: []
    property var details: []            // Search.describeAll(entries), display parts per entry
    property var blank: null            // the rows for an empty query, when the host has them ready
    property var matches: []
    property string queryText: ""
    property string message: ""
    property string mode: "menu"        // menu | apps | actions | keys | pick
    // A mode palette's row the host takes the moment it is chosen (function(index) -> bool),
    // instead of once the palette has faded.
    property var answersAtOnce: null
    // When the user last typed or moved the cursor (ms since the epoch): the resident holds a
    // fresh list back while they type.
    property double inputAt: 0
    readonly property bool keysMode: mode === "keys"
    readonly property bool pickMode: mode === "pick"
    // The open pick: its title (the rows' heading), verb, header glyph, whether every row has
    // an icon, and its text: "none" (rows only), "allow" (a row or typed text) or "only" (a
    // text prompt).
    property var pick: ({})
    readonly property string pickTitle: pickMode && typeof pick.title === "string" ? pick.title.trim() : ""
    // A short confirmation (a question over rows only, three at most: "Close the session?") asks
    // it in the field, where the eye lands, instead of in a small label over its rows; typing to
    // filter is rare there. A question longer than the field keeps the label (it wraps), and so
    // does a chooser's title ("Speech language"): it names the list, whatever its number of rows.
    readonly property bool questionInField: pickMode && textMode === "none" && pickTitle.endsWith("?")
                                            && entries.length > 0 && entries.length <= 3 && !payloadPlaceholder.length
                                            && Math.ceil(question.advanceWidth) <= field.width
    readonly property string textMode: pickMode && pick.text ? pick.text : "none"
    readonly property string pickVerb: Search.pickVerb(pick)
    // The rows a pick's sheet has room for: all of them, and the typed text's.
    readonly property int pickRows: entries.length + (textMode === "allow" ? 1 : 0)
    // Every payload brings its own placeholder (or none, for the mode's own): assigning the
    // shown text itself would stop it following the next payload's mode.
    property string payloadPlaceholder: ""
    readonly property string placeholder: payloadPlaceholder.length ? payloadPlaceholder
        : pickMode ? (questionInField ? pickTitle : textMode === "only" ? "Type here…" : "Type to filter…")
        : ({apps: "Find an app…", actions: "Find an action…", keys: "Find a shortcut…"})[mode]
          || "Find an app, file or action…"
    readonly property string searchName: pickMode ? (pickTitle || "Choose")
        : ({apps: "Search apps", actions: "Search actions", keys: "Search shortcuts"})[mode]
          || "Search apps, files and actions"
    // Shown before its rows arrived (the resident's first open of a mode): no empty state yet.
    property bool loading: false
    // Its rows didn't arrive: the palette says so, and Try again (or Enter) asks the host again.
    property bool failed: false
    signal retry()
    property bool ready: false
    property bool closing: false
    // The palette holds the keyboard only while it is open (the window's keyboard focus).
    readonly property bool holdsKeys: ready && !closing
    // How long a pick's window stays mapped after its answer (the fade, then invisible, with the
    // keyboard already given back), whatever the motion setting: the menu its caller opens next
    // (the power menu's confirm, about 50 ms later) takes this palette over instead of mapping a
    // new one.
    readonly property int pickLinger: 200
    // The answer the fade holds (a mode palette's row runs once the palette is gone), and
    // whether it has been given.
    property int choice: -1
    property string choiceText: ""
    property bool choiceTyped: false
    property bool answered: true
    property real unfold: 0             // the results open below the search field (rich motion)
    property real veil: 0               // palette opacity
    property real lift: 0               // entrance: 6px rise and 0.98 -> 1 scale
    // Where the pointer last was in the window: a row takes the cursor only when the pointer
    // really moves over it (Search.pointerMoved), never when the arrows scroll rows under it.
    property point pointerAt: Qt.point(-1, -1)
    function pointerMoved(item, x, y) {
        const at = item.mapToItem(null, x, y);
        const moved = Search.pointerMoved(pointerAt, at);
        pointerAt = at;
        return moved;
    }
    readonly property bool travel: Theme.richMotion
    // What a row shows for an index the list no longer has (while the view drops its extra rows).
    readonly property var blankRow: ({sourceIndex: -1, title: "", subtitle: "", meta: "", metaEssential: false, kind: "",
                                      kindLabel: "", keys: [], glyph: "", icon: "", verb: "", section: "", countNoun: "",
                                      sectionStart: false, sectionCount: 0, tile: false, typed: false, selected: false})
    // While the field is set with its rows (show), its text change must not search the old ones.
    property bool settingText: false

    function search(query) {
        queryText = query;
        if (pickMode)
            matches = Search.presentPick(Search.filter(entries, query, details), details, query, pick);
        else if (blank && !query.trim().length)
            matches = blank;
        else
            matches = Search.present(Search.filter(entries, query, details), details, query, mode);
        // The first row is what Enter runs; a chooser starts on its current value. The guide's
        // rows are only listed, so none is marked until the arrows or a click put the cursor on one.
        let current = matches.length && !keysMode ? 0 : -1;
        if (pickMode && !query.trim().length) {
            const chosen = matches.findIndex(row => row.selected);
            if (chosen >= 0) current = chosen;
        }
        results.currentIndex = current;
        results.positionViewAtBeginning();
        if (current > 0) results.positionViewAtIndex(current, ListView.Contain);
    }
    // Plain text for a StyledText run (the guide's rows): its markup characters escaped.
    function styled(text) {
        return String(text).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
    }
    // A row's answer: its entry, or -1 in the keyboard shortcuts guide, which never runs anything.
    function pickIndex(row) {
        return keysMode || !row ? -1 : row.sourceIndex;
    }
    // A pick's typed text answers with the field as typed; anything else with its row's index.
    function choose(row) {
        if (row && row.typed)
            close(-1, field.text);
        else
            close(pickIndex(row));
    }
    function close(index, text) {
        if (closing || !ready) return;
        closing = true;
        choice = index;
        choiceTyped = text !== undefined;
        choiceText = choiceTyped ? text : "";
        answered = false;
        entrance.stop();
        // A pick's caller hears at once (its next menu may follow while this one fades), and so
        // does a host that takes this row at once.
        if (pickMode || (!choiceTyped && index >= 0 && answersAtOnce && answersAtOnce(index)))
            deliver();
        departure.start();
    }
    function deliver() {
        if (answered) return;
        answered = true;
        if (choiceTyped)
            typed(choiceText);
        else
            picked(choice);
    }
    function finish() {
        // Unmapped first: the window never takes the keyboard back on its way out.
        ready = false;
        closing = false;
        deliver();
        if (pickMode) clear();
    }
    // A palette asked to show while it fades out: the answer the fade held is given first, so an
    // app chosen just before the next Super+R still starts.
    function settle() {
        if (!closing) return;
        departure.stop();
        closing = false;
        deliver();
    }
    // Gone at once, without an answer: the pick's caller went away (the clipboard menu closes
    // itself when screen sharing starts), or the host closes it. An answer already chosen
    // during the fade is still given.
    function hideNow() {
        const held = closing;
        departure.stop();
        entrance.stop();
        ready = false;
        closing = false;
        if (held) deliver();
        if (pickMode) clear();
    }
    // A closed pick keeps none of its rows or typed text.
    function clear() {
        settingText = true;
        field.text = "";
        settingText = false;
        queryText = "";
        matches = [];
        entries = [];
        details = [];
        blank = null;
        source = ({});
        pick = ({});
        message = "";
        payloadPlaceholder = "";
    }
    // Enter: run, open or choose the current row; typed text answers a pick from its typed-text
    // row, from a text prompt, or with Shift+Enter (when the pick takes typed text). The guide's
    // rows are only listed, so Enter does nothing there (Esc closes it).
    function accept(shift) {
        if (closing || !ready) return;
        if (failed) {
            loading = true;
            failed = false;
            retry();
            return;
        }
        if (keysMode) return;
        if (pickMode && (textMode === "only" || (shift && textMode === "allow" && field.text.trim().length))) {
            close(-1, field.text);
            return;
        }
        if (results.currentIndex >= 0 && results.currentIndex < matches.length)
            choose(matches[results.currentIndex]);
    }
    // Keyboard moves scroll the row into view; the pointer only picks the row under it. wrap: past
    // the last row is the first (Tab), and before the first the last (Shift+Tab).
    function move(delta, wrap) {
        inputAt = Date.now();
        if (!results.count) return;
        const at = results.currentIndex + delta;
        const last = results.count - 1;
        moveTo(!wrap ? Math.max(0, Math.min(last, at)) : at > last ? 0 : at < 0 ? last : at);
    }
    function moveTo(index) {
        if (!results.count) return;
        results.currentIndex = Math.max(0, Math.min(results.count - 1, index));
        results.positionViewAtIndex(results.currentIndex, ListView.Contain);
    }
    // A key beyond the arrows, Enter and Esc (Search.keyAction: fuzzel's defaults).
    function keyAction(action) {
        if (action === "cancel") close(-1);
        else if (action === "accept") accept(false);
        else if (action === "acceptOrNext") {
            if (results.count === 1) accept(false);
            else move(1, true);
        }
        else if (action === "next") move(1);
        else if (action === "previous") move(-1);
        else if (action === "previousWrap") move(-1, true);
        else if (action === "pageDown") move(8);
        else if (action === "pageUp") move(-8);
        else if (action === "first") moveTo(0);
        else if (action === "last") moveTo(results.count - 1);
    }
    // The rows and the note of a payload (or a pick); `list` is the host's ready-made
    // {details, blank} for these entries, if it has them.
    function setRows(data, list) {
        source = data;
        entries = Array.isArray(data.entries) ? data.entries : [];
        details = list && list.details ? list.details : Search.describeAll(entries);
        blank = list && list.blank ? list.blank : null;
        message = typeof data.message === "string" ? data.message : "";
        payloadPlaceholder = typeof data.placeholder === "string" ? data.placeholder : "";
        loading = data.loading === true;
        failed = false;
    }
    // The rows a loading palette waits for won't come (the host's fetch failed).
    function loadFailed() {
        if (!loading) return;
        loading = false;
        failed = true;
    }
    // Shows a mode's payload (`list`: the host's ready-made {details, blank} for its entries, if
    // any): afresh with the entrance when the palette is hidden, in place (the window stays, the
    // rows change) when it is already up.
    function show(data, list) {
        begin();
        mode = typeof data.mode === "string" && data.mode.length ? data.mode : "menu";
        pick = ({});
        setRows(data, list);
        reveal("");
    }
    // Shows a pick (Protocol.parseRequest's): its rows, title, verb, glyph and text, with its
    // query already typed and selected, so typing replaces it.
    function showPick(request) {
        begin();
        mode = "pick";
        const rows = Search.describeChoices(request.rows);
        pick = {title: request.title, verb: request.verb, icon: request.icon, text: request.text,
                icons: Search.choiceIcons(rows), selected: typeof request.selected === "number" ? request.selected : -1};
        setRows({entries: request.rows, message: request.message, placeholder: request.placeholder}, {details: rows});
        reveal(request.query);
    }
    function begin() {
        const shown = ready;
        settle();
        entrance.stop();
        if (!shown) {
            unfold = 0;
            veil = 0;
            lift = 0;
        }
        choice = -1;
        choiceTyped = false;
        choiceText = "";
        answered = true;
        pointerAt = Qt.point(-1, -1);
    }
    // The field takes focus before the window shows, so the first key already reaches it; a
    // prefilled query stays selected until the first key replaces it.
    function reveal(text) {
        settingText = true;
        field.text = text;
        settingText = false;
        field.forceActiveFocus();
        search(field.text);
        field.selectAll();
        ready = true;
        Qt.callLater(() => { field.forceActiveFocus(); entrance.start(); });
    }
    // The one-shot launcher (main.qml): one payload, once.
    function load(data) { show(data, null); }
    // Newer rows for an open palette (a resident's background refresh): the query stays, and so
    // does the current row when it is still listed (by its identity: Protocol.rowKey). A current
    // row the new list no longer has leaves none current, so Enter never runs a row the user
    // did not choose (until they move or type again); only a query that matched nothing before
    // gets the first match, as typing it would.
    function refresh(data, list) {
        if (pickMode) return;
        const at = results.currentIndex;
        const row = at >= 0 && at < matches.length && matches[at].sourceIndex >= 0 ? entries[matches[at].sourceIndex] : null;
        const key = row ? Protocol.rowKey(row) : "";
        const nothingBefore = !matches.length;
        setRows(data, list);
        search(queryText);
        if (nothingBefore && !key) return;
        const found = key ? matches.findIndex(match => Protocol.rowKey(entries[match.sourceIndex]) === key) : -1;
        results.currentIndex = found;
        if (found >= 0) results.positionViewAtIndex(found, ListView.Contain);
    }
    function refocus() { field.forceActiveFocus(); }
    function dismiss() { close(-1); }
    function query(text) { field.text = text; }
    function capture(path) { card.grabToImage(result => result.saveToFile(path)); }
    // The palette's state for checks (never a row's text or the query).
    function status() {
        const current = results.currentIndex >= 0 && results.currentIndex < matches.length ? matches[results.currentIndex] : null;
        return JSON.stringify({ready: ready, mode: mode, pick: pickMode, text: textMode, count: matches.length,
                               rows: entries.length, unfold: unfold, veil: veil, closing: closing, loading: loading,
                               failed: failed, keyboard: holdsKeys, question: questionInField, answered: answered,
                               placeholder: placeholder.length, currentSelected: !!current && current.selected === true,
                               first: matches.length ? matches[0].sourceIndex : -1,
                               current: results.currentIndex, currentSource: current ? current.sourceIndex : -1,
                               currentTyped: !!current && current.typed === true, tiles: !!pick.icons,
                               heading: heading.active, verb: footer.verb, focus: field.activeFocus,
                               height: Math.round(sheet.height), queryLength: queryText.length,
                               // Every row in view without scrolling, and the room the footer's note has.
                               fits: results.contentHeight <= results.height + 1, note: Math.round(footerNote.width),
                               selectedLength: field.selectedText.length});
    }
    // GooseSectionHeader keeps its title on one line; a pick's title may be a whole question
    // ("Keep-awake will be turned off. Save your work before continuing."), so its heading lets
    // the header's own title text take a second line instead of eliding it.
    function wrapTitle(item, header) {
        for (let i = 0; i < item.children.length; ++i) {
            const child = item.children[i];
            if (child.text === header.title && child.wrapMode !== undefined) {
                child.wrapMode = Text.Wrap;
                child.maximumLineCount = 2;
                return true;
            }
            if (wrapTitle(child, header)) return true;
        }
        return false;
    }
    ParallelAnimation {
        id: entrance
        NumberAnimation {
            target: root; property: "unfold"; to: 1; duration: root.travel ? Theme.durSlow : 0
            easing.type: Easing.BezierSpline; easing.bezierCurve: Theme.easeEmphasized
        }
        NumberAnimation { target: root; property: "veil"; to: 1; duration: Theme.durBase; easing.type: Theme.easeStandard }
        NumberAnimation {
            target: root; property: "lift"; to: 1; duration: Theme.durBase
            easing.type: Easing.BezierSpline; easing.bezierCurve: Theme.easeEmphasized
        }
    }
    SequentialAnimation {
        id: departure
        NumberAnimation { target: root; property: "veil"; to: 0; duration: Theme.durFast; easing.type: Theme.easeStandard }
        PauseAnimation { duration: root.pickMode ? Math.max(0, root.pickLinger - Theme.durFast) : 0 }
        ScriptAction { script: root.finish() }
    }
    // The input region of a closing palette: none, so clicks reach whatever is under the fade.
    Region { id: passThrough }
    // The question a short confirmation asks in the field (questionInField), as the field sets it.
    TextMetrics {
        id: question
        font: field.font
        text: root.pickTitle
    }
    PanelWindow {
        id: window
        visible: root.ready
        screen: Quickshell.screens.find(s => s.name === Hyprland.focusedMonitor?.name) ?? Quickshell.screens[0]
        anchors { top:true; bottom:true; left:true; right:true }
        color: Theme.clear
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.namespace: "goose-command-menu"
        WlrLayershell.layer: WlrLayer.Overlay
        // Closing gives the keyboard back at once, as fuzzel's exit did: keys typed during the
        // fade reach the app instead of a field that no longer takes them. A palette taken over
        // while it fades (begin) takes the keyboard again.
        WlrLayershell.keyboardFocus: root.closing ? WlrKeyboardFocus.None : WlrKeyboardFocus.Exclusive
        mask: root.closing ? passThrough : null
        // A click anywhere outside the palette dismisses it (on another screen: popup-dismiss.lua).
        MouseArea { anchors.fill: parent; acceptedButtons: Qt.AllButtons; onClicked: root.close(-1) }

        // The palette and its shadow enter together: fade, 6px rise, 0.98 -> 1.
        Item {
            id: sheet
            readonly property real side: window.width < GooseMetrics.px(600) ? Theme.s3 : Theme.s8
            // Every palette's top edge sits where Super+Space's does, so the field never moves.
            readonly property real paletteHeight: Math.min(GooseMetrics.px(520), window.height - 2 * Theme.s6)
            // A pick is as tall as its rows (all of them, unfiltered, so typing never resizes it),
            // up to ten of them, as fuzzel showed: a fixed menu of nine (Super+Z) never hides its
            // last row, and a long list shows ten. That may reach below the palette's height,
            // never below the room the screen has under its top edge. The other modes always
            // take the whole palette.
            readonly property real pickCap: Math.max(paletteHeight, Math.min(window.height - y - Theme.s6,
                card.headerHeight + Theme.hairline + rowsTop + 10 * Theme.rowHeight + Theme.s2
                + Theme.hairline + card.footerHeight))
            readonly property real fullHeight: root.pickMode ? Math.min(pickCap, pickHeight) : paletteHeight
            // Where a pick's first row starts in the body: under its heading, or below the list's
            // own top spacer when it has none.
            readonly property real rowsTop: body.listTop + (heading.active ? 0 : Theme.s2)
            readonly property real pickBody: root.textMode === "only"
                ? (heading.active ? Theme.s2 + heading.height + Theme.s2 : 0)
                : rowsTop + Math.max(root.pickRows, 1) * Theme.rowHeight + Theme.s2
            // Room for the empty state wherever it can show: a rows-only pick whose query matches
            // nothing, or a pick without rows (until typed text gives "allow" its row).
            readonly property bool pickEmptyRoom: root.textMode === "none" || (root.textMode === "allow" && !root.entries.length)
            readonly property real pickHeight: card.headerHeight + Theme.hairline
                                               + Math.max(pickBody, pickEmptyRoom ? body.listTop + emptyState.implicitHeight : 0)
                                               + (pickBody > 0 ? Theme.hairline : 0) + card.footerHeight
            readonly property real foldedHeight: card.headerHeight
            width: Math.min(GooseMetrics.px(720), window.width - 2 * side)
            height: root.travel ? foldedHeight + (fullHeight - foldedHeight) * root.unfold : fullHeight
            x: Math.round((window.width - width) / 2)
            y: Math.round(Math.max(Theme.s6, (window.height - paletteHeight) * 0.38))
            opacity: root.veil
            scale: 0.98 + 0.02 * root.lift
            transformOrigin: Item.Top
            transform: Translate { y: Math.round((1 - root.lift) * Theme.space(1.5)) }

            // An overlay (not a modal dialog): level 2, like popups and menus.
            GooseShadow { anchors.fill: parent; radius: card.radius; level: 2 }

            Rectangle {
                id: card
                readonly property int headerHeight: Theme.space(15)
                readonly property int footerHeight: Theme.s10
                // The results list sits s1 in from the card edge; its inset GooseRows put their
                // pill s1 further in and their content s3 inside the row.
                readonly property int inset: Theme.s1
                readonly property int edge: inset + Theme.s3            // where row content starts and ends
                readonly property int textX: edge + Theme.controlSm + Theme.s3   // titles and the query share this edge
                // Narrow palettes drop the inline meta on every row at once (never row by row).
                readonly property bool showMeta: width >= GooseMetrics.px(440)
                anchors.fill: parent
                radius: Theme.radiusXl
                color: Theme.overlay
                clip: true
                Accessible.role: Accessible.Dialog
                Accessible.name: root.keysMode ? "Keyboard shortcuts" : root.searchName
                // The footer's note (a pick's message, partial files) is part of what it says.
                Accessible.description: root.message

                // Eat interior clicks so they cannot reach the dismissal surface.
                MouseArea { anchors.fill: parent; acceptedButtons: Qt.AllButtons }

                Item {
                    id: header
                    width: parent.width
                    height: card.headerHeight

                    // The goose mark leads the field as its icon does (textMuted while editing),
                    // never in Ember: the accent stays for the current row and focus. The
                    // keyboard shortcuts guide leads with a keyboard, and a pick with its own
                    // glyph (the power menu's power), so the mode shows.
                    GooseIcon {
                        x: card.edge + Math.round((Theme.controlSm - width) / 2)
                        anchors.verticalCenter: parent.verticalCenter
                        name: root.keysMode ? "keyboard" : root.pickMode && root.pick.icon ? root.pick.icon : "goose"
                        size: Theme.iconXl
                        stroke: Theme.iconStroke
                        color: Theme.textMuted
                    }
                    GooseTextField {
                        id: field
                        x: card.textX
                        width: escKey.x - x - Theme.s3
                        height: parent.height
                        background: Item {}
                        leftPadding: 0
                        rightPadding: 0
                        font.pixelSize: Theme.fontTitle
                        placeholderText: root.placeholder
                        // A confirmation's question reads as its text, not as a hint.
                        placeholderTextColor: root.questionInField ? Theme.textMuted : Theme.textSubtle
                        focus: true
                        // A pick's prefill stays selected whatever focus does while the window maps.
                        persistentSelection: true
                        readOnly: root.closing
                        // A menu's field filters its rows; a text prompt's is the answer itself.
                        Accessible.name: !root.pickMode ? root.searchName
                                         : root.textMode === "only" ? (root.pickTitle || "Type here")
                                         : "Filter " + (root.pickTitle || "the choices")
                        onTextChanged: {
                            // One line: a pasted line break would cut a typed answer short (a menu
                            // answers one line), so it becomes a space.
                            if (/[\r\n]/.test(text)) {
                                const at = cursorPosition;
                                text = text.replace(/\r\n|[\r\n]/g, " ");
                                cursorPosition = Math.min(at, text.length);
                                return;
                            }
                            if (root.settingText) return;
                            root.inputAt = Date.now();
                            root.search(text);
                        }
                        Keys.onEscapePressed: root.close(-1)
                        Keys.onDownPressed: root.move(1)
                        Keys.onUpPressed: root.move(-1)
                        // Shift+Enter answers a pick with the typed text itself.
                        Keys.onReturnPressed: event => root.accept((event.modifiers & Qt.ShiftModifier) !== 0)
                        Keys.onEnterPressed: event => root.accept((event.modifiers & Qt.ShiftModifier) !== 0)
                        Keys.onPressed: event => {
                            const action = Search.keyAction(event.key, event.modifiers, selectedText.length > 0);
                            if (action.length) {
                                root.keyAction(action);
                                event.accepted = true;
                            }
                        }
                    }
                    // Esc closes; the chip is also a small ghost button. Keyboard users have Esc
                    // itself, so it takes no Tab stop.
                    AbstractButton {
                        id: escKey
                        // The chip's ink ends on the rows' right content edge.
                        x: parent.width - card.edge - width + Theme.s1
                        anchors.verticalCenter: parent.verticalCenter
                        padding: Theme.s1
                        hoverEnabled: true
                        focusPolicy: Qt.NoFocus
                        enabled: !root.closing
                        Accessible.name: "Close"
                        Accessible.description: "Esc"
                        contentItem: GooseKbd { text: "Esc"; split: false }
                        background: Rectangle {
                            radius: Theme.radiusSm
                            color: escKey.down ? Theme.pressTint : escKey.hovered ? Theme.hoverTint : Theme.clear
                            Behavior on color {
                                enabled: Theme.motion
                                ColorAnimation { duration: Theme.durFast }
                            }
                        }
                        HoverHandler { cursorShape: Qt.PointingHandCursor }
                        onClicked: root.close(-1)
                    }
                }
                Rectangle { y: card.headerHeight; width: parent.width; height: Theme.hairline; color: Theme.line }

                Item {
                    id: body
                    // A pick's heading stays over its rows while they scroll.
                    readonly property real listTop: heading.active ? Theme.s2 + heading.height : 0
                    y: card.headerHeight + Theme.hairline
                    width: parent.width
                    height: sheet.fullHeight - y - (footer.visible ? card.footerHeight + Theme.hairline : 0)
                    opacity: root.travel ? Math.max(0, (root.unfold - 0.12) / 0.88) : 1

                    // A pick's title, the group label of its rows (a question may take two lines),
                    // with the number of matches while a query filters them. Placed where a
                    // list's first label sits.
                    Loader {
                        id: heading
                        readonly property var info: root.pickMode
                            ? Search.pickHeading(root.pick, root.queryText, root.matches.filter(row => !row.typed).length)
                            : ({title: "", count: -1})
                        active: root.pickTitle.length > 0 && !root.questionInField
                        x: card.inset
                        y: Theme.s2
                        width: parent.width - 2 * card.inset
                        sourceComponent: GooseSectionHeader {
                            id: headingLabel
                            style: "label"
                            first: true
                            // On the rows' content edge: their tiles, or without tiles their text
                            // (the query's edge).
                            indent: root.pick.icons ? Theme.s3 : card.textX - card.inset
                            title: heading.info.title
                            count: heading.info.count
                            countLabel: heading.info.count + " " + (heading.info.count === 1 ? "result" : "results")
                            Component.onCompleted: root.wrapTitle(headingLabel, headingLabel)
                        }
                    }

                    ListView {
                        id: results
                        x: card.inset
                        y: body.listTop
                        width: parent.width - 2 * card.inset
                        height: parent.height - y
                        clip: true
                        // A count model: each row reads its fields straight from root.matches, so a
                        // keystroke never converts the whole result list for the view.
                        model: root.matches.length
                        boundsBehavior: Flickable.StopAtBounds
                        keyNavigationEnabled: false
                        // With the first label's own s1, its text starts s3 under the header's hairline
                        // (a pick's heading already sits there).
                        header: Item { width: 1; height: heading.active ? 0 : Theme.s2 }
                        footer: Item { width: 1; height: Theme.s2 }
                        ScrollBar.vertical: GooseScrollBar {}

                        delegate: Item {
                            id: entry
                            required property int index
                            readonly property var modelData: root.matches[index] || root.blankRow
                            readonly property bool current: results.currentIndex === index
                            // Whole pixels, so the rows under a label stay crisp.
                            readonly property int labelHeight: modelData.sectionStart && sectionLabel.item
                                                               ? Math.ceil(sectionLabel.item.implicitHeight) : 0
                            width: results.width
                            height: labelHeight + row.height

                            // The kit's group label: "Actions 122", "Apps 28", "Files 13", "Results 16",
                            // and in the guide "Windows 29", "In Swayimg 6" or "Shortcuts 12". Only
                            // the rows that start a section build one.
                            Loader {
                                id: sectionLabel
                                active: entry.modelData.sectionStart
                                width: parent.width
                                sourceComponent: GooseSectionHeader {
                                    readonly property int total: entry.modelData.sectionCount
                                    style: "label"
                                    first: entry.index === 0
                                    title: entry.modelData.section
                                    count: total
                                    // "122 actions", "1 result", "4 shortcuts"
                                    countLabel: total + " " + entry.modelData.countNoun + (total === 1 ? "" : "s")
                                }
                            }

                            // The kit row: its icon tile, the keyboard cursor (`current`: the selected
                            // nav item's pill and Ember bar) and the press tint. Clicks never take
                            // focus from the search field, and the pointer picks a row by moving over
                            // it (rowPointer), so a list scrolled by the keys never jumps under it.
                            // The guide's rows are only listed: no press look, no pointer pick, and
                            // a click just moves the cursor there.
                            GooseRow {
                                id: row
                                y: entry.labelHeight
                                width: parent.width
                                // The guide's titles may take two lines; the row grows with them.
                                height: root.keysMode ? Math.max(Theme.rowHeight, Math.ceil(title.implicitHeight) + 2 * Theme.s3)
                                                      : Theme.rowHeight
                                inset: true
                                clickable: !root.keysMode
                                chevron: false
                                hoverEnabled: false
                                focusPolicy: Qt.NoFocus
                                current: entry.current
                                // A chooser's current value: the kit's picker check.
                                selected: entry.modelData.selected === true
                                // A pick without icons has no tiles: its text keeps the query's edge.
                                iconName: entry.modelData.tile ? entry.modelData.glyph || entry.modelData.icon || "app-window" : ""
                                // The one trailing pattern of the list: the keys. An action shows its
                                // first combination; the shortcuts guide shows each one ("[Super] [D]
                                // or [Super] [R]").
                                trailing: Loader {
                                    id: keys
                                    active: entry.modelData.keys.length > 0
                                    sourceComponent: Row {
                                        spacing: Theme.space(1.5)
                                        Repeater {
                                            model: entry.modelData.keys
                                            delegate: Row {
                                                id: combo
                                                required property string modelData
                                                required property int index
                                                spacing: Theme.space(1.5)
                                                Text {
                                                    visible: combo.index > 0
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    text: "or"
                                                    textFormat: Text.PlainText
                                                    color: Theme.textSubtle
                                                    font.family: Theme.font
                                                    font.pixelSize: Theme.fontCaption
                                                }
                                                GooseKbd {
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    text: combo.modelData
                                                    size: "sm"
                                                }
                                            }
                                        }
                                    }
                                }
                                Accessible.role: Accessible.ListItem
                                Accessible.name: entry.modelData.title
                                Accessible.description: [entry.modelData.kind === "file" || entry.modelData.kind === "folder"
                                                         ? entry.modelData.kindLabel : "",
                                                         entry.modelData.subtitle, entry.modelData.keys.join(" or ")].filter(Boolean).join(", ")
                                onClicked: {
                                    if (root.keysMode)
                                        results.currentIndex = entry.index;
                                    else
                                        root.choose(entry.modelData);
                                }

                                // The title and its inline meta share one line, from the row's text
                                // edge (the query's) to its keys (GooseRow's own title column has no
                                // inline meta, so its title stays empty). The title comes first and
                                // keeps its whole width; the meta takes the room left: a path elides
                                // in its middle, and a category that no longer fits whole hides.
                                // A pick's meta is its caller's (a value, a size, a folder): it keeps
                                // up to 40% of the line and the title elides first. Narrow palettes
                                // drop the meta on every row at once.
                                // The guide is read rather than scanned: its title and meta flow as
                                // one text over two lines at most, and a key that works only inside
                                // one app keeps its context ("In Swayimg") at any width.
                                Item {
                                    id: label
                                    // A pick's meta that is a folder (Find files' "~/Documents/Taxes")
                                    // is a path as a file row's is.
                                    readonly property bool path: entry.modelData.kind === "file" || entry.modelData.kind === "folder"
                                                                 || (root.pickMode && /^~?\//.test(entry.modelData.meta))
                                    readonly property bool flowMeta: root.keysMode && entry.modelData.meta.length > 0
                                                                     && (entry.modelData.metaEssential || card.showMeta)
                                    readonly property real metaWidth: Math.ceil(meta.implicitWidth)
                                    readonly property real metaShare: root.pickMode && meta.text.length > 0 && card.showMeta
                                                                      ? Math.min(metaWidth, Math.round(width * 0.4)) + Theme.s2 : 0
                                    // Room for the picker check (GooseRow's accessory) when it shows.
                                    readonly property real accessory: row.selected ? Theme.iconSm + Theme.s2 : 0
                                    x: card.textX - card.inset
                                    width: Math.max(0, row.width - row.rightPadding - (keys.active ? keys.width + Theme.s3 : 0)
                                                       - accessory - x)
                                    height: row.height
                                    Text {
                                        id: title
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: Math.max(0, Math.min(Math.ceil(implicitWidth), label.width - label.metaShare))
                                        // The meta is a muted span that wraps as a unit, a space after the title.
                                        text: !root.keysMode ? entry.modelData.title
                                            : root.styled(entry.modelData.title) + (label.flowMeta
                                              ? "&nbsp; <font color=\"" + Theme.textMuted + "\">"
                                                + root.styled(entry.modelData.meta).replace(/ /g, "&nbsp;") + "</font>" : "")
                                        textFormat: root.keysMode ? Text.StyledText : Text.PlainText
                                        wrapMode: root.keysMode ? Text.Wrap : Text.NoWrap
                                        maximumLineCount: root.keysMode ? 2 : 1
                                        elide: Text.ElideRight
                                        color: Theme.text
                                        font.family: Theme.font
                                        font.pixelSize: Theme.fontBody
                                        font.weight: row.selected ? Theme.weightMedium : Theme.weightRegular
                                    }
                                    Text {
                                        id: meta
                                        readonly property real room: label.width - x
                                        x: title.width + Theme.s2
                                        anchors.baseline: title.baseline
                                        width: Math.max(0, Math.min(label.metaWidth, room))
                                        visible: !root.keysMode && text.length > 0 && card.showMeta
                                                 && (root.pickMode || room >= (label.path ? Math.min(label.metaWidth, GooseMetrics.px(64))
                                                                                         : label.metaWidth))
                                        text: entry.modelData.meta
                                        textFormat: Text.PlainText
                                        // Paths keep both ends.
                                        elide: label.path ? Text.ElideMiddle : Text.ElideRight
                                        color: Theme.textMuted
                                        font.family: Theme.font
                                        font.pixelSize: Theme.fontBody
                                    }
                                }
                                // Hover only: presses go through to the row. The guide's rows are
                                // only listed, so the pointer leaves its cursor alone.
                                MouseArea {
                                    id: rowPointer
                                    anchors.fill: parent
                                    acceptedButtons: Qt.NoButton
                                    hoverEnabled: true
                                    enabled: !root.closing && !root.keysMode
                                    onPositionChanged: mouse => {
                                        if (root.pointerMoved(rowPointer, mouse.x, mouse.y))
                                            results.currentIndex = entry.index;
                                    }
                                }
                            }
                        }
                    }

                    GooseEmptyState {
                        id: emptyState
                        readonly property bool showing: !results.count && !root.loading && root.textMode !== "only"
                        // Hidden by opacity, never `visible`: a hidden layout stops updating its implicit
                        // height, which sizes a pick's sheet (pickHeight), so a confirm that took over a
                        // longer menu kept a blank band of the empty state that menu had room for.
                        opacity: showing ? 1 : 0
                        enabled: showing
                        Accessible.ignored: !showing
                        anchors.centerIn: results
                        width: results.width
                        compact: true
                        tone: root.failed ? "danger" : "neutral"
                        // A pick of one or two rows has room for the words alone.
                        iconName: root.failed ? "circle-alert" : root.pickMode && root.pickRows < 3 ? "" : "search"
                        readonly property string shown: root.queryText.trim().length > 48
                                                        ? root.queryText.trim().slice(0, 47) + "…" : root.queryText.trim()
                        title: root.failed ? "Can't load this list"
                             : root.entries.length ? "No matches" : root.pickMode ? "Nothing to choose"
                             : root.keysMode ? "No shortcuts yet" : "Nothing to search yet"
                        // A pick keeps one wording, so its sheet (sized to fit this) never grows.
                        body: root.failed ? "Desktop commands didn't answer."
                            : root.pickMode ? (root.entries.length ? "Try fewer letters or another word." : "")
                            : root.entries.length ? "Nothing matches “" + shown + "”. Try fewer letters or another word."
                            : root.keysMode ? "Desktop shortcuts appear here." : "Apps, files and desktop actions appear here."
                        actionText: root.failed ? "Try again" : ""
                        actionIconName: root.failed ? "refresh-cw" : ""
                        // The button took the focus: typing goes back to the field.
                        onActionTriggered: {
                            root.accept(false);
                            field.forceActiveFocus();
                        }
                    }
                }

                Rectangle {
                    visible: footer.visible && body.height > 0
                    y: sheet.fullHeight - card.footerHeight - Theme.hairline
                    width: parent.width
                    height: Theme.hairline
                    color: Theme.line
                }
                Item {
                    id: footer
                    readonly property var selected: results.currentIndex >= 0 && results.currentIndex < root.matches.length
                                                    ? root.matches[results.currentIndex] : null
                    // What Enter does: the selected row's verb, a text prompt's, or Try again.
                    readonly property string verb: root.failed ? "Try again" : root.textMode === "only" ? root.pickVerb
                                                 : selected ? selected.verb : ""
                    // Nothing to navigate or open, and no note: no footer.
                    visible: results.count > 0 || root.message.length > 0 || root.textMode === "only" || root.failed
                    x: card.edge
                    y: sheet.fullHeight - card.footerHeight
                    width: parent.width - 2 * card.edge
                    height: card.footerHeight
                    opacity: root.unfold

                    // Left: the backend's note (partial files, apps unavailable, a pick's message)
                    // or the navigation keys.
                    Row {
                        id: footerStart
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: Theme.s2
                        GooseNotice {
                            id: footerNote
                            visible: root.message.length > 0
                            anchors.verticalCenter: parent.verticalCenter
                            // All the room beside Enter's hint, never min() with its implicit width:
                            // that stays at the width an earlier, shorter note was laid out in, so a
                            // longer note after it (the power confirm's after the battery summary)
                            // was cut to a few words.
                            width: footer.width - (footerEnd.visible ? footerEnd.width + Theme.s4 : 0)
                            style: "inline"
                            size: "sm"
                            text: root.message
                            maximumLines: 1
                        }
                        GooseKeyHint {
                            visible: !root.message.length && results.count > 1
                            anchors.verticalCenter: parent.verticalCenter
                            keys: "Up+Down"
                            label: "Navigate"
                        }
                    }
                    // Right: what Enter does to the selected row. A key legend, as DESIGN's
                    // launcher footer shows it: the chip first, then the verb. The guide's rows
                    // have none (Esc, in the header, closes it).
                    GooseKeyHint {
                        id: footerEnd
                        visible: footer.verb.length > 0
                        x: parent.width - width
                        anchors.verticalCenter: parent.verticalCenter
                        keys: "Enter"
                        label: footer.verb
                    }
                }

                // The edge is drawn over the fill and the rows, as kit panels do, so it reads
                // the same over any window behind the palette (never the shadow through it).
                Rectangle {
                    anchors.fill: parent
                    radius: card.radius
                    color: Theme.clear
                    border.width: Theme.hairline
                    border.color: Theme.line
                }
            }
        }
    }
}
