import QtQuick
import "goose-style"
import "MonumentLayout.js" as L

// The GoOSe mark at monument scale, as the user approved it: the standing goose of goose.svg with
// its 24-unit geometry unchanged, drawn with a 1.5-unit stroke (15 px at 240 px) in warm white
// (Theme.text) with the bill in Ember (Theme.accent): a domestic goose's orange bill, and the one
// accent at rest.
//
// At goose.svg's own stroke (2) the bill renders as a solid wedge that also closes the head ring,
// so the eye is a round counter. A thinner stroke would open both (the eye leaks into the bill), so
// this drawing keeps what stroke 2 shows: the bill is a filled wedge (19.02,3.26 -> 21.95,4.5 ->
// 19.26,4.86) with only its two outer edges stroked, and the ring is closed by the short arc under
// the bill. At stroke 2 it is pixel-identical to goose.svg. Paint order: bill fill, bill edges,
// body outline, ring-closing arc, legs.
//
// faint: the very large, faint goose of a screen without the pointer (opacity 0.045 of the whole
// image, so overlapping strokes never double up). Its size is the screen's (MonumentLayout.giant).
// Each size is rasterised at its own device pixels, so both the monument and the giant rest crisp.
Item {
    id: mark

    property real size: L.markSize
    property real stroke: L.markStroke          // in 24-unit icon space
    property color ink: Theme.text              // body, neck, head ring and legs
    property color bill: Theme.accent           // the Ember detail
    property bool showBill: true
    property bool faint: false

    implicitWidth: size
    implicitHeight: size
    opacity: faint ? L.layout.giantOpacity : 1

    readonly property string bodyPath: "M19.26 4.86A1.8 1.8 0 0 1 15.81 4.77L14.61 10.6C14.37 11.78 18.8 13.2 18.8 16"
        + "C18.8 18.4 16 18.6 12.2 18.6C7.9 18.6 4.2 16.6 2.2 10.9C3.3 12.25 5 12.55 6.6 12.55H12.03"
        + "C12.6 12.55 13.2 12.11 13.37 11.56L15.83 3.78A1.8 1.8 0 0 1 19.02 3.26"
    readonly property string billPath: "M19.02 3.26L21.95 4.5L19.26 4.86"
    readonly property string ringClose: "M19.02 3.26A1.8 1.8 0 0 1 19.26 4.86"
    readonly property string legsPath: "M10 18.6V22M14 18.6V22"

    function hex(c) {
        const two = v => ("0" + Math.round(v * 255).toString(16)).slice(-2)
        return "#" + two(c.r) + two(c.g) + two(c.b)
    }

    readonly property string svg: '<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" '
        + 'fill="none" stroke-linecap="round" stroke-linejoin="round" stroke-width="' + stroke + '">'
        + '<path d="' + billPath + 'Z" fill="' + hex(showBill ? bill : ink) + '" stroke="none"/>'
        + '<path d="' + billPath + '" stroke="' + hex(showBill ? bill : ink) + '"/>'
        + '<path d="' + bodyPath + '" stroke="' + hex(ink) + '"/>'
        + '<path d="' + ringClose + '" stroke="' + hex(ink) + '"/>'
        + '<path d="' + legsPath + '" stroke="' + hex(ink) + '"/></svg>'

    Image {
        anchors.fill: parent
        source: "data:image/svg+xml," + encodeURIComponent(mark.svg)
        sourceSize.width: Math.max(1, Math.round(mark.size * Screen.devicePixelRatio))
        sourceSize.height: Math.max(1, Math.round(mark.size * Screen.devicePixelRatio))
        fillMode: Image.PreserveAspectFit
        smooth: true
        asynchronous: false
        cache: true
    }

    Accessible.role: Accessible.Graphic
    Accessible.name: "GoOSe"
}
