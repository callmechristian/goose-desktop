pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import Quickshell
import "goose-style"

// The dock clock. It opens the month and the selected day's agenda above the
// dock; the agenda reader runs only while the popover is open.
Item {
    id: control
    required property var model
    property bool panelVisible: true
    // The island the popover lines up with (its right edge); the button otherwise.
    property Item popupAnchor: null
    property string timeText: ""
    property string dateText: ""
    readonly property bool popupVisible: popup.visible
    // The three dock popovers share GoosePopup's width.
    readonly property int popoverWidth: GooseMetrics.px(400)
    property var viewingModel: null
    property bool destroying: false
    property bool initialized: false
    signal openCalendar(string day)
    implicitWidth: button.implicitWidth
    implicitHeight: button.implicitHeight

    function closePopup(): void { if (popup) popup.visible = false; }
    function openPopover(): void {
        if (popup.visible) frame.enter();
        else popup.visible = true;
    }
    // Escape, the close button and the clock fade it out; everything else is immediate.
    function dismissPopover(): void {
        if (popup.visible) frame.leave();
    }
    function togglePopover(): void {
        if (popup.visible && !frame.leaving) dismissPopover();
        else openPopover();
    }
    function releaseView(): void {
        const previous = viewingModel;
        viewingModel = null;
        if (previous) previous.closeView();
    }
    function updateView(): void {
        if (!popup) return;
        if (viewingModel && (!popup.visible || viewingModel !== model)) releaseView();
        if (!destroying && popup.visible && model && !viewingModel) {
            viewingModel = model;
            model.openView();
        }
    }
    onPanelVisibleChanged: if (!panelVisible) closePopup()
    onVisibleChanged: if (!visible) closePopup()
    onModelChanged: if (initialized) updateView()
    Component.onCompleted: {
        initialized = true;
        updateView();
    }
    Component.onDestruction: {
        destroying = true;
        releaseView();
    }

    PanelButton {
        id: button
        objectName: "calendarButton"
        anchors.fill: parent
        label: control.timeText
        iconName: control.timeText.length > 0 ? "" : "calendar"
        monospaced: true
        labelSize: Theme.fontBody
        foreground: Theme.text
        held: popup.visible && !frame.leaving
        showIndicator: false
        hint: (control.dateText.length > 0 ? control.dateText + " · " : "") + "Calendar and agenda"
        Accessible.name: (control.dateText.length > 0 ? control.dateText + " " : "") + control.timeText + ", calendar"
        onClicked: if (control.panelVisible) control.togglePopover()
    }

    PopupWindow {
        id: popup
        objectName: "calendarPopup"
        visible: false
        grabFocus: true
        anchor.item: control.popupAnchor || button
        // The anchor rect stays inside the panel window: its right edge is the
        // island's right edge plus the shadow room (the screen edge at most).
        anchor.rect.x: control.popupAnchor ? control.popupAnchor.width + frame.sideRoom - 1 : 0
        anchor.rect.y: frame.bottomRoom - (control.popupAnchor ? Theme.s2 : Theme.s3)
        anchor.rect.width: 1
        anchor.rect.height: 1
        anchor.edges: control.popupAnchor ? Edges.Top | Edges.Right : Edges.Top | Edges.Left
        anchor.gravity: control.popupAnchor ? Edges.Top | Edges.Left : Edges.Top | Edges.Right
        anchor.adjustment: PopupAdjustment.SlideX | PopupAdjustment.FlipY
        implicitWidth: frame.implicitWidth
        implicitHeight: frame.implicitHeight
        color: "transparent"
        // Input only where the card rests, never following the entrance transform.
        mask: Region { item: frame.restItem }
        onClosed: control.closePopup()
        onVisibleChanged: {
            control.updateView();
            if (visible) {
                frame.enter();
                focusContent.restart();
            }
        }
        Timer {
            id: focusContent
            interval: 0
            onTriggered: if (popup.visible) content.forceActiveFocus()
        }
        // Enter: a fade, a 6px rise and 0.98 -> 1 over durBase; leave: a fade over durFast.
        GoosePopoverFrame {
            id: frame
            anchors.fill: parent
            onLeaveFinished: control.closePopup()
            GooseCard {
                id: card
                readonly property real screenWidth: popup.screen ? popup.screen.width : GooseMetrics.px(1280)
                readonly property real screenHeight: popup.screen ? popup.screen.height : GooseMetrics.px(900)
                x: frame.sideRoom
                y: frame.topRoom
                width: Math.min(control.popoverWidth, screenWidth - 2 * GooseMetrics.gap)
                height: Math.min(GooseMetrics.px(600), screenHeight - GooseMetrics.px(120))
                fill: Theme.overlay
                elevation: 2
                padding: 0
                CalendarAgendaContent {
                    id: content
                    objectName: "calendarAgendaContent"
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    model: control.model
                    active: popup.visible
                    onCloseRequested: control.dismissPopover()
                    onOpenCalendar: day => {
                        control.closePopup();
                        control.openCalendar(day);
                    }
                }
            }
        }
    }
}
