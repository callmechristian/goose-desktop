import QtQuick
import Quickshell
import Quickshell.Io

// For tests/test_contacts_gaggle_ui.py (copied beside the scratch goose-contacts files): the real ContactDetailPane alone, in a
// FloatingWindow of an offscreen Quickshell, with an IPC target "pane" to give it a contact and the busy flag, to read the Message
// button (visible, enabled, text, icon, accessible name, place in the row) and to click it as the pane does.
ShellRoot {
    id: root
    property var heard: []
    FloatingWindow {
        id: win
        visible: true
        implicitWidth: 900
        implicitHeight: 700
        color: "#101214"
        ContactDetailPane {
            id: pane
            anchors.fill: parent
            onMessageRequested: personIds => { root.heard = root.heard.concat([Array.from(personIds)]); }
        }
    }
    IpcHandler {
        target: "pane"
        // json: {contact: {...} | null, busy: bool}
        function set(json: string): string {
            let next = null;
            try { next = JSON.parse(json); } catch (error) { return "invalid"; }
            pane.contact = next.contact === undefined ? pane.contact : next.contact;
            if (next.busy !== undefined) pane.busy = next.busy;
            return "ok";
        }
        function button(): string {
            const state = JSON.parse(pane.messageState());
            const row = ["messageButton", "editButton", "deleteButton"].map(name => {
                const parts = pane.partRect(name).split(",");
                return {name: name, x: parseInt(parts[0], 10)};
            });
            state.order = row.filter(entry => !isNaN(entry.x)).sort((a, b) => a.x - b.x).map(entry => entry.name);
            return JSON.stringify(state);
        }
        function click(): bool { return pane.messageClick(); }
        function heard(): string { return JSON.stringify(root.heard); }
    }
}
