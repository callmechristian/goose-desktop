pragma ComponentBehavior: Bound
import QtQuick
import QtTest
import "../../home/.local/lib/goose-taskmanager/Model.js" as Model

// Why no Task Manager section label's height may depend on its position. A ListView leaves a stale
// delegate (index -1, still visible) drawn over live rows when a row is removed and the height of
// the row that then takes the first place changes in the same layout pass. ProcessTable used to
// make a section label shorter when it was the list's first row (GooseSectionHeader `first:
// index === 0`), so removing the first section (Agents, say, when the last agent exits) painted the
// removed rows over the new ones.
//
// This is that rule in plain QtQuick: `Table` with a label height that depends on index === 0
// (the old behaviour, shown to leave stale delegates under Qt 6.11) and one with a constant label
// height (what ProcessTable does now, which must leave none). The keyed diff the app applies (removes from
// the end, then the rest) is replayed on both.
//
// v2 adds the placeholder cycle: rows that close under a held list stay as same-height "Closed"
// rows (Model.holdRows), newcomers wait under a "Just started" label, and on release one batch of
// removes, moves and inserts clears them. That cycle is replayed on the constant-height table with
// the app's own flatten, hold and diff, and no stale delegate may be left, scrolled or not.
Item {
    id: top
    width: 400
    height: 1200

    component Table: ListView {
        id: lv
        property bool indexDependentHeight: true
        width: 400
        height: 400
        clip: true
        model: ListModel {}
        delegate: Item {
            id: d
            required property int index
            required property string rkey
            required property bool header
            width: ListView.view.width
            height: header ? (lv.indexDependentHeight && index === 0 ? 20 : 32) : 36
            Text { text: d.rkey }
        }
    }
    Table { id: dependent; indexDependentHeight: true }
    Table { id: constant; indexDependentHeight: false; y: 400 }

    // The table of the placeholder cycle: every Model row field as a role, one height per kind that
    // never looks at the index (a header's label, or a row), gone or not.
    ListView {
        id: held
        width: 400
        height: 400
        y: 800
        clip: true
        model: ListModel {}
        delegate: Item {
            id: h
            required property int index
            required property string rkey
            required property string kind
            required property bool gone
            width: ListView.view.width
            height: kind === "header" ? 32 : 36
            opacity: gone ? 0.4 : 1
            Text { text: h.rkey }
        }
    }

    TestCase {
        name: "SectionLabelHeight"
        when: windowShown

        function fill(lv) {
            lv.model.clear();
            const rows = [["h:agents", true], ["g:claude", false], ["h:apps", true], ["g:x", false], ["g:y", false],
                          ["h:background", true], ["g:z", false], ["g:w", false]];
            for (const row of rows)
                lv.model.append({rkey: row[0], header: row[1]});
        }
        // Delegates still drawn although they belong to no row.
        function stale(lv) {
            let n = 0;
            for (const child of lv.contentItem.children)
                if (child.rkey !== undefined && child.visible && child.index < 0)
                    n++;
            return n;
        }
        // The rows' real positions: each visible delegate sits where the model says.
        function misplaced(lv) {
            let n = 0;
            for (const child of lv.contentItem.children)
                if (child.rkey !== undefined && child.visible && child.index >= 0
                        && lv.model.get(child.index).rkey !== child.rkey)
                    n++;
            return n;
        }
        // Agents goes away: its row first (diffOps removes from the end), then its header.
        function dropFirstSection(lv) {
            lv.model.remove(1, 1);
            lv.model.remove(0, 1);
        }

        function test_a_constant_label_height_leaves_no_stale_delegate() {
            fill(constant);
            wait(50);
            dropFirstSection(constant);
            wait(100);
            compare(stale(constant), 0, "removed rows are not drawn over live ones");
            compare(misplaced(constant), 0);
            // And again, the new first section going too.
            constant.model.remove(2, 1);
            constant.model.remove(1, 1);
            constant.model.remove(0, 1);
            wait(100);
            compare(stale(constant), 0);
            compare(constant.count, 3);
        }

        function test_an_index_dependent_height_is_the_hazard() {
            fill(dependent);
            wait(50);
            dropFirstSection(dependent);
            wait(100);
            // Informational: how many stale delegates the old rule leaves (Qt 6.11 leaves one).
            // The app's rule is the constant height above; this documents why.
            console.info("index-dependent label height, stale delegates:", stale(dependent));
            compare(typeof stale(dependent), "number");
        }
    }

    TestCase {
        name: "PlaceholderCycle"
        when: windowShown

        function proc(pid, name, cpu) {
            return {pid: pid, start: 1000 + pid, ppid: 1, user: "xhr1s", name: name, cmd: "/bin/" + name, state: "S", cpu: cpu, mem: 1e6,
                    threads: 1, unit: "x.scope", kernel: false, protected: false};
        }
        function groups(skip, extra) {
            const out = [];
            const sections = ["agents", "apps", "apps", "background", "system"];
            for (let i = 0; i < 24; i++) {
                if (skip.indexOf(i) >= 0)
                    continue;
                out.push({key: "k" + i, section: sections[i % 5], name: "Group " + i, subtitle: "", icon: "app-window", count: 1,
                          cpu: (i * 7) % 13, mem: 1e6 + i, protected: false, can_end: true, can_restart: false,
                          members: [proc(100 + i, "p" + i, 1)]});
            }
            for (const name of extra || [])
                out.push({key: name, section: "apps", name: name, subtitle: "", icon: "app-window", count: 1, cpu: 99, mem: 1e6,
                          protected: false, can_end: true, can_restart: false, members: [proc(900, name, 1)]});
            return out;
        }
        function apply(lv, ops) {
            for (const o of ops) {
                if (o.op === "remove") lv.model.remove(o.index, 1);
                else if (o.op === "insert") lv.model.insert(o.index, o.row);
                else if (o.op === "move") lv.model.move(o.from, o.to, 1);
                else if (o.op === "set") lv.model.set(o.index, o.fields);
            }
        }
        function stale(lv) {
            let n = 0;
            for (const child of lv.contentItem.children)
                if (child.rkey !== undefined && child.visible && child.index < 0)
                    n++;
            return n;
        }
        function misplaced(lv) {
            let n = 0;
            for (const child of lv.contentItem.children)
                if (child.rkey !== undefined && child.visible && child.index >= 0
                        && lv.model.get(child.index).rkey !== child.rkey)
                    n++;
            return n;
        }
        function replay(lv, shown, rows) {
            apply(lv, Model.diffOps(shown, rows));
            wait(60);
            compare(stale(lv), 0, "no stale delegate");
            compare(misplaced(lv), 0, "every delegate where the model says");
            compare(lv.count, rows.length);
            return rows;
        }

        function test_a_held_cycle_leaves_no_stale_delegate() {
            let shown = replay(held, [], Model.flattenApps(groups([]), {}).rows);
            // Held ticks: the whole Agents section and some apps close, others arrive, values change.
            for (let tick = 1; tick <= 4; tick++) {
                const next = Model.flattenApps(groups([0, 5, 10, 15, 20, 1 + tick, 7 + tick], tick > 2 ? ["new1", "new2"] : ["new1"]), {}).rows;
                const out = Model.holdRows(shown, next, {mode: "apps", anchorIndex: 10});
                shown = replay(held, shown, out.rows);
            }
            verify(shown.some(function (r) { return r.gone; }), "placeholders were shown");
            verify(shown.some(function (r) { return r.rkey === "h:started"; }), "the Just started label was shown");
            // Scrolled into the middle, then the hold lets go: one batch removes the placeholders,
            // the Agents header and the rest, and the newcomers take their place.
            held.contentY = 120;
            wait(30);
            const released = Model.flattenApps(groups([0, 5, 10, 15, 20, 6, 12], ["new1", "new2"]), {}).rows;
            shown = replay(held, shown, released);
            verify(!shown.some(function (r) { return r.gone || r.rkey === "h:started"; }));
            // And back to the top of a list that shrank to almost nothing.
            held.contentY = 0;
            shown = replay(held, shown, Model.flattenApps(groups(Array.from({length: 22}, (v, i) => i)), {}).rows);
        }

        function test_a_placeholder_is_as_tall_as_a_live_row() {
            held.model.clear();
            const live = Model.flattenApps(groups([]), {}).rows;
            let shown = replay(held, [], live);
            const next = Model.flattenApps(groups([2]), {}).rows;
            const out = Model.holdRows(shown, next, {mode: "apps"});
            shown = replay(held, shown, out.rows);
            const heights = {};
            for (const child of held.contentItem.children)
                if (child.rkey !== undefined && child.visible && child.index >= 0)
                    heights[child.rkey] = child.height;
            const goneKey = out.rows.filter(function (r) { return r.gone; })[0].rkey;
            verify(heights[goneKey] !== undefined, "the placeholder is on screen");
            const liveKey = out.rows.filter(function (r) { return !r.gone && r.kind === "group"; })[0].rkey;
            compare(heights[goneKey], heights[liveKey]);
        }
    }
}
