pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Io

// The one-shot command palette (Launcher.qml): desktop-commands writes the rows to
// GOOSE_PICKER_DATA, runs this and reads back one "GOOSE_PICK:<entry index>" line (-1 when
// dismissed). Only the fallback: the resident launcher (resident.qml) serves the hotkeys and
// every menu while it runs.
Scope {
    Launcher {
        id: launcher
        onPicked: index => {
            console.log("GOOSE_PICK:" + index);
            Qt.quit();
        }
    }
    FileView {
        path: Quickshell.env("GOOSE_PICKER_DATA")
        onLoaded: {
            try {
                launcher.load(JSON.parse(text()));
            } catch (error) { console.error("Launcher data could not load"); Qt.quit(); }
        }
        onLoadFailed: Qt.quit()
    }
    IpcHandler {
        target: "launcher"
        function dismiss(): void { launcher.dismiss(); }
        function accept(): void { launcher.accept(); }
        function query(text: string): void { launcher.query(text); }
        function capture(path: string): void { launcher.capture(path); }
        function status(): string { return launcher.status(); }
    }
}
