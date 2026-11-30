pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Io

QtObject {
    id: model
    property bool enabled: true
    property bool watchEnabled: true
    property string runtimeRoot: Quickshell.env("DICTATION_RUNTIME_ROOT") || Quickshell.env("XDG_RUNTIME_DIR") || "/run/user/1000"
    property string expectedRequest: Quickshell.env("DICTATION_REQUEST_ID")
    property list<string> helperCommand: ["/home/xhr1s/.local/bin/desktop-dictation"]
    property bool privacyKnown: false
    property bool privacyActive: true
    readonly property bool privacyAllowed: privacyKnown && !privacyActive
    property bool loaded: false
    property string requestId: ""
    property string textBuffer: ""
    property string language: ""
    property string mode: "dictation"
    property string targetLabel: ""
    property bool pasteAvailable: false
    property string pasteReason: ""
    property string message: ""
    property bool busy: false
    property string pendingPayload: ""
    property var reply: null
    readonly property bool canDeliver: enabled && privacyAllowed && loaded && !busy && textBuffer.trim().length > 0 && textBuffer.length <= 8000
    signal closeRequested()

    function plain(value, limit): string {
        return typeof value === "string" ? value.replace(/[\u0000-\u001f\u007f\u2028\u2029]/g, " ").slice(0, limit) : "";
    }
    function forget(): void {
        loaded = false;
        requestId = "";
        textBuffer = "";
        language = "";
        targetLabel = "";
        pasteAvailable = false;
        pasteReason = "";
    }
    function receivePresentation(line): void {
        try {
            if (line.length > 8192) throw new Error("Invalid state size");
            const value = JSON.parse(line);
            if (!value || typeof value.active !== "boolean") throw new Error("Invalid presentation state");
            privacyActive = value.active;
            privacyKnown = true;
        } catch (_) { privacyKnown = false; privacyActive = true; }
        if (!privacyAllowed) forget();
    }
    function receivePreview(line): void {
        if (!privacyAllowed) { forget(); return; }
        try {
            if (line.length > 200000) throw new Error("Invalid preview size");
            const value = JSON.parse(line);
            if (!value || typeof value.request_id !== "string" || !/^[A-Za-z0-9_-]{8,128}$/.test(value.request_id)
                || !expectedRequest || value.request_id !== expectedRequest
                || typeof value.text !== "string" || value.text.length > 8000 || value.text.includes("\u0000")
                || !["dictation", "agent"].includes(value.mode)) throw new Error("Invalid preview");
            requestId = value.request_id;
            textBuffer = value.text;
            language = plain(value.language, 40);
            mode = value.mode;
            targetLabel = plain(value.target_label, 100);
            pasteAvailable = value.paste_available === true && mode === "dictation";
            pasteReason = plain(value.paste_reason, 220);
            loaded = true;
            message = plain(value.notice, 300);
        } catch (_) {
            forget();
            message = "This voice draft is unavailable or expired. Close and start a new dictation.";
        }
    }
    function deliver(action): void {
        if (!enabled || !privacyAllowed || !loaded || busy) return;
        if (!["paste", "copy", "agent", "discard"].includes(action)) return;
        if (action !== "discard" && !canDeliver) return;
        if ((action === "paste" && (!pasteAvailable || mode !== "dictation")) || (action === "agent" && mode !== "agent")) return;
        message = "";
        reply = null;
        pendingPayload = JSON.stringify({request_id: requestId, text: action === "discard" ? "" : textBuffer}) + "\n";
        busy = true;
        delivery.stdinEnabled = true;
        delivery.command = helperCommand.concat(["deliver", action]);
        delivery.running = true;
        commandTimeout.restart();
    }
    function receiveReply(line): void {
        try {
            if (line.length > 4096) throw new Error("Invalid response size");
            const value = JSON.parse(line);
            if (typeof value.ok !== "boolean" || typeof value.close !== "boolean") throw new Error("Invalid response");
            // Only fixed controller messages; never forward subprocess stderr.
            reply = {ok: value.ok, close: value.close, message: plain(value.message, 300)};
        } catch (_) { reply = null; }
    }
    onPrivacyAllowedChanged: {
        if (!privacyAllowed) forget();
        else if (enabled && watchEnabled) previewFile.reload();
    }

    property FileView presentationFile: FileView {
        path: model.enabled && model.watchEnabled ? model.runtimeRoot + "/desktop-presentation/status.json" : ""
        watchChanges: model.enabled && model.watchEnabled
        printErrors: false
        onFileChanged: reload()
        onLoaded: model.receivePresentation(text())
        onLoadFailed: model.receivePresentation("{}")
    }
    property FileView previewFile: FileView {
        path: model.enabled && model.watchEnabled && model.privacyAllowed ? model.runtimeRoot + "/desktop-dictation/preview.json" : ""
        watchChanges: model.enabled && model.watchEnabled && model.privacyAllowed
        printErrors: false
        onFileChanged: reload()
        onLoaded: model.receivePreview(text())
        onLoadFailed: { model.forget(); model.message = "This voice draft is unavailable or expired."; }
    }
    property Process delivery: Process {
        stdinEnabled: true
        stdout: SplitParser { onRead: line => model.receiveReply(line) }
        stderr: SplitParser { onRead: line => {} }
        onStarted: {
            write(model.pendingPayload);
            stdinEnabled = false;
            model.pendingPayload = "";
        }
        onExited: (exitCode, exitStatus) => {
            commandTimeout.stop();
            model.pendingPayload = "";
            model.busy = false;
            if (exitCode === 0 && model.reply && model.reply.ok) {
                if (model.reply.close) { model.forget(); model.closeRequested(); }
                else model.message = model.reply.message || "Done.";
            } else model.message = model.reply ? model.reply.message : "Could not complete that action. Your draft is still available.";
        }
    }
    property Timer commandTimeout: Timer {
        interval: 30000
        onTriggered: {
            model.delivery.running = false;
            model.pendingPayload = "";
            model.busy = false;
            model.message = "That action did not finish. Your draft is still available.";
        }
    }
}
