"""GaggleLink.js (the Message button's origins and gaggle:// address) run under node, when node is installed, and the wiring of
the button, the store and the focuser as the source has it. The focuser's decisions and the button in the live app run in
tests/qml/tst_contacts_gaggle.qml and tests/test_contacts_gaggle_ui.py."""
import json
import shutil
import subprocess
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
NODE = shutil.which("node")

HARNESS = r"""
const fs = require('fs');
const text = fs.readFileSync(process.argv[1] + '/GaggleLink.js', 'utf8').split('\n').filter(l => !l.startsWith('.')).join('\n');
const L = (new Function(text + '; return {personIds, hasPerson, url, listOf};'))();
const cases = JSON.parse(process.argv[2]);
console.log(JSON.stringify(cases.map(c => c[0] === 'ids' ? L.personIds(c[1]) : c[0] === 'has' ? L.hasPerson(c[1]) : L.url(c[1], c[2]))));
"""


def run(cases):
    result = subprocess.run([NODE, "-e", HARNESS, str(HERE), json.dumps(cases)], capture_output=True, text=True, timeout=60)
    assert result.returncode == 0, result.stderr
    return json.loads(result.stdout)


@unittest.skipUnless(NODE, "needs node")
class GaggleLinkTests(unittest.TestCase):
    def test_origins_to_person_ids(self):
        out = run([["ids", ["gaggle:12"]], ["ids", ["mail:a@b.test", "gaggle:7", "gaggle:9", "gaggle:7"]],
                   ["ids", ["gaggle:", "gaggle:abc", "gaggle:-1", "gaggle: 5", "gaggle:5 ", "Gaggle:5", "gaggle:5:6", "xgaggle:5",
                            "gaggle:1234567890123456789", "gaggle:1.5", "gaggle:0x10", "", None, 5, {}]],
                   ["ids", ["gaggle:123456789012345678"]], ["ids", None], ["ids", "gaggle:5"], ["has", ["x", "gaggle:1"]], ["has", ["x"]]])
        self.assertEqual(out, [["12"], ["7", "9"], [], ["123456789012345678"], [], [], True, False])

    def test_the_address(self):
        out = run([["url", "ana", ["12"]], ["url", "dar", ["7", "9"]], ["url", "a.b_c-d", ["1", "1", "22"]],
                   ["url", "ana@home+1=x", ["5"]], ["url", "ana", ["x", "5"]]])
        self.assertEqual(out, ["gaggle://contact/ana?person=12", "gaggle://contact/dar?person=7&person=9",
                               "gaggle://contact/a.b_c-d?person=1&person=22", "gaggle://contact/ana%40home%2B1%3Dx?person=5",
                               "gaggle://contact/ana?person=5"])

    def test_nothing_is_built_that_gaggle_would_refuse(self):
        bad_ids = ["x", "-1", "1.5", " 5", "5\n", "1234567890123456789", "5&person=6", "0x1"]
        cases = [["url", "", ["5"]], ["url", "ana", []], ["url", "ana", None], ["url", "ana", bad_ids], ["url", "../ana", ["5"]],
                 ["url", "a/b", ["5"]], ["url", "a%2Fb", ["5"]], ["url", "a b", ["5"]], ["url", "-ana", ["5"]],
                 ["url", "a" * 201, ["5"]], ["url", None, ["5"]], ["url", "ana?x=1", ["5"]], ["url", "ana#f", ["5"]],
                 ["url", "ana:80", ["5"]], ["url", "u@h", ["5"]], ["url", "é", ["5"]]]
        out = run(cases)
        for case, link in zip(cases, out):
            if case[1] == "u@h":
                self.assertEqual(link, "gaggle://contact/u%40h?person=5", "a uid Gaggle accepts is encoded")
            elif case[1] == "ana:80":
                self.assertEqual(link, "", "a colon is not in a uid")
            else:
                self.assertEqual(link, "", case)
        self.assertTrue(run([["url", "a" * 200, ["5"]]])[0].startswith("gaggle://contact/"))

    def test_every_address_is_a_gaggle_contact_link(self):
        out = run([["url", uid, ["1", "2"]] for uid in ("ana", "a.b", "Z9", "x_y-z", "a@b.c", "p+q=r")])
        for link in out:
            self.assertRegex(link, r"^gaggle://contact/[A-Za-z0-9._%-]+\?person=1&person=2$")


