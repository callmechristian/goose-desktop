import QtQuick
import QtTest
import "../../home/.local/lib/goose-launcher/Protocol.js" as Protocol

// The resident launcher's contracts: the command a chosen row runs (by its identity: an app or a
// file through uwsm-app in the session and directly for checks, an action directly and at once, a
// file by a one-time token, never its path), a row's identity across refreshes, and the socket
// requests it accepts or refuses (bounded, never cut short, never late).
TestCase {
    name: "LauncherProtocol"

    readonly property string dc: "/home/xhr1s/.local/bin/desktop-commands"
    readonly property var uwsm: ["/usr/bin/uwsm-app", "--"]

    function test_an_app_opens_by_its_desktop_id() {
        compare(Protocol.command({kind: "app", id: "firefox.desktop", title: "Firefox"}, {}, dc, uwsm),
                ["/usr/bin/uwsm-app", "--", dc, "--notify-errors", "open-app", "firefox.desktop"]);
        compare(Protocol.command({id: "org.gnome.Nautilus.desktop", label: "Files  ·  App"}, {}, "/fake", []),
                ["/fake", "--notify-errors", "open-app", "org.gnome.Nautilus.desktop"], "an older apps list sends no kind");
        compare(Protocol.command({kind: "app", id: "From The Depths.desktop"}, {}, dc, uwsm),
                ["/usr/bin/uwsm-app", "--", dc, "--notify-errors", "open-app", "From The Depths.desktop"],
                "Steam names game shortcuts with spaces");
        compare(Protocol.command({kind: "app", id: " leading.desktop"}, {}, dc, uwsm), null);
        compare(Protocol.command({kind: "app", id: "../evil"}, {}, dc, uwsm), null);
        compare(Protocol.command({kind: "app"}, {}, dc, uwsm), null);
    }
    function test_an_action_runs_by_its_catalogue_id_at_once() {
        // No uwsm scope: it opens no window of its own (desktop-commands launches through uwsm).
        compare(Protocol.command({kind: "action", id: "window.zone.left", title: "Left half"}, {}, dc, uwsm),
                [dc, "--notify-errors", "run-action", "window.zone.left"]);
        compare(Protocol.command({kind: "action", id: "Window Left"}, {}, dc, uwsm), null);
        compare(Protocol.command({kind: "action", title: "Left half"}, {}, dc, uwsm), null, "no id: nothing is guessed");
        verify(Protocol.runsAtOnce({kind: "action", id: "window.close"}));
        verify(!Protocol.runsAtOnce({kind: "app", id: "firefox.desktop"}));
        verify(!Protocol.runsAtOnce({kind: "file", path: ["a"], dev: 1, ino: 2}));
        verify(!Protocol.runsAtOnce({id: "firefox.desktop"}), "an older apps list's row is an app");
        verify(!Protocol.runsAtOnce(undefined));
    }
    function test_a_file_opens_by_a_token_never_its_path() {
        const payload = {root: [64769, 2]};
        const token = "0123456789abcdef0123456789abcdef";
        const taxes = {kind: "file", path: ["Documents", "Taxes", "2025.pdf"], dev: 64769, ino: 1234567};
        compare(Protocol.fileRequest(taxes, payload),
                {root: "64769:2", entry: "64769:1234567", kind: "file", path: ["Documents", "Taxes", "2025.pdf"]});
        const argv = Protocol.command(taxes, payload, dc, uwsm, token);
        compare(argv, ["/usr/bin/uwsm-app", "--", dc, "--notify-errors", "open-file", "--token", token]);
        verify(argv.join(" ").indexOf("Taxes") < 0, "the path stays out of the command line");
        compare(Protocol.command(taxes, payload, dc, uwsm), null, "no token: nothing runs");
        compare(Protocol.command(taxes, payload, dc, uwsm, "../etc"), null);
        compare(Protocol.command(taxes, payload, dc, uwsm, token.toUpperCase()), null);
        compare(Protocol.fileRequest({kind: "folder", path: ["-rf"], dev: 1, ino: 9}, payload),
                {root: "64769:2", entry: "1:9", kind: "folder", path: ["-rf"]});
        const bad = [{kind: "file", path: ["a/b"], dev: 1, ino: 2}, {kind: "file", path: [".."], dev: 1, ino: 2},
                     {kind: "file", path: [], dev: 1, ino: 2}, {kind: "file", path: ["a"], dev: -1, ino: 2},
                     {kind: "file", path: ["a"], dev: 1.5, ino: 2}, {kind: "file", path: ["a"], dev: "1", ino: 2},
                     {kind: "file", path: ["a\u0000b"], dev: 1, ino: 2}, {kind: "file", path: "a", dev: 1, ino: 2}];
        for (const entry of bad) {
            compare(Protocol.fileRequest(entry, payload), null, JSON.stringify(entry));
            compare(Protocol.command(entry, payload, dc, uwsm, token), null, JSON.stringify(entry));
        }
        compare(Protocol.fileRequest({kind: "file", path: ["a"], dev: 1, ino: 2}, {}), null, "no root identity");
        compare(Protocol.fileRequest({kind: "app", id: "a.desktop"}, payload), null);
    }
    function test_shortcuts_and_unknown_rows_run_nothing() {
        compare(Protocol.command({kind: "shortcut", title: "Close window", keys: ["Super+Q"]}, {}, dc, uwsm), null);
        compare(Protocol.command({kind: "choice", title: "x"}, {}, dc, uwsm), null);
        compare(Protocol.command(null, {}, dc, uwsm), null);
    }
    function test_row_keys_follow_identity() {
        compare(Protocol.rowKey({kind: "app", id: "firefox.desktop", title: "Firefox"}), "app:firefox.desktop");
        compare(Protocol.rowKey({kind: "action", id: "window.close", title: "Close window"}), "action:window.close");
        compare(Protocol.rowKey({kind: "file", path: ["Documents", "a.txt"], dev: 1, ino: 2}), "file:Documents/a.txt");
        compare(Protocol.rowKey({kind: "folder", path: ["Documents"], dev: 1, ino: 3}), "folder:Documents");
        compare(Protocol.rowKey({kind: "shortcut", title: "Close window", subtitle: "Windows"}), "shortcut:Close window\nWindows");
        compare(Protocol.rowKey({id: "firefox.desktop", label: "Firefox  ·  App"}), "app:firefox.desktop");
        verify(Protocol.rowKey({kind: "app", id: "a.desktop"}) !== Protocol.rowKey({kind: "action", id: "a.desktop"}));
    }
    function test_requests_are_parsed() {
        compare(Protocol.parseRequest('{"v":1,"op":"open","mode":"menu"}'), {op: "open", mode: "menu", until: 0});
        compare(Protocol.parseRequest('{"v":1,"op":"open","mode":"keys","until":1759600000123}'),
                {op: "open", mode: "keys", until: 1759600000123});
        compare(Protocol.parseRequest('{"v":1,"op":"dismiss"}'), {op: "dismiss"});
        compare(Protocol.parseRequest('{"v":1,"op":"file","token":"0123456789abcdef0123456789abcdef"}'),
                {op: "file", token: "0123456789abcdef0123456789abcdef"});
        const pick = Protocol.parseRequest(JSON.stringify({v: 1, op: "pick", title: "Close the session?", verb: "Choose",
                                                           rows: [{title: "Cancel", icon: "x"}, {title: "Log out now", subtitle: "", icon: "log-out"}]}));
        compare(pick.op, "pick");
        compare(pick.text, "none", "rows without a text mode: rows only");
        compare(pick.rows, [{title: "Cancel", subtitle: "", icon: "x", search: ""},
                            {title: "Log out now", subtitle: "", icon: "log-out", search: ""}]);
        compare(pick.title, "Close the session?");
        compare([pick.placeholder, pick.message, pick.query, pick.icon], ["", "", "", ""]);
        const prompt = Protocol.parseRequest('{"v":1,"op":"pick","title":"Name workspace 3","query":"Main"}');
        compare([prompt.text, prompt.rows.length, prompt.query], ["only", 0, "Main"]);
        compare(Protocol.parseRequest('{"v":1,"op":"pick","text":"only","rows":[{"title":"x"}]}').rows, [], "a prompt has no rows");
        compare(Protocol.parseRequest('{"v":1,"op":"pick","text":"allow","rows":[{"title":""}]}').rows[0].title, "");
        // fuzzel --only-match with nothing on stdin: a menu that can only be cancelled.
        const empty = Protocol.parseRequest('{"v":1,"op":"pick","rows":[],"text":"none","title":"Voice"}');
        compare([empty.op, empty.text, empty.rows.length, empty.title, empty.selected], ["pick", "none", 0, "Voice", -1]);
        const chooser = Protocol.parseRequest('{"v":1,"op":"pick","rows":[{"title":"Amy"},{"title":"Brian"}],"selected":1,'
                                              + '"until":1759600000123}');
        compare([chooser.selected, chooser.until], [1, 1759600000123]);
        // A row's own search text (goose-pick: fuzzel's --match-nth): Find files matches the path.
        const files = Protocol.parseRequest(JSON.stringify({v: 1, op: "pick", rows: [
            {title: "2025.pdf", subtitle: "~/Documents/Taxes", icon: "file-text", search: "Documents/Taxes/2025.pdf"}]}));
        compare(files.rows[0].search, "Documents/Taxes/2025.pdf");
    }
    function test_a_request_its_caller_gave_up_on_is_late() {
        verify(Protocol.isLate({op: "open", until: 1000}, 1001));
        verify(!Protocol.isLate({op: "open", until: 1000}, 1000));
        verify(!Protocol.isLate({op: "open", until: 0}, 5000), "no deadline: never late");
        verify(!Protocol.isLate({op: "dismiss"}, 5000));
        verify(!Protocol.isLate(null, 5000));
    }
    function test_bad_requests_are_refused_without_their_contents() {
        const bad = ["", "not json", "[]", "null", '{"op":"open","mode":"menu"}', '{"v":2,"op":"open","mode":"menu"}',
                     '{"v":1,"op":"open","mode":"pick"}', '{"v":1,"op":"launch"}', '{"v":1,"op":"pick","rows":{}}',
                     '{"v":1,"op":"pick","rows":["x"]}',
                     '{"v":1,"op":"pick","rows":[{"subtitle":"x"}]}', '{"v":1,"op":"pick","rows":[{"title":"x"}],"text":"maybe"}',
                     '{"v":1,"op":"pick","rows":[{"title":"x"}],"title":5}', '{"v":1,"op":"pick","rows":[{"title":"secret","icon":7}]}',
                     '{"v":1,"op":"pick","rows":[{"title":"x","search":["secret"]}]}',
                     '{"v":1,"op":"open","mode":"menu","until":"soon"}', '{"v":1,"op":"open","mode":"menu","until":-5}',
                     '{"v":1,"op":"pick","rows":[{"title":"secret"}],"until":1.5}',
                     '{"v":1,"op":"pick","rows":[{"title":"secret"}],"selected":1}', '{"v":1,"op":"pick","rows":[{"title":"secret"}],"selected":"0"}',
                     '{"v":1,"op":"pick","rows":[{"title":"secret"}],"selected":-2}',
                     '{"v":1,"op":"file"}', '{"v":1,"op":"file","token":"secret"}', '{"v":1,"op":"file","token":7}'];
        for (const line of bad) {
            const answer = Protocol.parseRequest(line);
            verify(typeof answer.error === "string" && answer.error.length > 0, line);
            verify(answer.error.indexOf("secret") < 0);
        }
    }
    function test_sizes_are_bounded() {
        const many = [];
        for (let i = 0; i <= Protocol.LIMITS.rows; ++i) many.push({title: "row " + i});
        verify(Protocol.parseRequest(JSON.stringify({v: 1, op: "pick", rows: many})).error, "20001 rows");
        verify(!Protocol.parseRequest(JSON.stringify({v: 1, op: "pick", rows: many.slice(1)})).error, "20000 rows");
        const long = "x".repeat(Protocol.LIMITS.text + 1);
        verify(Protocol.parseRequest(JSON.stringify({v: 1, op: "pick", rows: [{title: "a"}], title: long})).error);
        verify(Protocol.parseRequest(JSON.stringify({v: 1, op: "pick", rows: [{title: long}]})).error);
        verify(!Protocol.parseRequest(JSON.stringify({v: 1, op: "pick", rows: [{title: long.slice(1)}]})).error);
        verify(Protocol.parseRequest(JSON.stringify({v: 1, op: "pick", rows: [{title: "a", search: long}]})).error);
        verify(Protocol.parseRequest(JSON.stringify({v: 1, op: "pick", rows: [{title: "a"}], verb: "x".repeat(65)})).error);
        verify(Protocol.parseRequest("x".repeat(Protocol.LIMITS.line + 1)).error);
    }
}
