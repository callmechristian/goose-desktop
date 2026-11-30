import QtQuick
import Quickshell.Io
import "goose-style"

// The kit's two user settings, read at once and handed to the kit before anything moves: the
// interface size (ui.json -> GooseMetrics.apply) and the motion setting (motion-mode: subtle |
// reduced | off -> Theme.motionMode). The kit reads the same files itself, but in the background,
// so without this the first frames (the intro, a shake) could run at the defaults.
// - The lock reads the user's own files (the kit's own paths, the defaults here). A shell that reads other
//   files sets `repoint`, so the kit's own readers follow them too. A missing file means the default
//   (scale 1, subtle).
// apply() once, early (the shell's Component.onCompleted); `applied` then stays true.
QtObject {
    id: settings

    property string uiPath: GooseMetrics.source.path
    property string motionPath: Theme.motionPreference.path
    property bool repoint: false
    property bool applied: false

    readonly property var motionModes: ["subtle", "reduced", "off"]

    function apply() {
        if (repoint) {
            if (GooseMetrics.source.path !== uiPath)
                GooseMetrics.source.path = uiPath
            if (Theme.motionPreference.path !== motionPath)
                Theme.motionPreference.path = motionPath
        }
        GooseMetrics.apply(uiPath.length > 0 ? ui.text() : "")
        const mode = motionPath.length > 0 ? motion.text().trim() : ""
        Theme.motionMode = motionModes.includes(mode) ? mode : "subtle"
        applied = true
    }

    // Blocking reads: text() returns once the file is read (or found missing).
    property FileView ui: FileView {
        path: settings.uiPath
        blockLoading: true
        printErrors: false
    }
    property FileView motion: FileView {
        path: settings.motionPath
        blockLoading: true
        printErrors: false
    }
}