class WiringTests(unittest.TestCase):
    def read(self, name):
        return (HERE / name).read_text(encoding="utf-8")

    def test_the_button_sits_first_in_the_bottom_row_before_edit(self):
        pane = self.read("ContactDetailPane.qml")
        self.assertLess(pane.index('objectName: "messageButton"'), pane.index('objectName: "editButton"'))
        self.assertLess(pane.index('objectName: "editButton"'), pane.index('objectName: "deleteButton"'))
        block = pane[pane.index('objectName: "messageButton"'):pane.index('objectName: "editButton"')]
        self.assertIn("visible: pane.gaggleIds.length > 0", block)
        self.assertIn("enabled: !pane.busy", block)
        self.assertNotIn("primary: true", block)
        self.assertIn('"Message " + ', block)
        self.assertIn('" in Gaggle"', block)
        self.assertIn('iconName: "message-square"', block)

    def test_the_icon_is_one_the_kit_has(self):
        self.assertIn('"message-square"', (HERE / "GooseIconData.js").read_text(encoding="utf-8") + (HERE / "LucideIcons.js").read_text(encoding="utf-8"))

    def test_the_shell_connects_the_click_to_the_store(self):
        shell = self.read("shell.qml")
        self.assertIn("onMessageRequested: personIds => { if (store.contact) store.openGaggle(store.contact.uid, personIds); }", shell)

    def test_the_store_opens_only_what_gagglelink_builds(self):
        store = self.read("ContactsStore.qml")
        body = store[store.index("function openGaggle("):store.index("property GaggleFocuser")]
        self.assertIn("GaggleLink.url(", body)
        self.assertEqual(body.count("openUrlExternally"), 1)
        self.assertIn("Qt.openUrlExternally(address)", body)
        self.assertIn("if (linksMocked) openedLinks = openedLinks.concat([address]);", body)
        self.assertIn('if (address === "") return;', body)
        self.assertIn("allowLive: !store.linksMocked", store)

    def test_the_focuser_reuses_notifys_focus_and_never_calls_hyprland_without_a_session(self):
        focuser = self.read("GaggleFocuser.qml")
        self.assertIn('import "NotifyFocus.js" as Focus', focuser)
        self.assertIn('import "NotifyFocus.js" as Focus', self.read("GaggleFocus.js"))
        self.assertTrue((HERE / "NotifyFocus.js").is_symlink())
        self.assertEqual((HERE / "NotifyFocus.js").readlink().name, "Focus.js")
        self.assertIn('(Quickshell.env("HYPRLAND_INSTANCE_SIGNATURE") || "") !== ""', focuser)
        # Every use of the Hyprland singleton is behind `live` (or reached only through a window that exists).
        self.assertIn("if (!live) return [];", focuser)
        self.assertIn("if (windows === null && live) Hyprland.refreshToplevels();", focuser)
        self.assertIn("} else if (!live) {\n            return;", focuser)
        # act(): the hook, then "not live" returns, and only then any call that reaches Hyprland or a window handle.
        act = focuser[focuser.index("function act("):focuser.index("property var control")]
        self.assertLess(act.index("if (hook)"), act.index("else if (!live)"))
        self.assertLess(act.index("else if (!live)"), act.index("Hyprland.dispatch"))
        self.assertLess(act.index("else if (!live)"), act.index("window.wayland.activate()"))
        focus = self.read("GaggleFocus.js")
        self.assertIn('Focus.target("gaggle", "Gaggle")', focus)
        for name in ("Focus.pick(", "Focus.action(", "Focus.WATCH_STEP_MS", "Focus.REFRESH_MS"):
            self.assertIn(name, focus)
        self.assertIn("Focus.restoreCall(", focuser)
        self.assertIn("Focus.focusCall(", focuser)

    def test_the_qmldir_lists_the_focuser(self):
        self.assertIn("GaggleFocuser 1.0 GaggleFocuser.qml", self.read("qmldir"))


if __name__ == "__main__":
    unittest.main()
