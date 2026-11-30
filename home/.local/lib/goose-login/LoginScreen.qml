import QtQuick
import QtQuick.Controls
import "goose-style"
import "MonumentLayout.js" as L
import "LoginLogic.js" as Logic

// One screen of the lock surface: the Monument scene plus the corners.
// - Scene: Theme.bg under the shared backdrop picture (assets/backdrop-2560x1440.png, centred and
//   unscaled), and the mark.
// - The pointer's screen (primary) shows the monument (the 240 px goose) and the card: the line
//   under the mark (the account name; on the lock screen the lock-keyhole cue before it), the
//   password field and the message line, at MonumentLayout's offsets from the centre. Bottom right
//   the power button (with its menu) and, when there is a battery, the battery left of it.
// - Every other screen (quiet) shows the backdrop, one very large faint goose and the clock.
// - The clock (time and date) sits bottom left on every screen and never moves: Theme.text and
//   textMuted on the pointer's screen, textMuted and textSubtle elsewhere.
// - First appearance: until the shell is `ready` (it knows the card's screen and the motion
//   setting) only the backdrop shows. Then the screen begins in its role at once, with no hand-off,
//   and (intro) the mark, the card and the clock fade in over durSlow. A role that changes before
//   or during that fade is taken at once too.
// - Hand-off, for every later move of the pointer (MonumentLayout motion): arriving, the faint goose
//   condenses into the monument over durSlow on Theme.easeEmphasized (Easing.BezierSpline) and the
//   card fades in with a 6 px rise over durFast, cardInDelayMs (150) into the condense, once the
//   shrinking legs are clear of the name; leaving, the card fades out over durFast and the monument
//   grows back into the faint goose over durSlow. Motion off: instant; reduced: halved.
// - The card stays in the item tree on a quiet screen (opacity 0, no clicks), because its field is
//   that window's key sink: keys the compositor sends to this screen still reach the shared
//   AuthModel, so none is lost while the card moves.
// - Keys always end up in the password: a character or Backspace typed while the power button
//   has the focus (Tab) or while the power menu is open goes into the field (the menu closes). The
//   menu runs a row on Return, Enter or Space only when Up or Down chose it, never because the
//   pointer last rested on it, and an untouched menu closes after menuIdleMs.
// The shell sets primary (after the 120 ms dwell, Handoff.qml), ready, the auth model, the clock and
// the battery; it gets powerAction(action) and, after leave(), exitFinished(). stay() brings the
// card back when the exit did not happen (the session could not be started).
Item {
    id: screen

    // ---- set by the shell
    required property AuthModel auth
    property string mode: "login"               // "login" | "lock"
    property bool primary: true
    property string userName: "xhr1s"
    property date now: new Date()
    property bool hasBattery: false
    property int batteryPercent: 0
    property bool batteryCharging: false
    property bool pluggedIn: false             // on mains power (UPower.onBattery is false)
    property url backdropSource: Qt.resolvedUrl("assets/backdrop-2560x1440.png")
    property bool intro: false                  // fade the mark and the card in when the screen begins
    property bool ready: true                   // the shell knows the card's screen: begin
    property int menuIdleMs: 10000              // an untouched power menu closes after this

    // ---- to the shell
    signal powerAction(string action)
    signal exitFinished()
    signal activity()                           // a key or the pointer moved here (Caps Lock polling)
    readonly property bool pointerInside: hover.hovered
    readonly property bool begun: _begun

    property alias passwordField: password
    property alias powerButton: powerButton
    property alias powerMenu: powerMenu

    readonly property int cx: Math.floor(width / 2)
    readonly property int cy: Math.floor(height / 2)
    readonly property bool locking: mode === "lock"
    readonly property string motionMode: Theme.motion ? Theme.motionMode : "off"

    // 0: the monument (the card's screen), 1: the faint giant. cardShown: the card's reveal.
    property real markProgress: primary ? 0 : 1
    property real cardShown: primary ? 1 : 0
    property real sceneShown: 0                 // the mark, the card and the clock (not the backdrop)
    property bool leaving: false
    property bool menuKeyChoice: false          // the menu's lit row was chosen with Up/Down
    property bool _begun: false

    function focusField() {
        if (!powerMenu.opened)
            password.focusField()
    }

    // Signed in or unlocked: the card leaves (the scene stays), then exitFinished().
    function leave() {
        if (leaving)
            return
        leaving = true
        arrive.stop()
        depart.stop()
        cardBack.stop()
        powerMenu.close()
        if (!Theme.motion || cardShown <= 0) {
            cardShown = 0
            Qt.callLater(screen.exitFinished)
            return
        }
        exitCard.restart()
    }

    // The exit did not happen (the session could not be started): the card comes back.
    function stay() {
        if (!leaving)
            return
        leaving = false
        exitCard.stop()
        if (!primary || !Theme.motion) {
            _settle()
            return
        }
        cardBack.restart()
    }

    function _settle() {
        arrive.stop()
        depart.stop()
        cardBack.stop()
        markProgress = primary ? 0 : 1
        cardShown = primary && !leaving ? 1 : 0
    }

    // The first appearance: the screen takes its role at once (no hand-off) and fades in.
    function _begin() {
        if (_begun || !ready)
            return
        _begun = true
        _settle()
        if (intro && Theme.motion) {
            sceneShown = 0
            introAnimation.restart()
        } else {
            sceneShown = 1
        }
    }

    onPrimaryChanged: {
        if (!primary)
            powerMenu.close()
        if (leaving)
            return
        // Before the screen begins, while it fades in, or without motion: no hand-off.
        if (!_begun || introAnimation.running || !Theme.motion) {
            _settle()
            return
        }
        if (primary) {
            depart.stop()
            arrive.restart()
        } else {
            arrive.stop()
            depart.restart()
        }
    }

    // Deferred one turn: a lock surface learns its screen (and so its role) just after it is made.
    onReadyChanged: if (ready) Qt.callLater(screen._begin)

    Component.onCompleted: {
        if (!ready)
            return
        if (intro)
            Qt.callLater(screen._begin)
        else
            _begin()
    }

    // ---- keys that must reach the password

    // A character (Space too) or Backspace typed where the field is not: the field takes its focus
    // back and the key goes into the password. Returns true when it took the key.
    function _typeIntoField(event) {
        const backspace = event.key === Qt.Key_Backspace
        if (!backspace && !Logic.isTextKey(event.text, event.modifiers))
            return false
        event.accepted = true
        if (powerMenu.opened)
            powerMenu.close()
        password.focusField()
        auth.edit(backspace ? auth.text.slice(0, -1) : auth.text + event.text)
        screen.activity()
        return true
    }

    // Keys in the open power menu (its list and every row route them here, before the menu).
    function _menuKey(event) {
        menuIdle.restart()
        const key = event.key
        if (key === Qt.Key_Up || key === Qt.Key_Down) {
            menuKeyChoice = true                // the menu moves its highlight
            event.accepted = false
            return
        }
        if (key === Qt.Key_Escape) {
            event.accepted = false              // the menu closes itself
            return
        }
        if (key === Qt.Key_Return || key === Qt.Key_Enter || (key === Qt.Key_Space && menuKeyChoice)) {
            event.accepted = true
            const row = powerMenu.itemAt(powerMenu.currentIndex)
            if (menuKeyChoice && row && row.enabled && !event.isAutoRepeat)
                row.click()
            else
                powerMenu.close()               // a row the pointer left lit is not a choice
            return
        }
        if (key === Qt.Key_Tab || key === Qt.Key_Backtab) {
            event.accepted = true
            powerMenu.close()
            return
        }
        if (!_typeIntoField(event))
            event.accepted = false
    }

    ParallelAnimation {
        id: arrive
        NumberAnimation {
            target: screen; property: "markProgress"; to: 0
            duration: Theme.durSlow
            easing.type: Easing.BezierSpline
            easing.bezierCurve: Theme.easeEmphasized
        }
        SequentialAnimation {
            PauseAnimation { duration: Math.round(L.motion.cardInDelayMs * Theme.motionScale) }
            NumberAnimation {
                target: screen; property: "cardShown"; to: 1
                duration: Theme.durFast
                easing.type: Theme.easeStandard
            }
        }
    }

    ParallelAnimation {
        id: depart
        NumberAnimation {
            target: screen; property: "cardShown"; to: 0
            duration: Theme.durFast
            easing.type: Theme.easeStandard
        }
        SequentialAnimation {
            PauseAnimation { duration: Math.round(L.motion.growDelayMs * Theme.motionScale) }
            NumberAnimation {
                target: screen; property: "markProgress"; to: 1
                duration: Theme.durSlow
                easing.type: Easing.BezierSpline
                easing.bezierCurve: Theme.easeEmphasized
            }
        }
    }

    NumberAnimation {
        id: exitCard
        target: screen; property: "cardShown"; to: 0
        duration: Theme.durFast
        easing.type: Theme.easeStandard
        onFinished: screen.exitFinished()
    }

    NumberAnimation {
        id: cardBack
        target: screen; property: "cardShown"; to: 1
        duration: Theme.durFast
        easing.type: Theme.easeStandard
    }

    NumberAnimation {
        id: introAnimation
        target: screen; property: "sceneShown"; from: 0; to: 1
        duration: Theme.durSlow
        easing.type: Theme.easeStandard
    }

    HoverHandler {
        id: hover
        onPointChanged: {
            screen.activity()
            if (powerMenu.opened)
                menuIdle.restart()
        }
    }

    Timer {
        id: menuIdle
        interval: screen.menuIdleMs
        onTriggered: powerMenu.close()
    }

    // Keys the field leaves alone (Caps Lock, Shift, ...) still count as activity.
    Keys.onPressed: event => {
        screen.activity()
        event.accepted = false
    }

    // A click on the canvas gives the field its focus back.
    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.LeftButton
        onPressed: screen.focusField()
    }

    // ---- Scene: the backdrop picture, centred and unscaled over Theme.bg.
    Rectangle {
        anchors.fill: parent
        color: Theme.bg
    }
    Image {
        x: screen.cx - Math.floor(L.layout.backdropWidth / 2)
        y: screen.cy - Math.floor(L.layout.backdropHeight / 2)
        width: L.layout.backdropWidth
        height: L.layout.backdropHeight
        source: screen.backdropSource
        fillMode: Image.Pad
        smooth: false
        cache: true
        asynchronous: false
    }

    // ---- The mark: the monument, or the faint giant, or on its way between them. Each end has its
    // own raster at its own size; both follow one curve, so they read as one object, and both rest
    // crisp (whole-pixel position, scale exactly 1).
    Item {
        id: marks
        anchors.fill: parent
        opacity: screen.sceneShown

        readonly property var giant: L.giant(screen.width, screen.height)
        readonly property int heroSize: GooseMetrics.px(L.markSize)
        readonly property int heroX: screen.cx - Math.floor(heroSize / 2)
        readonly property int heroY: screen.cy + GooseMetrics.px(L.markTop)
        readonly property real p: screen.markProgress
        readonly property real fade: L.mix(1, L.layout.giantOpacity, p)
        readonly property real boxX: L.mix(heroX, giant.x, p)
        readonly property real boxY: L.mix(heroY, giant.y, p)

        MonumentMark {
            id: hero
            size: marks.heroSize
            x: marks.boxX
            y: marks.boxY
            transformOrigin: Item.TopLeft
            scale: L.mix(1, marks.giant.size / marks.heroSize, marks.p)
            opacity: (1 - marks.p) * marks.fade
            visible: opacity > 0.001
        }
        MonumentMark {
            id: giantMark
            size: marks.giant.size
            x: marks.boxX
            y: marks.boxY
            transformOrigin: Item.TopLeft
            scale: L.mix(marks.heroSize / marks.giant.size, 1, marks.p)
            opacity: marks.p * marks.fade
            visible: opacity > 0.001
            Accessible.ignored: true
        }
    }

    // ---- The card: line, field, message. Present on every screen (the key sink), shown on one.
    Item {
        id: card
        anchors.fill: parent
        opacity: screen.cardShown * screen.sceneShown
        transform: Translate { y: Math.round((1 - screen.cardShown) * GooseMetrics.px(L.layout.riseLength)) }

        NameLine {
            id: nameLine
            x: screen.cx - Math.floor(width / 2)
            y: screen.cy + GooseMetrics.px(L.lineTop)
            text: screen.userName
            iconName: screen.locking ? "lock-keyhole" : ""
        }

        PasswordField {
            id: password
            auth: screen.auth
            x: screen.cx - Math.floor(width / 2)
            y: screen.cy + GooseMetrics.px(L.fieldTop)
            width: GooseMetrics.px(L.fieldWidth)
            height: GooseMetrics.px(L.fieldHeight)
            submitName: screen.locking ? Logic.copy.unlock : Logic.copy.signIn
            interactive: screen.primary && !screen.leaving
            motionMode: screen.motionMode
        }

        MessageLine {
            id: message
            x: screen.cx - Math.floor(width / 2)
            y: screen.cy + GooseMetrics.px(L.messageTop)
            maxWidth: Math.min(GooseMetrics.px(L.layout.messageMaxWidth), screen.width - 2 * GooseMetrics.px(L.layout.cornerInk))
            message: screen.auth.message
        }
    }

    // ---- Bottom left: the clock, on every screen, in the same place. Its ink starts cornerInk
    // from the left edge (the figure "0"'s own bearing measured away), and the block from the time's
    // figure top to the date's baseline is centred on the power button.
    Item {
        id: clock
        anchors.fill: parent
        opacity: screen.sceneShown

        readonly property int buttonCentre: screen.height - GooseMetrics.px(L.layout.powerBottom)
                                            - Math.round(GooseMetrics.px(L.layout.powerSize) / 2)
        readonly property real figureTop: figure.tightBoundingRect.y          // negative: above the baseline
        readonly property real span: timeLabel.baselineOffset + figureTop + timeLabel.height
                                     + GooseMetrics.px(L.layout.clockGap) + dateLabel.baselineOffset
        readonly property int blockTop: Math.round(buttonCentre - span / 2)

        TextMetrics {
            id: figure
            font: timeLabel.font
            text: "0"
        }

        Text {
            id: timeLabel
            x: Math.round(GooseMetrics.px(L.layout.cornerInk) - figure.tightBoundingRect.x)
            y: clock.blockTop
            text: Logic.clockTime(screen.now)
            textFormat: Text.PlainText
            color: screen.primary ? Theme.text : Theme.textMuted
            font.family: Theme.font
            font.pixelSize: Theme.fontTitle
            font.weight: Theme.weightMedium
            font.features: { "tnum": 1 }
            Behavior on color {
                enabled: Theme.motion
                ColorAnimation { duration: Theme.durBase }
            }
        }
        Text {
            id: dateLabel
            x: timeLabel.x
            y: timeLabel.y + timeLabel.height + GooseMetrics.px(L.layout.clockGap)
            text: Logic.clockDate(screen.now)
            textFormat: Text.PlainText
            color: screen.primary ? Theme.textMuted : Theme.textSubtle
            font.family: Theme.font
            font.pixelSize: Theme.fontSmall
            font.features: { "tnum": 1 }
            Behavior on color {
                enabled: Theme.motion
                ColorAnimation { duration: Theme.durBase }
            }
        }
        Accessible.role: Accessible.StaticText
        Accessible.name: timeLabel.text + ", " + dateLabel.text
    }

    // ---- Bottom right, the card's screen only: battery and power.
    Item {
        id: corner
        anchors.fill: parent
        opacity: screen.cardShown * screen.sceneShown
        visible: opacity > 0

        Row {
            id: battery
            visible: screen.hasBattery
            x: powerButton.x - GooseMetrics.px(L.layout.batteryGap) - width
            y: Math.round(powerButton.y + (powerButton.height - height) / 2)
            spacing: GooseMetrics.px(L.layout.batteryIconGap)

            GooseIcon {
                anchors.verticalCenter: parent.verticalCenter
                name: Logic.batteryIcon(screen.batteryPercent, screen.batteryCharging)
                size: Theme.iconMd
                stroke: Theme.iconStroke
                color: Logic.batteryLow(screen.batteryPercent, screen.batteryCharging, screen.pluggedIn)
                       ? Theme.warning : Theme.textMuted
            }
            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: screen.batteryPercent + "%"
                textFormat: Text.PlainText
                color: Theme.textMuted
                font.family: Theme.font
                font.pixelSize: Theme.fontSmall
                font.features: { "tnum": 1 }
            }
            Accessible.role: Accessible.StaticText
            Accessible.name: Logic.batteryName(screen.batteryPercent, screen.batteryCharging)
        }

        GooseIconButton {
            id: powerButton
            x: screen.width - GooseMetrics.px(L.layout.powerRight) - width
            y: screen.height - GooseMetrics.px(L.layout.powerBottom) - height
            size: "lg"
            iconName: "power"
            text: Logic.copy.power              // the accessible name; no tooltip (a popup window)
            selected: powerMenu.opened
            enabled: screen.primary                     // leaving keeps its look; the click is refused
            onClicked: {
                if (screen.leaving)
                    return
                powerMenu.opened ? powerMenu.close() : powerMenu.open()
            }
            // Typing after Tab brought the focus here goes on into the password; Return and Enter
            // still open the menu.
            Keys.onPressed: event => screen._typeIntoField(event)

            GooseMenu {
                id: powerMenu
                x: powerButton.width - width
                y: -height - Theme.s2
                transformOrigin: Item.BottomRight
                // From open() on, not after the entrance: an arrow key during it is already a choice.
                onAboutToShow: {
                    screen.menuKeyChoice = false
                    menuIdle.restart()
                }
                onClosed: {
                    menuIdle.stop()
                    screen.menuKeyChoice = false
                    Qt.callLater(screen.focusField)
                }
                // The level-2 shadow is drawn in bands; on the near-black canvas each faint band
                // rounds away on its own, so the bands are composited once, in a layer.
                Component.onCompleted: if (background) background.layer.enabled = true

                // The rows light under the pointer even without a platform theme: controls in a popup take
                // hover from the platform theme, and a session may run without one (no hover effects).
                // The style's list, plus the keys: it holds the menu's focus until a row is lit.
                contentItem: ListView {
                    implicitHeight: contentHeight
                    model: powerMenu.contentModel
                    currentIndex: powerMenu.currentIndex
                    interactive: false
                    keyNavigationEnabled: false
                    clip: true
                    focus: true
                    Keys.onPressed: event => screen._menuKey(event)
                    HoverHandler {
                        onPointChanged: menuIdle.restart()
                    }
                }

                GooseMenuItem {
                    visible: screen.locking
                    note: true
                    iconName: "info"
                    text: Logic.copy.lockNote
                }
                GooseMenuSeparator { visible: screen.locking }
                GooseMenuItem {
                    text: "Sleep"
                    iconName: "moon"
                    onTriggered: screen.powerAction("sleep")
                    hoverEnabled: true
                    onHoveredChanged: if (hovered) screen.menuKeyChoice = false
                    Keys.onPressed: event => screen._menuKey(event)
                }
                GooseMenuItem {
                    text: "Restart"
                    iconName: "rotate-ccw"
                    onTriggered: screen.powerAction("restart")
                    hoverEnabled: true
                    onHoveredChanged: if (hovered) screen.menuKeyChoice = false
                    Keys.onPressed: event => screen._menuKey(event)
                }
                GooseMenuItem {
                    text: "Shut down"
                    iconName: "power"
                    onTriggered: screen.powerAction("poweroff")
                    hoverEnabled: true
                    onHoveredChanged: if (hovered) screen.menuKeyChoice = false
                    Keys.onPressed: event => screen._menuKey(event)
                }
            }
        }
    }
}
