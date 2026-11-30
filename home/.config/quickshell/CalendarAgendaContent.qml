pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "goose-style"
import "CalendarAgenda.js" as CalendarAgenda

// The calendar popover's content (DesktopCalendar draws the panel around it):
// the month (the selected day on an accentSoft disc, today in Ember ink with a
// hairline ring), then the selected day's agenda.
// Keys: arrows move the day, Page Up/Down the month, Escape closes.
FocusScope {
    id: content
    required property var model
    // False while the popover is hidden: loading placeholders and spinners rest.
    property bool active: true
    signal closeRequested()
    signal openCalendar(string day)
    implicitWidth: GooseMetrics.px(400)
    implicitHeight: GooseMetrics.px(600)
    // Ember Calendar's own preferences: its calendar colour, font and week start.
    readonly property color accent: model.settings && model.settings.accent ? model.settings.accent : Theme.accent
    readonly property bool customAccent: !Qt.colorEqual(accent, Theme.accent)
    readonly property color accentSoft: customAccent ? Theme.alpha(accent, 0.14) : Theme.accentSoft
    readonly property color accentInk: customAccent ? accent : Theme.accentText
    readonly property string fontFamily: model.settings && model.settings.fontFamily ? model.settings.fontFamily : Theme.font
    readonly property int weekStart: model.settings && model.settings.weekStart !== undefined ? model.settings.weekStart : 1
    readonly property real dayHeight: Math.min(Theme.space(9), Math.max(GooseMetrics.px(26), (height - GooseMetrics.px(330)) / 6))
    readonly property var agenda: model.agendaEvents || []
    readonly property bool isToday: model.selectedDate === model.todayDate
    // Only while someone looks: the reader starts on first open, so `ready` is
    // false from login until then.
    readonly property bool loadingAgenda: model.viewers > 0 && (model.loading || !model.ready) && !model.error
    readonly property bool showingToday: isToday && model.monthDate.substring(0, 7) === model.todayDate.substring(0, 7)
    property alias agendaList: agendaList
    property alias dateGrid: dateGrid

    function dateFromKey(key) {
        const parts = String(key).split("-").map(Number);
        return new Date(parts[0], parts[1] - 1, parts[2], 12);
    }
    function dateKey(date) {
        return date.getFullYear() + "-" + String(date.getMonth() + 1).padStart(2, "0") + "-" + String(date.getDate()).padStart(2, "0");
    }
    function dayLabel(day) { return Qt.formatDateTime(dateFromKey(day), "dddd, d MMMM"); }
    function weekdayLabel(index) { return Qt.formatDateTime(new Date(2024, 0, 7 + ((weekStart + index) % 7), 12), "ddd"); }
    function shiftDay(day, offset) {
        const date = dateFromKey(day);
        date.setDate(date.getDate() + offset);
        return dateKey(date);
    }
    function focusDay(day) {
        for (let index = 0; index < dayRepeater.count; index++) {
            const button = dayRepeater.itemAt(index);
            if (button && button.date === day) { button.forceActiveFocus(); return; }
        }
    }
    // Agenda times: the start (or the start date when it began on an earlier
    // day) over the end (or the end date when it runs past the selected day).
    function startText(event) {
        if (event.allDay) return "All day";
        const start = new Date(event.start);
        if (!isFinite(start.getTime())) return "";
        return CalendarAgenda.dateKey(start) === model.selectedDate ? CalendarAgenda.clock(start) : Qt.formatDate(start, "d MMM");
    }
    function endText(event) {
        if (event.allDay) {
            const last = CalendarAgenda.addDays(event.end, -1);
            return last && CalendarAgenda.dateKey(last) !== model.selectedDate ? "to " + Qt.formatDate(last, "d MMM") : "";
        }
        const end = new Date(event.end);
        if (!isFinite(end.getTime())) return "";
        return CalendarAgenda.dateKey(end) === model.selectedDate ? CalendarAgenda.clock(end) : Qt.formatDate(end, "d MMM");
    }

    Keys.onEscapePressed: closeRequested()
    Keys.onPressed: event => {
        if (event.key === Qt.Key_PageUp || event.key === Qt.Key_PageDown) {
            content.model.navigateMonth(event.key === Qt.Key_PageUp ? -1 : 1);
            event.accepted = true;
        }
    }

    ColumnLayout {
        anchors { fill: parent; margins: Theme.s4; bottomMargin: Theme.s3 }
        spacing: 0

        // Header (GoosePopup anatomy): the month is the title; month steps and
        // close sit on its first line without changing its height.
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.s2
            Text {
                id: monthLabel
                objectName: "calendarMonthLabel"
                Layout.fillWidth: true
                text: Qt.formatDateTime(content.dateFromKey(content.model.monthDate), "MMMM yyyy")
                textFormat: Text.PlainText
                elide: Text.ElideRight
                color: Theme.text
                font.family: Theme.font
                font.pixelSize: Theme.fontTitle
                font.weight: Theme.weightSemibold
                font.letterSpacing: Theme.trackingTight
            }
            Item {
                Layout.preferredWidth: headerTools.implicitWidth
                Layout.preferredHeight: monthLabel.implicitHeight
                Layout.rightMargin: -Theme.space(1.5)
                Row {
                    id: headerTools
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Theme.s1
                    GooseIconButton {
                        objectName: "calendarMonthPrevious"
                        size: "sm"
                        iconName: "chevron-left"
                        hint: "Previous month"
                        onClicked: content.model.navigateMonth(-1)
                    }
                    GooseIconButton {
                        objectName: "calendarMonthNext"
                        size: "sm"
                        iconName: "chevron-right"
                        hint: "Next month"
                        onClicked: content.model.navigateMonth(1)
                    }
                    // Close stands a little apart from the month steps.
                    Item { width: Theme.s1; height: 1 }
                    GooseIconButton {
                        objectName: "calendarClose"
                        size: "sm"
                        iconName: "x"
                        hint: "Close calendar"
                        onClicked: content.closeRequested()
                    }
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.topMargin: Theme.s3
            Layout.bottomMargin: Theme.s1
            spacing: 0
            Repeater {
                model: 7
                Text {
                    required property int index
                    Layout.fillWidth: true
                    Layout.preferredWidth: 1
                    text: content.weekdayLabel(index)
                    textFormat: Text.PlainText
                    color: Theme.textSubtle
                    font.family: content.fontFamily
                    font.pixelSize: Theme.fontCaption
                    font.weight: Theme.weightMedium
                    horizontalAlignment: Text.AlignHCenter
                }
            }
        }
        GridLayout {
            id: dateGrid
            objectName: "calendarDateGrid"
            Layout.fillWidth: true
            Layout.preferredHeight: 6 * content.dayHeight + 5 * rowSpacing
            columns: 7
            rowSpacing: GooseMetrics.px(2)
            columnSpacing: 0
            Repeater {
                id: dayRepeater
                model: content.model.gridDays || []
                Button {
                    id: dayButton
                    required property string modelData
                    readonly property string date: modelData
                    readonly property bool selected: date === content.model.selectedDate
                    readonly property bool today: date === content.model.todayDate
                    readonly property bool inMonth: date.substring(0, 7) === content.model.monthDate.substring(0, 7)
                    readonly property bool hasEvents: {
                        const events = content.model.events;
                        return content.model.hasEvents(date);
                    }
                    readonly property real disc: Math.min(width, height) - GooseMetrics.px(2)
                    objectName: "calendarDay-" + date
                    Layout.fillWidth: true
                    Layout.preferredWidth: 1
                    Layout.preferredHeight: content.dayHeight
                    padding: 0
                    hoverEnabled: true
                    focusPolicy: Qt.TabFocus
                    Accessible.name: content.dayLabel(date) + (today ? ", today" : "") + (hasEvents ? ", has events" : "")
                    Accessible.selected: selected
                    background: Item {
                        Rectangle {
                            id: dayDisc
                            anchors.centerIn: parent
                            width: dayButton.disc
                            height: width
                            radius: width / 2
                            // The selection mark is the soft Ember disc; today alone gets a hairline ring.
                            color: dayButton.selected ? content.accentSoft : Theme.clear
                            border.width: dayButton.today && !dayButton.selected ? Theme.hairline : 0
                            border.color: Theme.lineHover
                            Behavior on color {
                                enabled: Theme.motion
                                ColorAnimation { duration: Theme.durFast }
                            }
                            Rectangle {
                                anchors.fill: parent
                                radius: parent.radius
                                color: dayButton.down ? Theme.pressTint : dayButton.hovered ? Theme.hoverTint : Theme.clear
                                Behavior on color {
                                    enabled: Theme.motion
                                    ColorAnimation { duration: Theme.durFast }
                                }
                            }
                        }
                        GooseFocusRing {
                            target: dayDisc
                            radius: dayDisc.radius
                            offset: -Theme.focusWidth
                            shown: dayButton.visualFocus
                        }
                    }
                    contentItem: Item {
                        Text {
                            id: dayNumber
                            anchors.centerIn: parent
                            text: Number(dayButton.date.substring(8, 10))
                            textFormat: Text.PlainText
                            color: dayButton.today || dayButton.selected ? content.accentInk
                                : dayButton.inMonth ? Theme.text : Theme.textDisabled
                            font.family: content.fontFamily
                            font.pixelSize: Theme.fontSmall
                            font.weight: dayButton.today || dayButton.selected ? Theme.weightSemibold : Theme.weightRegular
                            font.features: { "tnum": 1 }
                        }
                        // Event mark: a dot just under the figures (they have no descenders).
                        Rectangle {
                            anchors.horizontalCenter: parent.horizontalCenter
                            anchors.top: dayNumber.baseline
                            anchors.topMargin: GooseMetrics.px(3)
                            width: GooseMetrics.px(4)
                            height: width
                            radius: width / 2
                            visible: dayButton.hasEvents
                            color: dayButton.today || dayButton.selected ? content.accentInk
                                : dayButton.inMonth ? Theme.textMuted : Theme.textDisabled
                        }
                    }
                    onClicked: content.model.selectDate(date)
                    Keys.onPressed: event => {
                        let offset = 0;
                        if (event.key === Qt.Key_Left) offset = -1;
                        else if (event.key === Qt.Key_Right) offset = 1;
                        else if (event.key === Qt.Key_Up) offset = -7;
                        else if (event.key === Qt.Key_Down) offset = 7;
                        if (offset) {
                            const date = content.shiftDay(dayButton.date, offset);
                            content.model.selectDate(date);
                            Qt.callLater(() => content.focusDay(date));
                            event.accepted = true;
                        }
                    }
                    HoverHandler { cursorShape: Qt.PointingHandCursor }
                }
            }
        }

        GooseDivider {
            Layout.topMargin: Theme.s3
            Layout.bottomMargin: Theme.s3
            Layout.leftMargin: -Theme.s4
            Layout.rightMargin: -Theme.s4
        }

        // The selected day's agenda: the day and its calendar, Refresh, and the reader's error in
        // the group's notice slot (what happened, the reason, then Try again; Refresh steps aside
        // meanwhile, so there is one retry, and the notice's icon turns while it retries). The
        // group has no rows: the agenda list follows it. (It keeps the heading's objectName;
        // `title` is its text.)
        GooseRowGroup {
            id: agendaHeader
            objectName: "calendarAgendaHeading"
            Layout.fillWidth: true
            Layout.bottomMargin: hasNotice ? Theme.s3 : Theme.s2
            title: content.isToday ? "Today" : content.dayLabel(content.model.selectedDate)
            description: (content.isToday ? content.dayLabel(content.model.selectedDate) + " · " : "")
                + (content.model.calendarName || "Personal")
            headerTrailing: GooseIconButton {
                objectName: "agendaRefresh"
                // On the title's line without growing it; the icon's ink ends on the content edge.
                Layout.topMargin: -Theme.s1
                Layout.bottomMargin: -Theme.s1
                Layout.rightMargin: -Theme.space(1.5)
                visible: !content.model.error
                size: "sm"
                iconName: "refresh-cw"
                hint: "Refresh agenda"
                busy: content.active && content.model.loading === true
                onClicked: content.model.refresh()
            }
            notice: GooseNotice {
                id: agendaError
                objectName: "calendarAgendaError"
                visible: !!content.model.error
                busy: content.active && content.model.loading === true
                tone: "danger"
                heading: "Can't load your agenda"
                text: content.model.error || ""
                maximumLines: 3
                actions: GooseButton {
                    objectName: "agendaRetry"
                    size: "sm"
                    text: "Try again"
                    iconName: "refresh-cw"
                    onClicked: content.model.retry()
                }
            }
        }

        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true
            // The error notice stands in for the agenda: its room keeps the footer
            // inside the card on short screens (125% on 768-900px).
            Layout.minimumHeight: agendaError.visible ? 0 : Theme.s10
            Layout.leftMargin: -Theme.s2
            Layout.rightMargin: -Theme.s2
            ListView {
                id: agendaList
                objectName: "calendarAgendaList"
                anchors.fill: parent
                clip: true
                spacing: Theme.space(0.5)
                boundsBehavior: Flickable.StopAtBounds
                model: content.agenda
                ScrollBar.vertical: GooseScrollBar {}
                onModelChanged: positionViewAtBeginning()
                delegate: Button {
                    id: agendaRow
                    required property var modelData
                    required property int index
                    readonly property string endLabel: content.endText(modelData)
                    objectName: "calendarAgendaRow-" + index
                    width: agendaList.width
                    implicitHeight: eventContent.implicitHeight + topPadding + bottomPadding
                    leftPadding: Theme.s2
                    rightPadding: Theme.s2
                    topPadding: Theme.s2
                    bottomPadding: Theme.s2
                    hoverEnabled: true
                    focusPolicy: Qt.TabFocus
                    Accessible.name: content.model.eventTimeLabel(modelData) + ", " + (modelData.summary || "Untitled event")
                        + (modelData.location ? ", " + modelData.location : "")
                    background: Rectangle {
                        radius: Theme.radiusMd
                        color: agendaRow.down ? Theme.pressTint : agendaRow.hovered ? Theme.hoverTint : Theme.clear
                        Behavior on color {
                            enabled: Theme.motion
                            ColorAnimation { duration: Theme.durFast }
                        }
                        GooseFocusRing {
                            radius: parent.radius
                            offset: -Theme.focusWidth
                            shown: agendaRow.visualFocus
                        }
                    }
                    contentItem: RowLayout {
                        id: eventContent
                        spacing: Theme.s3
                        ColumnLayout {
                            Layout.fillWidth: false
                            Layout.preferredWidth: Theme.space(13)
                            Layout.alignment: Qt.AlignTop
                            spacing: Theme.space(0.5)
                            Text {
                                Layout.fillWidth: true
                                text: content.startText(agendaRow.modelData)
                                textFormat: Text.PlainText
                                elide: Text.ElideRight
                                color: agendaRow.modelData.allDay ? Theme.textMuted : Theme.text
                                font.family: content.fontFamily
                                font.pixelSize: Theme.fontSmall
                                font.weight: Theme.weightMedium
                                font.features: { "tnum": 1 }
                            }
                            Text {
                                Layout.fillWidth: true
                                visible: text.length > 0
                                text: agendaRow.endLabel
                                textFormat: Text.PlainText
                                elide: Text.ElideRight
                                color: Theme.textSubtle
                                font.family: content.fontFamily
                                font.pixelSize: Theme.fontCaption
                                font.features: { "tnum": 1 }
                            }
                        }
                        ColumnLayout {
                            Layout.fillWidth: true
                            Layout.alignment: Qt.AlignTop
                            spacing: Theme.space(0.5)
                            Text {
                                Layout.fillWidth: true
                                text: agendaRow.modelData.summary || "Untitled event"
                                textFormat: Text.PlainText
                                color: Theme.text
                                font.family: content.fontFamily
                                font.pixelSize: Theme.fontBody
                                wrapMode: Text.Wrap
                                maximumLineCount: 2
                                elide: Text.ElideRight
                            }
                            Text {
                                Layout.fillWidth: true
                                visible: !!agendaRow.modelData.location
                                text: agendaRow.modelData.location || ""
                                textFormat: Text.PlainText
                                color: Theme.textMuted
                                font.family: content.fontFamily
                                font.pixelSize: Theme.fontSmall
                                elide: Text.ElideRight
                            }
                        }
                    }
                    onClicked: content.openCalendar(content.model.selectedDate)
                    HoverHandler { cursorShape: Qt.PointingHandCursor }
                }
            }
            // More below: the agenda fades out above the footer.
            Rectangle {
                anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
                height: Theme.s5
                visible: agendaList.contentHeight > agendaList.height && !agendaList.atYEnd
                gradient: Gradient {
                    GradientStop { position: 0; color: Theme.alpha(Theme.overlay, 0) }
                    GradientStop { position: 1; color: Theme.overlay }
                }
            }
            // Loading: rows shaped like the agenda.
            Column {
                anchors { left: parent.left; right: parent.right; top: parent.top; leftMargin: Theme.s2; rightMargin: Theme.s2; topMargin: Theme.s2 }
                visible: content.active && agendaList.count === 0 && content.loadingAgenda
                spacing: Theme.s4
                Repeater {
                    model: 3
                    Row {
                        spacing: Theme.s3
                        GooseSkeleton { width: Theme.space(10); height: Theme.s3 }
                        Column {
                            spacing: Theme.s2
                            GooseSkeleton { width: GooseMetrics.px(150); height: Theme.s3 }
                            GooseSkeleton { width: GooseMetrics.px(96); height: Theme.s3 }
                        }
                    }
                }
            }
            GooseEmptyState {
                objectName: "calendarAgendaEmpty"
                anchors.centerIn: parent
                width: Math.min(parent.width, implicitWidth)
                visible: agendaList.count === 0 && !content.model.error && !content.loadingAgenda
                compact: true
                iconName: "calendar"
                title: "Nothing scheduled"
                body: content.isToday ? "Your day is free." : "No events on this day."
            }
        }

        // Footer: back to today, and the full calendar app.
        RowLayout {
            Layout.fillWidth: true
            Layout.topMargin: Theme.s2
            spacing: Theme.s2
            // Back to today: only while another day or month is showing.
            GooseButton {
                objectName: "calendarToday"
                variant: "ghost"
                size: "sm"
                flushStart: true
                text: "Today"
                hint: "Show today's agenda"
                visible: !content.showingToday
                onClicked: content.model.showToday()
            }
            Item { Layout.fillWidth: true }
            GooseButton {
                objectName: "calendarOpen"
                variant: "ghost"
                size: "sm"
                // Opens another app: the kit's external-link (as GooseRow `external`), its ink
                // on the refresh button's right edge above.
                Layout.rightMargin: -GooseMetrics.px(8)
                text: "Open calendar"
                trailingIconName: "external-link"
                hint: "Open this day in Ember Calendar"
                onClicked: content.openCalendar(content.model.selectedDate)
            }
        }
    }
}
