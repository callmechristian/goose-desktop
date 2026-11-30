.pragma library

// The person database's tokens beyond GooseStyle.js: the same Graphite and Ember values the mockups use (Theme.qml's
// control, sunken, ember-adjacent and status colours), named once so the panels read alike. Plain JS.

var control = "#1F2326";          // Theme.control: chips, rows on a surface
var controlHover = "#262A2E";     // Theme.controlHover
var sunken = "#0E1012";           // Theme.sunken: wells, fields
var surface = "#121517";
var raised = "#171A1D";
var overlay = "#1A1E21";
var line = Qt.rgba(0.933, 0.918, 0.894, 0.075);
var lineStrong = Qt.rgba(0.933, 0.918, 0.894, 0.13);
var dashed = Qt.rgba(0.933, 0.918, 0.894, 0.22);
var dim = Qt.rgba(0.933, 0.918, 0.894, 0.15);
var ghostLine = Qt.rgba(0.933, 0.918, 0.894, 0.16);
var text = "#EEEAE4";
var muted = "#A6ACA9";
var subtle = "#7D8583";
var disabled = "#555C5B";
var onAccent = "#1A0F08";
var accent = "#D98B5F";
var accentText = "#E8A477";
var accentSoft = Qt.rgba(0.851, 0.545, 0.373, 0.14);
var accentLine = Qt.rgba(0.851, 0.545, 0.373, 0.5);
var ember = "#F2803A";
var success = "#A8B99A";
var warning = "#E9C75F";
var danger = "#F2889B";
var info = "#9AADB8";
var teal = "#86B5AE";

function rgba(hex, alpha) {
    var value = String(hex).replace("#", "");
    return Qt.rgba(parseInt(value.substr(0, 2), 16) / 255, parseInt(value.substr(2, 2), 16) / 255, parseInt(value.substr(4, 2), 16) / 255, alpha);
}
