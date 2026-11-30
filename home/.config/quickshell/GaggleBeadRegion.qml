import Quickshell

// The panel window's input region for one place of the Messenger beads (the dock's beadsSurface, see
// GaggleBeads.beadRect): a circle over the bead and its ring, and nothing else. It is static: it never depends on the pointer, a
// hover or the menu, because Hyprland clips a layer's input to the mask it has, so a target that appeared only after hover began
// lost the pointer on its way (an earlier floating x failed that way on the real desktop; Xvfb has no such mask). The right-click
// menu is a surface of its own, a popup, so it needs no part of this region. Nothing for a place that is not drawn or while the
// beads are hidden, so the wallpaper between and around them stays the desktop's.
Region {
    id: region
    required property int place
    required property var strip                 // GaggleBeads
    required property bool active               // the beads are shown (the dock's reveal for them)
    readonly property var rect: strip.beadRect(place)
    x: strip.x + rect.x
    y: strip.y + rect.y
    width: active ? rect.width : 0
    height: rect.height
    radius: Math.round(height / 2)
}
