import QtQuick
import QtQuick.Controls

// Hairline between menu sections, inset to the row padding.
MenuSeparator {
    height: visible ? implicitHeight : 0
    topPadding: Theme.s1
    bottomPadding: Theme.s1
    leftPadding: Theme.s2
    rightPadding: Theme.s2
    contentItem: Rectangle {
        implicitHeight: Theme.hairline
        color: Theme.line
    }
}
