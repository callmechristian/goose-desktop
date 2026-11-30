//@ pragma AppId ember-calendar-lifecycle-test
pragma ComponentBehavior: Bound
import QtQuick
import Quickshell

// The runner copies the unmodified production shell.qml to CalendarApp.qml.
ShellRoot {
    id: fixture
    property string scenario: Quickshell.env("EMBER_LIFECYCLE_CASE")
    property int phase: 0
    property double phaseStarted: Date.now()
    property bool pendingCheckpoint: false
    CalendarApp { id: subject }

    function check(condition, message): void {
        if (!condition) throw new Error(message);
    }
    function control(parent, name) {
        if (parent.objectName === name) return parent;
        const children = parent.children || [];
        for (let i = 0; i < children.length; ++i) {
            const found = control(children[i], name);
            if (found) return found;
        }
        return null;
    }
    function marker(value): void { console.log("LIFECYCLE " + value + " " + scenario); }
    Connections {
        target: subject.calendarModel
        function onMutationSucceeded() { fixture.marker("ACK event"); }
        function onSettingsSaved() { fixture.marker("ACK settings"); }
    }
    Timer {
        interval: 20; repeat: true; running: true
        onTriggered: {
            try {
                const model = subject.calendarModel;
                const settings = subject.settingsPopup;
                if (fixture.phase === 0) {
                    if (!model.ready || model.loading || model.current || model.settingsSaving) return;
                    model.selectedDate = "2026-09-28";
                    if (fixture.scenario === "save-close") {
                        subject.newEvent("2026-09-28", 600);
                        subject.eventEditor.change("summary", "Lifecycle save before closing");
                        subject.eventEditor.change("location", "Disposable fixture");
                        subject.eventEditor.submit();
                        fixture.check(model.saving, "Save did not enter the pending state");
                    } else {
                        settings.open();
                        fixture.phase = 1;
                        return;
                    }
                    fixture.phase = 2;
                } else if (fixture.phase === 1) {
                    if (!settings.opened) return;
                    const accent = fixture.control(settings.contentItem, "settingsAccent");
                    const font = fixture.control(settings.contentItem, "settingsFont");
                    fixture.check(accent !== null && font !== null, "Settings fields are missing");
                    accent.text = "#7C91A2";
                    font.text = "DejaVu Sans";
                    settings.apply();
                    fixture.check(model.settingsSaving, "Settings did not enter the pending state");
                    fixture.phase = 2;
                } else if (fixture.phase === 2) {
                    const operation = fixture.scenario === "save-close" ? "save" : "settings";
                    if (!model.current || model.current.op !== operation) return;
                    subject.mainWindow.visible = false;
                    fixture.check(subject.closePending, "Closing did not defer pending mutation");
                    fixture.check(!subject.mainWindow.visible, "Window was not closed");
                    fixture.phaseStarted = Date.now();
                    fixture.phase = 3;
                } else if (fixture.phase === 3 && Date.now() - fixture.phaseStarted >= 180) {
                    fixture.check(subject.closePending, "Application stopped waiting before the backend response");
                    fixture.check(model.transport.running, "Backend stopped during the pending mutation");
                    fixture.check(fixture.scenario === "save-close" ? model.saving : model.settingsSaving,
                                  "Mutation was prematurely marked complete");
                    fixture.check(!subject.mainWindow.visible, "Pending close unexpectedly reopened the window");
                    fixture.pendingCheckpoint = true;
                    fixture.marker("CHECK PASS pending");
                    fixture.phase = 4;
                } else if (fixture.phase === 4 && fixture.scenario === "settings-disconnect") {
                    if (!model.settingsError || !subject.mainWindow.visible || !settings.opened) return;
                    fixture.check(!model.online && !model.settingsSaving, "Settings failure left the backend available or busy");
                    fixture.check(!subject.closePending, "Failed mutation did not cancel application close");
                    fixture.check(!settings.applying, "Preferences remain locked after disconnection");
                    fixture.check(fixture.control(settings.contentItem, "settingsAccent").text === "#7C91A2",
                                  "Pending accent was lost on reopening");
                    fixture.check(fixture.control(settings.contentItem, "settingsFont").text === "DejaVu Sans",
                                  "Pending font was lost on reopening");
                    fixture.marker("CHECK PASS reopened-preserved-draft");
                    fixture.phase = 5;
                    Qt.quit();
                }
            } catch (error) {
                console.log("LIFECYCLE FAIL " + fixture.scenario + " " + error.message);
                Qt.exit(1);
            }
        }
    }
    Timer {
        interval: 25000; running: true
        onTriggered: {
            console.log("LIFECYCLE FAIL " + fixture.scenario + " Timeout at phase " + fixture.phase);
            Qt.exit(1);
        }
    }
}
