pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "ProfileLogic.js" as Profile
import "PersonLogic.js" as Person

// A date with a precision (CONTACTS-HUB.md 11.3): Year, Month or Day (and "Month & day" for yearless dates such as a name
// day), a year row you can page, a month grid, a day calendar, and a live result line with the age. The value is the stored
// text: YYYY, YYYY-MM, YYYY-MM-DD or --MM-DD ("" when unknown).
ColumnLayout {
    id: picker
    property var field: ({})
    property var value: null
    property bool compact: false          // inside an entry: no big summary boxes
    signal edited(var next)

    readonly property var allowed: field.precision || ["year", "month", "day"]
    readonly property string text: value === null || value === undefined ? "" : String(value)
    readonly property var parsed: Person.parseDate(text)
    readonly property string precision: parsed ? parsed.precision : (allowed.indexOf("day") >= 0 ? "day" : allowed[0])
    property int viewYear: parsed && parsed.year ? parsed.year : new Date().getFullYear() - (field.derived === "age" ? 30 : 0)
    property int viewMonth: parsed && parsed.month ? parsed.month : new Date().getMonth() + 1
    readonly property int year: parsed ? parsed.year : 0
    readonly property int month: parsed ? parsed.month : 0
    readonly property int day: parsed ? parsed.day : 0
    spacing: GooseMetrics.px(10)
    objectName: "datePicker"

    function pad(n) { return (n < 10 ? "0" : "") + n; }
    function compose(level, y, m, d) {
        if (level === "year") return String(y);
        if (level === "month") return y + "-" + pad(m);
        if (level === "yearless") return "--" + pad(m) + "-" + pad(d);
        return y + "-" + pad(m) + "-" + pad(d);
    }
    function daysIn(y, m) { return new Date(y || 2000, m, 0).getDate(); }
    function setPrecision(level) {
        const y = picker.year || viewYear;
        const m = picker.month || viewMonth;
        const d = Math.min(picker.day || 1, daysIn(y, m));
        edited(compose(level, y, m, d));
    }
    function setYear(y) {
        viewYear = y;
        const m = picker.month || 1;
        const d = Math.min(picker.day || 1, daysIn(y, m));
        edited(compose(picker.precision === "yearless" ? "day" : picker.precision, y, m, d));
    }
    function setMonth(m) {
        viewMonth = m;
        const y = picker.year || viewYear;
        const level = picker.precision === "year" ? "month" : picker.precision;
        edited(compose(level, y, m, Math.min(picker.day || 1, daysIn(y, m))));
    }
    function setDay(d) {
        const y = picker.year || viewYear;
        const m = picker.month || viewMonth;
        edited(compose(picker.precision === "yearless" ? "yearless" : "day", y, m, d));
    }
    readonly property var levels: allowed.map(level => ({key: level, label: level === "year" ? "Year" : level === "month" ? "Month" : level === "day" ? "Day" : "Month & day"}))
    readonly property bool hasYear: allowed.some(level => level !== "yearless") && precision !== "yearless"
    readonly property var months: Profile.MONTHS

    // the result
    readonly property string resultTitle: parsed ? Person.entryDate(text) || Person.monthDay(text) : "No date"
    readonly property string resultLine: {
        if (!parsed) return "Pick a precision, then the date.";
        const now = Date.now();
        if (field.derived === "age" && parsed.precision === "day") {
            const age = Person.ageOf(text, now);
            const next = Person.nextBirthday(text, now);
            return "Age " + age + (next ? " · turns " + (age + 1) + " in " + next.days + " days" : "");
        }
        if (parsed.year) {
            const since = Person.sinceParts(text, now);
            return since ? since.value + " " + since.unit + " ago" : "In the future";
        }
        const next = Person.nextOccurrence(parsed.month, parsed.day, now);
        return next ? "Next in " + next.days + " days" : "";
    }

    PSeg {
        visible: picker.levels.length > 1
        Layout.fillWidth: true
        model: picker.levels
        current: picker.precision
        onPicked: key => picker.setPrecision(key)
    }
    // three summaries (the mockup's YEAR | MONTH | DAY boxes)
    RowLayout {
        visible: !picker.compact && picker.levels.length > 1
        Layout.fillWidth: true
        spacing: GooseMetrics.px(8)
        Repeater {
            model: picker.levels
            delegate: Rectangle {
                id: box
                required property var modelData
                readonly property bool on: picker.precision === modelData.key
                Layout.fillWidth: true
                Layout.preferredWidth: 1
                implicitHeight: GooseMetrics.px(44)
                radius: GooseMetrics.px(10)
                color: on ? P.accentSoft : "#0E1012"
                border.width: GooseMetrics.border
                border.color: on ? P.accentLine : P.line
                Column {
                    anchors.centerIn: parent
                    spacing: 1
                    Text { anchors.horizontalCenter: parent.horizontalCenter; text: box.modelData.label; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9); font.letterSpacing: 1; font.capitalization: Font.AllUppercase }
                    Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        color: P.text
                        font.family: Style.font; font.pixelSize: GooseMetrics.px(12.5); font.weight: Font.DemiBold
                        text: !picker.parsed ? "–" : box.modelData.key === "year" ? (picker.year ? "~ " + picker.year : "–")
                            : box.modelData.key === "month" ? (picker.month ? picker.months[picker.month - 1] + (picker.year ? " " + picker.year : "") : "–")
                            : box.modelData.key === "yearless" ? (picker.day ? picker.day + " " + picker.months[picker.month - 1] : "–")
                            : (picker.day && picker.year ? picker.day + " " + picker.months[picker.month - 1] + " " + picker.year : "–")
                    }
                }
            }
        }
    }
    // years
    ColumnLayout {
        visible: picker.hasYear
        Layout.fillWidth: true
        spacing: GooseMetrics.px(6)
        RowLayout {
            Layout.fillWidth: true
            Text { text: "Year"; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.letterSpacing: 1.1; font.capitalization: Font.AllUppercase; Layout.fillWidth: true }
            ContactButton { iconName: "chevron-left"; implicitHeight: GooseMetrics.px(26); implicitWidth: GooseMetrics.px(30); onClicked: picker.viewYear -= 5; objectName: "yearPrev" }
            ContactButton { iconName: "chevron-right"; implicitHeight: GooseMetrics.px(26); implicitWidth: GooseMetrics.px(30); onClicked: picker.viewYear += 5; objectName: "yearNext" }
        }
        RowLayout {
            Layout.fillWidth: true
            spacing: GooseMetrics.px(7)
            Repeater {
                model: 5
                delegate: Rectangle {
                    id: yearCell
                    required property int index
                    readonly property int yr: picker.viewYear - 2 + index
                    readonly property bool on: picker.year === yr
                    Layout.fillWidth: true
                    Layout.preferredWidth: 1
                    implicitHeight: GooseMetrics.px(38)
                    radius: GooseMetrics.px(10)
                    color: on ? P.accentSoft : yearArea.containsMouse ? P.controlHover : P.control
                    border.width: GooseMetrics.border
                    border.color: on ? P.accent : P.line
                    objectName: "year_" + yr
                    Text { anchors.centerIn: parent; text: yearCell.yr; color: yearCell.on ? P.text : P.muted; font.family: Style.font; font.pixelSize: GooseMetrics.px(15); font.weight: yearCell.on ? Font.Bold : Font.Medium }
                    MouseArea { id: yearArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: picker.setYear(yearCell.yr) }
                }
            }
        }
    }
    // months
    ColumnLayout {
        visible: picker.precision !== "year"
        Layout.fillWidth: true
        spacing: GooseMetrics.px(6)
        Text { text: "Month"; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.letterSpacing: 1.1; font.capitalization: Font.AllUppercase }
        GridLayout {
            Layout.fillWidth: true
            columns: 6
            columnSpacing: GooseMetrics.px(6)
            rowSpacing: GooseMetrics.px(6)
            Repeater {
                model: 12
                delegate: Rectangle {
                    id: monthCell
                    required property int index
                    readonly property bool on: picker.month === index + 1
                    Layout.fillWidth: true
                    Layout.preferredWidth: 1
                    implicitHeight: GooseMetrics.px(32)
                    radius: GooseMetrics.px(9)
                    color: on ? P.accentSoft : monthArea.containsMouse ? P.controlHover : P.control
                    border.width: GooseMetrics.border
                    border.color: on ? P.accent : P.line
                    objectName: "month_" + (index + 1)
                    Text { anchors.centerIn: parent; text: picker.months[monthCell.index]; color: monthCell.on ? P.text : P.muted; font.family: Style.font; font.pixelSize: GooseMetrics.px(12.5); font.weight: monthCell.on ? Font.Bold : Font.Medium }
                    MouseArea { id: monthArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: picker.setMonth(monthCell.index + 1) }
                }
            }
        }
    }
    // days
    ColumnLayout {
        visible: picker.precision === "day" || picker.precision === "yearless"
        Layout.fillWidth: true
        spacing: GooseMetrics.px(6)
        Text { text: "Day"; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.letterSpacing: 1.1; font.capitalization: Font.AllUppercase }
        GridLayout {
            id: calendar
            Layout.fillWidth: true
            columns: 7
            columnSpacing: GooseMetrics.px(4)
            rowSpacing: GooseMetrics.px(4)
            readonly property int calYear: picker.year || picker.viewYear
            readonly property int calMonth: picker.month || picker.viewMonth
            readonly property int offset: (new Date(calYear, calMonth - 1, 1).getDay() + 6) % 7
            readonly property int count: picker.daysIn(calYear, calMonth)
            Repeater {
                model: ["M", "T", "W", "T", "F", "S", "S"]
                delegate: Text { required property string modelData; Layout.fillWidth: true; horizontalAlignment: Text.AlignHCenter; text: modelData; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.weight: Font.Bold }
            }
            Repeater {
                model: calendar.offset + calendar.count
                delegate: Item {
                    id: dayCell
                    required property int index
                    readonly property int number: index - calendar.offset + 1
                    readonly property bool real: number >= 1
                    readonly property bool on: real && picker.day === number
                    Layout.fillWidth: true
                    Layout.preferredWidth: 1
                    implicitHeight: GooseMetrics.px(30)
                    objectName: real ? "day_" + number : ""
                    Rectangle { anchors.fill: parent; visible: dayCell.real; radius: GooseMetrics.px(8); color: dayCell.on ? P.accent : dayArea.containsMouse ? P.controlHover : "transparent" }
                    Text { visible: dayCell.real; anchors.centerIn: parent; text: dayCell.number; color: dayCell.on ? P.onAccent : P.muted; font.family: Style.font; font.pixelSize: GooseMetrics.px(13); font.weight: dayCell.on ? Font.Bold : Font.Medium }
                    MouseArea { id: dayArea; anchors.fill: parent; enabled: dayCell.real; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: picker.setDay(dayCell.number) }
                }
            }
        }
    }
    // the result
    Rectangle {
        Layout.fillWidth: true
        implicitHeight: GooseMetrics.px(56)
        radius: GooseMetrics.px(12)
        color: "#0E1012"
        border.width: GooseMetrics.border
        border.color: P.line
        objectName: "dateResult"
        RowLayout {
            anchors { fill: parent; leftMargin: GooseMetrics.px(14); rightMargin: GooseMetrics.px(8) }
            spacing: GooseMetrics.px(12)
            PIcon { name: picker.field.derived === "age" ? "cake" : "calendar"; size: GooseMetrics.px(20); stroke: 1.7; color: P.subtle }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 0
                Text { objectName: "dateTitle"; text: picker.resultTitle; color: P.text; font.family: Style.font; font.pixelSize: GooseMetrics.px(18); font.weight: Font.Bold }
                Text { objectName: "dateLine"; Layout.fillWidth: true; text: picker.resultLine; color: P.muted; font.family: Style.font; font.pixelSize: GooseMetrics.px(12.5); elide: Text.ElideRight }
            }
            ContactButton { visible: picker.text.length > 0; text: "Clear"; implicitHeight: GooseMetrics.px(28); onClicked: picker.edited("") }
        }
    }
}
