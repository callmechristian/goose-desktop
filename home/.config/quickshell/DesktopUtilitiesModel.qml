pragma ComponentBehavior: Bound
import QtQuick
import Quickshell.Io
import "Present.js" as Present
import "Capture.js" as Capture

QtObject {
    id: model
    // Exactly one shared instance under ShellRoot. No clipboard text is read.
    property bool enabled: true
    property bool watchEnabled: true
    property string runtimeRoot: "/run/user/1000"
    property var capture: ({available: false, recording: false, started_at: 0, audio: "none"})
    // desktop-capture's instant replay (desktop-capture/replay.json, see Capture.js): the buffer that keeps the last
    // seconds of a screen in memory until a save. It is no recording: it never blocks a shell restart.
    property var replay: Capture.idleReplay()
    readonly property bool replayActive: replay.active === true
    readonly property bool replaySaving: replayActive && replay.saving === true
    // The camera bubble (desktop-webcam, if installed): the recording pill's camera segment shows only then.
    property string webcamHelper: "/home/xhr1s/.local/bin/desktop-webcam"
    property bool webcamAvailable: false
    property bool webcamVisible: false
    property var presentation: ({available: false, active: false, mode: "auto", reason: "", sharing_count: 0})
    // A presentation (desktop-presentation present: Super+Shift+P), from the same status file: whether one runs,
    // since when, what it mirrors where, and whether the phone clicker and a PDF are on (Present.js).
    property var present: Present.idle()
    readonly property bool presenting: present.active === true
    readonly property string presentElapsedText: Present.elapsed(present.since, nowSeconds)
    property var clipboard: ({available: false, paused: true, count: 0, pinned: 0})
    property var dictation: ({available: false, phase: "idle", mode: "dictation", started_at: 0, level: 0})
    // Speech as the dock, the talk indicator and live talk show it: desktop speech
    // (desktop-speech/status.json) with GoOSe's own RVC speech (goose-rvc/status.json, written
    // by the agent while it speaks in a trained voice) merged in while that is busy and fresh:
    // its phase, source and level, and `route` "goose_rvc" (otherwise "desktop"). Mute, queue
    // and reply settings are always desktop speech's.
    property var speech: ({available: false, phase: "idle", source: "none", muted: false, voice_replies: true, agent_replies: false, queue_count: 0, level: 0, route: "desktop"})
    readonly property bool speechBusy: ["queued", "synthesizing", "speaking"].includes(speech.phase)
    // The two statuses as read (validated, nothing else kept).
    property var desktopSpeech: ({available: false, phase: "idle", source: "none", muted: false, voice_replies: true, agent_replies: false, queue_count: 0, level: 0})
    property var gooseSpeech: ({available: false, phase: "idle", source: "agent", level: 0, updated: 0})
    // GoOSe's speech counts while busy and fresh: a speaking status is rewritten with the level
    // 25 times a second, so one older than gooseSpeakingStale seconds was left behind (its
    // writer stopped). The limit leaves room for a stall of the agent's event loop, so the voice
    // never blinks out mid-sentence; a normal end writes "idle" at once. Preparing statuses are
    // written once a stage, so they get the stage limit. A status from the future (left behind
    // when the clock was set back) counts no longer than a fresh one, as desktop-agent and live
    // talk read it.
    readonly property real gooseSpeakingStale: 2.5
    readonly property real gooseWorkingStale: 300
    property bool gooseSpeechBusy: false
    // GoOSe at work on a question asked by voice (goose-voice-reply/status.json, written by the agent
    // service): from the moment the question is accepted until its spoken reply starts, or until it
    // is known to have none (muted, presentation, a failed turn). The dictation status ends at
    // "sending", so without this the talk indicator would leave while GoOSe thinks. The service
    // rewrites a pending status every second, so one older than voiceReplyStale seconds was left
    // behind by a writer that stopped (a crashed agent). A question still unanswered after
    // voiceReplyLimit seconds no longer shows, as the service stops rewriting it at the same limit
    // (its answer is still spoken when it comes). A status from the future counts no longer than a
    // fresh one, as for GoOSe's voice.
    property var voiceReply: ({available: false, phase: "idle", since: 0, updated: 0})
    readonly property real voiceReplyStale: 5
    readonly property real voiceReplyLimit: 300
    property bool voiceReplyPending: false
    // Desktop speech that ended in an error (a busy status, then "error"), with the source of
    // the job that failed (the error status itself no longer names it: the controller clears
    // its job first). Only desktop speech's own statuses count, never the merged view: when
    // GoOSe's voice ends, an old desktop error shows through again, and that is no new failure.
    // GoOSe's own voice reports its errors in GoOSe.
    signal speechFailed(string source)
    property string desktopBusySource: "none"
    readonly property bool agentSpeech: speech.source === "agent" || speech.source === "codex"
    readonly property bool gooseVoice: speech.route === "goose_rvc"      // the speech shown is GoOSe's own voice
    readonly property string speechLabel: speech.phase === "speaking"
        ? (gooseVoice ? "GoOSe speaking" : speech.source === "talk" ? "Live talk speaking" : agentSpeech ? "Agent speaking" : speech.source === "voice" ? "Voice reply speaking" : "Speech playing")
        : speechBusy ? (gooseVoice ? "Preparing GoOSe's voice" : speech.source === "talk" ? "Preparing live reply" : agentSpeech ? "Preparing agent reply" : "Preparing speech")
        : speech.muted ? "Speech muted" : speech.phase === "error" ? "Speech !" : "Speech"
    property double nowSeconds: Math.floor(Date.now() / 1000)
    readonly property bool recording: capture.recording === true
    readonly property bool presentationActive: presentation.active === true
    readonly property bool canOpenClipboard: enabled && clipboard.available && presentation.available && !presentationActive
    readonly property bool clipboardPaused: clipboard.paused || presentationActive
    readonly property int elapsedSeconds: recording ? Math.max(0, Math.floor(nowSeconds - capture.started_at)) : 0
    readonly property string elapsedText: Math.floor(elapsedSeconds / 60) + ":" + String(elapsedSeconds % 60).padStart(2, "0")
    readonly property string audioLabel: ({none: "Video only", system: "System audio", microphone: "Microphone", both: "System audio + microphone"})[capture.audio] || "Audio unknown"
    readonly property string recordingLabel: (capture.available ? "REC " : "REC? ") + elapsedText
    readonly property bool microphoneActive: dictation.phase === "recording"
    readonly property bool dictationBusy: microphoneActive || dictation.phase === "transcribing" || dictation.phase === "sending"
    readonly property bool agentDictation: dictation.mode === "agent"
    readonly property int dictationSeconds: microphoneActive ? Math.max(0, Math.floor(nowSeconds - dictation.started_at)) : 0
    readonly property string dictationElapsed: Math.floor(dictationSeconds / 60) + ":" + String(dictationSeconds % 60).padStart(2, "0")
    readonly property string dictationLabel: microphoneActive ? (dictation.available ? "MIC " : "MIC? ") + dictationElapsed
        : dictation.phase === "transcribing" ? (dictation.available ? "Transcribing" : "Dictate ?")
        : dictation.phase === "sending" ? "Sending to GoOSe"
        : dictation.phase === "ready" ? "Review voice" : dictation.phase === "error" ? "Dictate !" : "Dictate"
    signal launch(list<string> command)

    function objectFrom(line): var {
        if (typeof line !== "string" || line.length > 8192)
            throw new Error("Invalid metadata size");
        const value = JSON.parse(line);
        if (!value || typeof value !== "object" || Array.isArray(value))
            throw new Error("Invalid metadata object");
        return value;
    }
    function plain(value, limit): string {
        return typeof value === "string" ? value.replace(/[\u0000-\u001f\u007f\u2028\u2029]/g, " ").slice(0, limit) : "";
    }
    function count(value): int {
        if (typeof value !== "number" || !Number.isInteger(value) || value < 0)
            throw new Error("Invalid count");
        return Math.min(value, 9999);
    }
    function audioLevel(value): real {
        // Older status writers omit level. Never invent activity from a missing value.
        if (value === undefined) return 0;
        if (typeof value !== "number" || !Number.isFinite(value) || value < 0 || value > 1)
            throw new Error("Invalid audio level");
        return value;
    }
    function captureUnavailable(): void {
        // Keep a last-known recording reminder until an explicit stopped state.
        capture = {available: false, recording: recording, started_at: capture.started_at, audio: capture.audio};
    }
    function receiveCapture(line): void {
        try {
            const value = objectFrom(line);
            if (typeof value.recording !== "boolean" || !["none", "system", "microphone", "both"].includes(value.audio))
                throw new Error("Invalid capture state");
            if (value.recording && (typeof value.started_at !== "number" || !Number.isFinite(value.started_at) || value.started_at <= 0))
                throw new Error("Invalid start time");
            nowSeconds = Math.floor(Date.now() / 1000);
            capture = {available: true, recording: value.recording,
                       started_at: value.recording ? value.started_at : 0, audio: value.audio};
        } catch (_) { captureUnavailable(); }
    }
    function replayUnavailable(): void {
        replay = Capture.unavailableReplay(replay);
    }
    function receiveReplay(line): void {
        try {
            replay = Capture.parseReplay(line);
        } catch (_) { replayUnavailable(); }
    }
    function receiveWebcam(line): void {
        try {
            webcamVisible = Capture.parseWebcam(line);
        } catch (_) { webcamVisible = false; }
    }
    function presentationUnavailable(): void {
        // A presentation stays as last known (its pill keeps its stop) until a status says otherwise.
        presentation = {available: false, active: presentationActive, mode: presentation.mode, reason: "Status unavailable", sharing_count: 0};
    }
    function receivePresentation(line): void {
        try {
            const value = objectFrom(line);
            if (typeof value.active !== "boolean" || !["auto", "on", "off"].includes(value.mode) || typeof value.reason !== "string")
                throw new Error("Invalid presentation state");
            presentation = {available: true, active: value.active, mode: value.mode,
                            reason: plain(value.reason, 180), sharing_count: count(value.sharing_count)};
            const next = Present.parse(value.present);
            if (next.active)
                nowSeconds = Math.floor(Date.now() / 1000);
            if (!Present.same(next, present))
                present = next;
        } catch (_) { presentationUnavailable(); }
    }
    function receiveClipboard(line): void {
        try {
            const value = objectFrom(line);
            if (typeof value.available !== "boolean" || typeof value.paused !== "boolean")
                throw new Error("Invalid clipboard state");
            clipboard = {available: value.available, paused: value.paused,
                         count: count(value.count), pinned: count(value.pinned)};
        } catch (_) { clipboard = {available: false, paused: true, count: 0, pinned: 0}; }
    }
    function dictationUnavailable(): void {
        // Keep a last-known microphone reminder until explicitly stopped.
        dictation = {available: false, phase: dictationBusy ? dictation.phase : "idle", mode: dictation.mode, started_at: dictation.started_at, level: 0};
    }
    function receiveDictation(line): void {
        try {
            const value = objectFrom(line);
            if (!["idle", "recording", "transcribing", "sending", "ready", "error"].includes(value.phase)
                || !["dictation", "agent"].includes(value.mode)) throw new Error("Invalid dictation state");
            if (value.phase === "recording" && (typeof value.started_at !== "number" || !Number.isFinite(value.started_at) || value.started_at <= 0))
                throw new Error("Invalid microphone start time");
            nowSeconds = Math.floor(Date.now() / 1000);
            // Do not retain errors, text, target names, or arbitrary extra data here.
            dictation = {available: true, phase: value.phase, mode: value.mode,
                         started_at: value.phase === "recording" ? value.started_at : 0,
                         level: value.phase === "recording" ? audioLevel(value.level) : 0};
        } catch (_) { dictationUnavailable(); }
    }
    function openCaptureMenu(): void {
        if (enabled) launch(["/home/xhr1s/.local/bin/desktop-capture", "menu"]);
    }
    readonly property var speechSources: ["none", "manual", "voice", "agent", "codex", "talk", "preview", "selection", "clipboard"]
    function speechUnavailable(): void {
        const desk = desktopSpeech;
        const busy = ["queued", "synthesizing", "speaking"].includes(desk.phase);
        desktopSpeech = {available: false, phase: busy ? desk.phase : "idle", source: desk.source, muted: desk.muted,
                         voice_replies: desk.voice_replies, agent_replies: desk.agent_replies, queue_count: 0, level: 0};
        mergeSpeech();
    }
    function receiveSpeech(line): void {
        try {
            const value = objectFrom(line);
            if (!["idle", "queued", "synthesizing", "speaking", "error"].includes(value.phase)
                || typeof value.muted !== "boolean" || typeof value.voice_replies !== "boolean"
                || typeof value.agent_replies !== "boolean" || !speechSources.includes(value.source))
                throw new Error("Invalid speech state");
            const busyPhases = ["queued", "synthesizing", "speaking"];
            const wasBusy = busyPhases.includes(desktopSpeech.phase);
            if (busyPhases.includes(value.phase))
                desktopBusySource = value.source;
            desktopSpeech = {available: true, phase: value.phase, source: value.source, muted: value.muted,
                             voice_replies: value.voice_replies, agent_replies: value.agent_replies,
                             queue_count: count(value.queue_count),
                             level: value.phase === "speaking" ? audioLevel(value.level) : 0};
            mergeSpeech();
            if (value.phase === "error" && wasBusy)
                speechFailed(desktopBusySource);
        } catch (_) { speechUnavailable(); }
    }
    readonly property var gooseUnavailable: ({available: false, phase: "idle", source: "agent", level: 0, updated: 0})
    // GoOSe's own speech: phase, source, level and when it was written. Its errors stay with the
    // agent (it shows them); here an unreadable or invalid status is simply no speech.
    function receiveGooseSpeech(line): void {
        if (line === "" && !gooseSpeech.available)
            return;                     // still missing: nothing changed
        try {
            const value = objectFrom(line);
            if (value.route !== "goose_rvc" || !["idle", "queued", "synthesizing", "speaking", "error"].includes(value.phase)
                || !speechSources.includes(value.source) || typeof value.updated !== "number" || !Number.isFinite(value.updated))
                throw new Error("Invalid GoOSe speech state");
            gooseSpeech = {available: true, phase: value.phase, source: value.source,
                           level: value.phase === "speaking" ? audioLevel(value.level) : 0, updated: value.updated};
        } catch (_) {
            gooseSpeech = gooseUnavailable;
        }
        mergeSpeech();
    }
    readonly property var speechKeys: ["available", "phase", "source", "muted", "voice_replies", "agent_replies", "queue_count", "level", "route"]
    function mergeSpeech(): void {
        const busyPhases = ["queued", "synthesizing", "speaking"];
        const desk = desktopSpeech;
        const goose = gooseSpeech;
        let fresh = false;
        if (goose.available && busyPhases.includes(goose.phase)) {
            const limit = goose.phase === "speaking" ? gooseSpeakingStale : gooseWorkingStale;
            const age = Date.now() / 1000 - goose.updated;
            fresh = Math.abs(age) <= limit;
            // Recheck when it would go stale: a writer that stops leaves no file event behind.
            if (fresh) {
                gooseStale.interval = Math.max(20, Math.ceil((limit - age) * 1000) + 20);
                gooseStale.restart();
            }
        }
        if (!fresh)
            gooseStale.stop();
        gooseSpeechBusy = fresh;
        // The further along of the two shows (speaking over preparing); a tie stays desktop speech.
        const merged = fresh && busyPhases.indexOf(goose.phase) > busyPhases.indexOf(desk.phase)
            ? {available: true, phase: goose.phase, source: goose.source, muted: desk.muted,
               voice_replies: desk.voice_replies, agent_replies: desk.agent_replies,
               queue_count: desk.queue_count, level: goose.level, route: "goose_rvc"}
            : {available: desk.available, phase: desk.phase, source: desk.source, muted: desk.muted,
               voice_replies: desk.voice_replies, agent_replies: desk.agent_replies,
               queue_count: desk.queue_count, level: desk.level, route: "desktop"};
        // A new object only when something changed: everything that shows speech rebinds on it.
        if (speechKeys.some(key => merged[key] !== speech[key]))
            speech = merged;
    }
    readonly property var voiceReplyUnavailable: ({available: false, phase: "idle", since: 0, updated: 0})
    // The question's phase and when it was sent and the status written; an unreadable or invalid
    // status is simply no pending question.
    function receiveVoiceReply(line): void {
        if (line === "" && !voiceReply.available)
            return;                     // still missing: nothing changed
        try {
            const value = objectFrom(line);
            if (value.version !== 1 || !["idle", "thinking", "preparing"].includes(value.phase)
                || typeof value.updated !== "number" || !Number.isFinite(value.updated)
                || typeof value.since !== "number" || !Number.isFinite(value.since))
                throw new Error("Invalid voice reply state");
            voiceReply = {available: true, phase: value.phase, since: value.since, updated: value.updated};
        } catch (_) {
            voiceReply = voiceReplyUnavailable;
        }
        evaluateVoiceReply();
    }
    function evaluateVoiceReply(): void {
        const status = voiceReply;
        let pending = false;
        if (status.available && status.phase !== "idle") {
            const now = Date.now() / 1000;
            const age = Math.abs(now - status.updated);
            pending = age <= voiceReplyStale && now - status.since <= voiceReplyLimit;
            // Recheck when it would go stale: a writer that stops leaves no file event behind.
            if (pending) {
                voiceReplyExpiry.interval = Math.max(20, Math.ceil((voiceReplyStale - age) * 1000) + 20);
                voiceReplyExpiry.restart();
            }
        }
        if (!pending)
            voiceReplyExpiry.stop();
        if (voiceReplyPending !== pending)
            voiceReplyPending = pending;
    }
    function openSpeechMenu(): void {
        if (enabled) launch(["/home/xhr1s/.local/bin/desktop-speech", "menu"]);
    }
    // GoOSe itself (its own voice is controlled there): what the dock's GoOSe button opens.
    function openGoose(): void {
        if (enabled) launch(["/home/xhr1s/.local/bin/desktop-agent", "show"]);
    }
    // Stops what is speaking with the command Super+Ctrl+Esc, the speech menu's Stop and the
    // launcher run too: desktop-agent stop-speech --all stops desktop speech and clears its queue,
    // and stops GoOSe's own voice through the agent (its UI, found by its exact config file and
    // asked by pid, then the agent service with the job its status names). When GoOSe's voice
    // still speaks after both, it sends the notification that says how to stop it; a Stop pressed
    // again meanwhile leaves GoOSe's voice to the stop on its way. It starts nothing: no agent UI
    // and no service.
    function stopSpeech(): void {
        if (enabled) launch(["/home/xhr1s/.local/bin/desktop-agent", "stop-speech", "--all"]);
    }
    function muteSpeech(): void {
        if (enabled) launch(["/home/xhr1s/.local/bin/desktop-speech", "mute", "toggle"]);
    }
    function stopRecording(): void {
        if (enabled && recording) launch(["/home/xhr1s/.local/bin/desktop-capture", "record-stop"]);
    }
    // Instant replay: save (as Alt+F10 does), turn on or off, its menu. Never a path in argv.
    function saveReplay(): void {
        if (enabled && replayActive) launch(["/home/xhr1s/.local/bin/desktop-capture", "replay", "save"]);
    }
    function toggleReplay(): void {
        if (enabled) launch(["/home/xhr1s/.local/bin/desktop-capture", "replay", "toggle"]);
    }
    function stopReplay(): void {
        if (enabled && replayActive) launch(["/home/xhr1s/.local/bin/desktop-capture", "replay", "off"]);
    }
    function openReplayMenu(): void {
        if (enabled) launch(["/home/xhr1s/.local/bin/desktop-capture", "replay", "menu"]);
    }
    function toggleWebcam(): void {
        if (enabled && webcamAvailable) launch([webcamHelper, "toggle"]);
    }
    function openClipboardMenu(): void {
        if (canOpenClipboard) launch(["/home/xhr1s/.local/bin/desktop-clipboard", "menu"]);
    }
    function openPresentationMenu(): void {
        if (enabled) launch(["/home/xhr1s/.local/bin/desktop-presentation", "menu"]);
    }
    // Presenting: start or end it, end it (the pill's stop), and its options (mirror, draw, zoom, a PDF,
    // presentation mode).
    function togglePresent(): void {
        if (enabled) launch(["/home/xhr1s/.local/bin/desktop-presentation", "--notify-errors", "present", "toggle"]);
    }
    function stopPresenting(): void {
        if (enabled && presenting) launch(["/home/xhr1s/.local/bin/desktop-presentation", "--notify-errors", "present", "off"]);
    }
    function openPresentMenu(): void {
        if (enabled) launch(["/home/xhr1s/.local/bin/desktop-presentation", "--notify-errors", "present", "menu"]);
    }
    function openDictationMenu(): void {
        if (enabled) launch(["/home/xhr1s/.local/bin/desktop-dictation", "menu"]);
    }
    function stopDictation(): void {
        if (enabled && dictationBusy)
            launch(["/home/xhr1s/.local/bin/desktop-dictation", microphoneActive ? "stop" : "cancel"]);
    }

    property Timer elapsedTimer: Timer {
        interval: 1000
        repeat: true
        running: model.recording || model.microphoneActive || model.presenting
        onTriggered: model.nowSeconds = Math.floor(Date.now() / 1000)
    }
    property FileView captureFile: FileView {
        path: model.enabled && model.watchEnabled ? model.runtimeRoot + "/desktop-capture/status.json" : ""
        watchChanges: model.enabled && model.watchEnabled
        printErrors: false
        onFileChanged: reload()
        onLoaded: model.receiveCapture(text())
        onLoadFailed: model.captureUnavailable()
    }
    property FileView replayFile: FileView {
        path: model.enabled && model.watchEnabled ? model.runtimeRoot + "/desktop-capture/replay.json" : ""
        watchChanges: model.enabled && model.watchEnabled
        printErrors: false
        onFileChanged: reload()
        onLoaded: model.receiveReplay(text())
        onLoadFailed: model.replayUnavailable()
    }
    // Whether desktop-webcam is installed: its file is read once (and again when a deploy replaces it).
    property FileView webcamHelperFile: FileView {
        path: model.enabled && model.watchEnabled ? model.webcamHelper : ""
        watchChanges: model.enabled && model.watchEnabled
        printErrors: false
        onFileChanged: reload()
        onLoaded: model.webcamAvailable = true
        onLoadFailed: model.webcamAvailable = false
    }
    property bool webcamStatusReadable: false
    property FileView webcamFile: FileView {
        path: model.enabled && model.watchEnabled && model.webcamAvailable ? model.runtimeRoot + "/desktop-webcam/status.json" : ""
        watchChanges: model.enabled && model.watchEnabled
        printErrors: false
        onFileChanged: reload()
        onLoaded: { model.webcamStatusReadable = true; model.receiveWebcam(text()); }
        onLoadFailed: { model.webcamStatusReadable = false; model.webcamVisible = false; }
    }
    // desktop-webcam makes its folder the first time it runs, maybe after the shell started: as for GoOSe's
    // status, a missing one is retried slowly until it reads (only while desktop-webcam is installed).
    property Timer webcamRetry: Timer {
        interval: 5000
        repeat: true
        running: model.enabled && model.watchEnabled && model.webcamAvailable && !model.webcamStatusReadable
        onTriggered: model.webcamFile.reload()
    }
    property FileView presentationFile: FileView {
        path: model.enabled && model.watchEnabled ? model.runtimeRoot + "/desktop-presentation/status.json" : ""
        watchChanges: model.enabled && model.watchEnabled
        printErrors: false
        onFileChanged: reload()
        onLoaded: model.receivePresentation(text())
        onLoadFailed: model.presentationUnavailable()
    }
    property FileView clipboardFile: FileView {
        path: model.enabled && model.watchEnabled ? model.runtimeRoot + "/desktop-clipboard/status.json" : ""
        watchChanges: model.enabled && model.watchEnabled
        printErrors: false
        onFileChanged: reload()
        onLoaded: model.receiveClipboard(text())
        onLoadFailed: model.receiveClipboard("{}")
    }
    property FileView dictationFile: FileView {
        path: model.enabled && model.watchEnabled ? model.runtimeRoot + "/desktop-dictation/status.json" : ""
        watchChanges: model.enabled && model.watchEnabled
        printErrors: false
        onFileChanged: reload()
        onLoaded: model.receiveDictation(text())
        onLoadFailed: model.dictationUnavailable()
    }
    property FileView speechFile: FileView {
        path: model.enabled && model.watchEnabled ? model.runtimeRoot + "/desktop-speech/status.json" : ""
        watchChanges: model.enabled && model.watchEnabled
        printErrors: false
        onFileChanged: reload()
        onLoaded: model.receiveSpeech(text())
        onLoadFailed: model.speechUnavailable()
    }
    property bool gooseSpeechReadable: false
    property FileView gooseSpeechFile: FileView {
        path: model.enabled && model.watchEnabled ? model.runtimeRoot + "/goose-rvc/status.json" : ""
        watchChanges: model.enabled && model.watchEnabled
        printErrors: false
        onFileChanged: reload()
        onLoaded: { model.gooseSpeechReadable = true; model.receiveGooseSpeech(text()); }
        onLoadFailed: { model.gooseSpeechReadable = false; model.receiveGooseSpeech(""); }
    }
    // The agent makes goose-rvc/ when it first starts, maybe after the shell: a watch can't
    // see a file appear in a folder that did not exist, so a missing status is retried slowly
    // until it reads (a successful read starts the watch).
    property Timer gooseSpeechRetry: Timer {
        interval: 5000
        repeat: true
        running: model.enabled && model.watchEnabled && !model.gooseSpeechReadable
        onTriggered: model.gooseSpeechFile.reload()
    }
    property Timer gooseStale: Timer {
        onTriggered: model.mergeSpeech()
    }
    property bool voiceReplyReadable: false
    property FileView voiceReplyFile: FileView {
        path: model.enabled && model.watchEnabled ? model.runtimeRoot + "/goose-voice-reply/status.json" : ""
        watchChanges: model.enabled && model.watchEnabled
        printErrors: false
        onFileChanged: reload()
        onLoaded: { model.voiceReplyReadable = true; model.receiveVoiceReply(text()); }
        onLoadFailed: { model.voiceReplyReadable = false; model.receiveVoiceReply(""); }
    }
    // The agent makes goose-voice-reply/ when it first starts, maybe after the shell: a watch can't
    // see a file appear in a folder that did not exist, so a missing status is retried slowly
    // until it reads (a successful read starts the watch).
    property Timer voiceReplyRetry: Timer {
        interval: 5000
        repeat: true
        running: model.enabled && model.watchEnabled && !model.voiceReplyReadable
        onTriggered: model.voiceReplyFile.reload()
    }
    property Timer voiceReplyExpiry: Timer {
        onTriggered: model.evaluateVoiceReply()
    }
    // Live talk's session (desktop-live-talk/status.json), as the talk indicator needs it: whether
    // it is active, its phase, what it waits for while paused (`waiting_for`: lock, presentation,
    // dictation, mute, speech, goose_voice, or status when a status can't be read; "" while not
    // paused), and whether it has reached a turn yet (`started`). The stage (LiveTalkPanel) reads
    // the file itself.
    property var liveTalk: ({active: false, phase: "idle", waiting_for: "", started: false, session_id: ""})
    readonly property var liveTalkIdle: ({active: false, phase: "idle", waiting_for: "", started: false, session_id: ""})
    readonly property var liveTalkKeys: ["active", "phase", "waiting_for", "started", "session_id"]
    function receiveLiveTalk(line): void {
        let value = null;
        try {
            // Bounded like the controller's own read of it (16 KiB), with room for wide characters.
            value = typeof line === "string" && line.length <= 65536 ? JSON.parse(line) : null;
        } catch (_) {}
        let next = liveTalkIdle;
        if (value && typeof value === "object" && !Array.isArray(value) && value.active === true) {
            const phase = typeof value.phase === "string" ? value.phase : "";
            const session = typeof value.session_id === "string" ? value.session_id : "";
            const waits = ["lock", "presentation", "dictation", "mute", "speech", "goose_voice", "status"];
            // A turn seen in this session, or the exchange it already shows (a shell started
            // mid-session). "starting" (a fresh session) has none.
            const started = phase !== "starting"
                && (["listening", "transcribing", "thinking", "preparing", "speaking"].includes(phase)
                    || (liveTalk.active && liveTalk.started && liveTalk.session_id === session)
                    || plain(value.caption, 1).length > 0 || plain(value.reply, 1).length > 0);
            next = {active: true, phase: phase, started: started, session_id: session,
                    waiting_for: phase === "paused" && waits.includes(value.waiting_for) ? value.waiting_for : ""};
        }
        // A new object only when something changed: the indicator rebinds on it.
        if (liveTalkKeys.some(key => next[key] !== liveTalk[key]))
            liveTalk = next;
    }
    property bool liveTalkReadable: false
    property FileView liveTalkFile: FileView {
        path: model.enabled && model.watchEnabled ? model.runtimeRoot + "/desktop-live-talk/status.json" : ""
        watchChanges: model.enabled && model.watchEnabled
        printErrors: false
        onFileChanged: reload()
        onLoaded: { model.liveTalkReadable = true; model.receiveLiveTalk(text()); }
        onLoadFailed: { model.liveTalkReadable = false; model.receiveLiveTalk(""); }
    }
    // Live talk makes desktop-live-talk/ the first time it is used, maybe after the shell started:
    // as for GoOSe's status, a missing one is retried slowly until it reads.
    property Timer liveTalkRetry: Timer {
        interval: 5000
        repeat: true
        running: model.enabled && model.watchEnabled && !model.liveTalkReadable
        onTriggered: model.liveTalkFile.reload()
    }
}
