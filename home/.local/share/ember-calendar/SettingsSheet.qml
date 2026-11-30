pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "icons" as Icons
import "Style.js" as Style

Popup {
    id: sheet
    objectName: "calendarSettings"
    required property CalendarStore calendarModel
    property color accentColor: Style.accent
    property string fontFamily: Style.font
    property bool applying: false
    property string validationError: ""
    property bool preserveDraftOnOpen: false
    component LucideSpinBox: SpinBox {
        id: spin
        up.indicator: Rectangle {
            x: spin.mirrored ? 1 : spin.width - width - 1
            y: 1
            height: spin.height / 2 - 1; implicitWidth: 16; implicitHeight: 10
            color: spin.up.pressed ? "#2B3033" : "transparent"
            Icons.GooseIcon { anchors.centerIn: parent; name: "chevron-up"; size: 12; color: parent.enabled ? spin.palette.buttonText : Style.quiet; opacity: parent.enabled ? 1 : 0.4 }
        }
        down.indicator: Rectangle {
            x: spin.mirrored ? 1 : spin.width - width - 1
            y: spin.height - height - 1
            height: spin.height / 2 - 1; implicitWidth: 16; implicitHeight: 10
            color: spin.down.pressed ? "#2B3033" : "transparent"
            Icons.GooseIcon { anchors.centerIn: parent; name: "chevron-down"; size: 12; color: parent.enabled ? spin.palette.buttonText : Style.quiet; opacity: parent.enabled ? 1 : 0.4 }
        }
    }
    parent: Overlay.overlay
    modal: true; focus: true
    closePolicy: applying ? Popup.NoAutoClose : Popup.CloseOnEscape
    width: Math.min(500, parent ? parent.width - 40 : 500)
    height: Math.min(settingsColumn.implicitHeight + 48, parent ? parent.height - 40 : 650)
    x: parent ? Math.round((parent.width - width) / 2) : 0
    y: parent ? Math.round((parent.height - height) / 2) : 0
    padding: 24
    background: Rectangle { radius: 10; color: Style.surface; border.color: "#343B3D" }
    Overlay.modal: Rectangle { color: "#AA050708" }
    onOpened: {
        if (preserveDraftOnOpen) { preserveDraftOnOpen = false; return; }
        const s = calendarModel.settings;
        accentField.text = s.accent; fontField.text = s.fontFamily; weekCombo.currentIndex = s.weekStart === 0 ? 1 : 0;
        heightSpin.value = s.hourHeight; startSpin.value = s.startHour; agendaSpin.value = s.agendaWidth;
        validationError = ""; applying = false; calendarModel.settingsError = "";
    }
    function reopenSavedDraft(): void { if (!opened) { preserveDraftOnOpen = true; open(); } }
    function apply(): void {
        if (!/^#[0-9a-fA-F]{6}$/.test(accentField.text)) { validationError = "Use a six-digit hex color, such as #D98B5F."; return; }
        if (!fontField.text.trim()) { validationError = "Choose a font family."; return; }
        validationError = ""; applying = true;
        calendarModel.saveSettings({accent: accentField.text, fontFamily: fontField.text.trim(), weekStart: weekCombo.currentIndex === 0 ? 1 : 0,
            hourHeight: heightSpin.value, startHour: startSpin.value, agendaWidth: agendaSpin.value}, "dialog");
    }
    Connections {
        target: sheet.calendarModel
        function onSettingsSaved(tag) { if (sheet.opened && sheet.applying && tag === "dialog") { sheet.applying = false; sheet.close(); } }
        function onSettingsErrorChanged() { if (sheet.calendarModel.settingsError && sheet.calendarModel.settingsErrorTag === "dialog") sheet.applying = false; }
    }
    contentItem: Flickable {
        contentWidth: width; contentHeight: settingsColumn.implicitHeight
        clip: true; boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar { width: 5 }
        ColumnLayout {
            id: settingsColumn
            width: parent.width; spacing: 20
            RowLayout {
                Layout.fillWidth: true
                ColumnLayout {
                    Layout.fillWidth: true; spacing: 5
                    Text { text: "Make it yours"; color: Style.text; font.family: sheet.fontFamily; font.pixelSize: 24; font.weight: Font.Medium; font.letterSpacing: -0.5 }
                    Text { text: "A few quiet details. All saved locally."; color: Style.quiet; font.family: sheet.fontFamily; font.pixelSize: 12 }
                }
                Item { Layout.fillWidth: true }
                CalButton { iconName: "x"; quiet: true; enabled: !sheet.applying; fontFamily: sheet.fontFamily; tip: "Close settings · Escape"; onClicked: sheet.close() }
            }
            RowLayout {
                Layout.fillWidth: true; spacing: 12
                ColumnLayout {
                    Layout.fillWidth: true; spacing: 7
                    Text { text: "Accent color"; color: Style.muted; font.family: sheet.fontFamily; font.pixelSize: 12 }
                    CalField { id: accentField; objectName: "settingsAccent"; Layout.fillWidth: true; accentColor: sheet.accentColor; fontFamily: sheet.fontFamily; maximumLength: 7; placeholderText: "#D98B5F"; enabled: !sheet.applying }
                }
                Rectangle { width: 37; height: 37; Layout.alignment: Qt.AlignBottom; radius: 7; color: /^#[0-9a-fA-F]{6}$/.test(accentField.text) ? accentField.text : Style.accent; border.color: Style.border }
            }
            ColumnLayout {
                Layout.fillWidth: true; spacing: 7
                Text { text: "Font family"; color: Style.muted; font.family: sheet.fontFamily; font.pixelSize: 12 }
                CalField { id: fontField; objectName: "settingsFont"; Layout.fillWidth: true; accentColor: sheet.accentColor; fontFamily: sheet.fontFamily; placeholderText: "Adwaita Sans"; enabled: !sheet.applying }
            }
            RowLayout {
                Layout.fillWidth: true
                Text { text: "Week starts on"; color: Style.text; font.family: sheet.fontFamily; font.pixelSize: 13; Layout.fillWidth: true }
                Item { Layout.fillWidth: true }
                ComboBox {
                    id: weekCombo; objectName: "settingsWeekStart"; Layout.preferredWidth: 120; model: ["Monday", "Sunday"]; font.family: sheet.fontFamily; font.pixelSize: 12; enabled: !sheet.applying; palette.button: Style.raised; palette.buttonText: Style.text; palette.text: Style.text; palette.base: Style.background; palette.highlight: sheet.accentColor
                    indicator: Icons.GooseIcon {
                        name: "chevron-down"; size: 14; color: Style.text; opacity: weekCombo.enabled ? 1 : 0.4
                        x: weekCombo.mirrored ? weekCombo.padding : weekCombo.width - width - weekCombo.padding
                        y: weekCombo.topPadding + (weekCombo.availableHeight - height) / 2
                    }
                }
            }
            Rectangle { Layout.fillWidth: true; height: 1; color: Style.border }
            RowLayout {
                Layout.fillWidth: true
                ColumnLayout {
                    Layout.fillWidth: true; spacing: 4
                    Text { text: "Hour spacing"; color: Style.text; font.family: sheet.fontFamily; font.pixelSize: 13 }
                    Text { text: "Pixels per hour in the week grid"; color: Style.quiet; font.family: sheet.fontFamily; font.pixelSize: 11 }
                }
                Item { Layout.fillWidth: true }
                LucideSpinBox { id: heightSpin; objectName: "settingsHourHeight"; Layout.preferredWidth: 120; from: 40; to: 120; stepSize: 4; editable: true; enabled: !sheet.applying; font.family: sheet.fontFamily; palette.button: Style.raised; palette.buttonText: Style.text; palette.text: Style.text; palette.base: Style.background; palette.highlight: sheet.accentColor }
            }
            RowLayout {
                Layout.fillWidth: true
                ColumnLayout {
                    Layout.fillWidth: true; spacing: 4
                    Text { text: "Start the day at"; color: Style.text; font.family: sheet.fontFamily; font.pixelSize: 13 }
                    Text { text: "Initial scroll position · 24-hour time"; color: Style.quiet; font.family: sheet.fontFamily; font.pixelSize: 11 }
                }
                Item { Layout.fillWidth: true }
                LucideSpinBox { id: startSpin; objectName: "settingsStartHour"; Layout.preferredWidth: 120; from: 0; to: 23; editable: true; enabled: !sheet.applying; font.family: sheet.fontFamily; palette.button: Style.raised; palette.buttonText: Style.text; palette.text: Style.text; palette.base: Style.background; palette.highlight: sheet.accentColor }
            }
            RowLayout {
                Layout.fillWidth: true
                ColumnLayout {
                    Layout.fillWidth: true; spacing: 4
                    Text { text: "Agenda width"; color: Style.text; font.family: sheet.fontFamily; font.pixelSize: 13 }
                    Text { text: "You can also drag the divider"; color: Style.quiet; font.family: sheet.fontFamily; font.pixelSize: 11 }
                }
                Item { Layout.fillWidth: true }
                LucideSpinBox { id: agendaSpin; objectName: "settingsAgendaWidth"; Layout.preferredWidth: 120; from: 240; to: 480; stepSize: 10; editable: true; enabled: !sheet.applying; font.family: sheet.fontFamily; palette.button: Style.raised; palette.buttonText: Style.text; palette.text: Style.text; palette.base: Style.background; palette.highlight: sheet.accentColor }
            }
            Text { Layout.fillWidth: true; text: "N  New event     T  Today     ← →  Previous / next week\nCtrl+Enter  Save event     Escape  Close dialog"; color: Style.quiet; font.family: sheet.fontFamily; font.pixelSize: 11; lineHeight: 1.6; wrapMode: Text.Wrap }
            Text { visible: text.length > 0; Layout.fillWidth: true; text: sheet.validationError || sheet.calendarModel.settingsError; color: Style.danger; font.family: sheet.fontFamily; font.pixelSize: 12; wrapMode: Text.Wrap; textFormat: Text.PlainText }
            RowLayout {
                Layout.fillWidth: true
                CalButton {
                    text: "Reset defaults"; quiet: true; enabled: !sheet.applying; fontFamily: sheet.fontFamily
                    onClicked: { accentField.text = Style.accent; fontField.text = Style.font; weekCombo.currentIndex = 0; heightSpin.value = 64; startSpin.value = 8; agendaSpin.value = 300; }
                }
                Item { Layout.fillWidth: true }
                CalButton { text: "Cancel"; quiet: true; enabled: !sheet.applying; fontFamily: sheet.fontFamily; onClicked: sheet.close() }
                CalButton { objectName: "saveSettings"; text: sheet.applying ? "Saving…" : "Save"; primary: true; enabled: !sheet.applying; accentColor: sheet.accentColor; fontFamily: sheet.fontFamily; onClicked: sheet.apply() }
            }
        }
    }
}
