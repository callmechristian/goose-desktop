.pragma library
// A presentation as the dock shows it: desktop-presentation's status.json "present" object, checked and bounded,
// and the words the dock uses for it. The object is optional (a writer from before presenting has none), and a
// missing or malformed one is no presentation, never an error: presentation mode's own fields decide whether the
// status file is usable. Pure, so tests/qml/tst_present.qml checks it without Quickshell.

function idle() {
    return {active: false, since: 0, mirrorFrom: "", mirrorTo: "", clicker: false, pdf: false, frozen: false};
}

// An output name as Hyprland gives it (eDP-1, HDMI-A-1), or "".
function outputName(value) {
    return typeof value === "string" && /^[A-Za-z0-9._-]{1,64}$/.test(value) ? value : "";
}

// status.json's "present" as {active, since, mirrorFrom, mirrorTo, clicker, pdf, frozen}.
function parse(value) {
    if (!value || typeof value !== "object" || Array.isArray(value) || value.active !== true)
        return idle();
    const mirror = value.mirror && typeof value.mirror === "object" && !Array.isArray(value.mirror) ? value.mirror : null;
    const from = mirror ? outputName(mirror.from) : "";
    const to = mirror ? outputName(mirror.to) : "";
    const mirrored = from.length > 0 && to.length > 0;
    return {
        active: true,
        since: typeof value.since === "number" && Number.isFinite(value.since) && value.since > 0 ? Math.floor(value.since) : 0,
        mirrorFrom: mirrored ? from : "",
        mirrorTo: mirrored ? to : "",
        clicker: value.clicker === true,
        pdf: value.pdf === true,
        frozen: mirrored && value.frozen === true
    };
}

const KEYS = ["active", "since", "mirrorFrom", "mirrorTo", "clicker", "pdf", "frozen"];

// Whether two parsed presentations say the same (the model keeps its object, so nothing rebinds, when they do).
function same(a, b) {
    return KEYS.every(key => a[key] === b[key]);
}

// The presenter's running clock: m:ss, then h:mm:ss from the first hour.
function elapsed(since, nowSeconds) {
    const total = since > 0 ? Math.max(0, Math.floor(nowSeconds - since)) : 0;
    const hours = Math.floor(total / 3600);
    const minutes = Math.floor(total / 60) % 60;
    const seconds = String(total % 60).padStart(2, "0");
    return (hours > 0 ? hours + ":" + String(minutes).padStart(2, "0") : String(minutes)) + ":" + seconds;
}

// The Present tile's status line (a split tile's body is narrow: the projector's name is in its tooltip).
function tileStatus(present, available) {
    if (!available)
        return "Unavailable";
    if (!present.active)
        return "Off";
    if (present.pdf)
        return "Showing a PDF";
    if (present.mirrorTo)
        return present.frozen ? "Mirror frozen" : "Mirroring";
    return "On";
}

// The Present tile's tooltip.
function tileHint(present, available) {
    if (!available)
        return "Presentation status unavailable · Open presenting options";
    if (!present.active)
        return "Start presenting · Super+Shift+P · Hides notifications, keeps the screen awake and mirrors to a projector";
    const mirror = present.mirrorTo ? (present.frozen ? " · Mirror frozen on " : " · Mirroring to ") + present.mirrorTo : "";
    return "Stop presenting · Super+Shift+P" + mirror;
}

// The presenting pill's tooltip: what runs, then what a click on the chip does. A status that can't be read keeps the
// last known presentation and says so first (DESIGN.md: unknown is warning).
function chipHint(present, elapsedText, available) {
    const parts = available === false ? ["Presenting, status unavailable", elapsedText] : ["Presenting " + elapsedText];
    if (present.pdf)
        parts.push("PDF open");
    if (present.mirrorTo)
        parts.push((present.frozen ? "Mirror frozen on " : "Mirroring to ") + present.mirrorTo);
    parts.push("Presenting options");
    return parts.join(" · ");
}
