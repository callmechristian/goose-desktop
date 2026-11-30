import QtQuick
import QtQuick.Controls
import "style"

// Legacy Settings button, now a small GooseButton: `primary` picks the Ember
// variant (one per view). New Settings code uses GooseButton directly.
GooseButton {
 property bool primary: false
 variant: primary ? "primary" : "secondary"
 size: "sm"
}
