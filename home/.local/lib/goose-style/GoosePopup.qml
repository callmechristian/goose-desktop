import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

// GoOSe popup sheet: an opaque Theme.overlay panel (radiusLg, hairline, soft
// shadow) with a header (icon, title, subtitle, actions, close), an optional
// fixed toolbar (tabs, search), a scrollable body (the default property, laid
// out by a ColumnLayout) and an optional footer whose actions sit on the right
// (primary last).
//     GoosePopup {
//         title: "Providers"; subtitle: "Where GoOSe sends requests"
//         anchorItem: composer; placement: "above"
//         GooseRowGroup { Layout.fillWidth: true; ... }
//         footer: [GooseButton { text: "Done"; variant: "primary"; onClicked: close() }]
//     }
// Placement (in the window, always inside it by edgeMargin):
//   "center": centred on anchorItem (or the window); width = preferredWidth.
//   "fill":   covers anchorItem (or the window): the panel sits edgeMargin
//             inside it and `backdrop` paints the margin, so nothing under the
//             popup (a scrolled transcript) shows around it.
//   "above" / "below": next to anchorItem, flipping when the other side has
//             more room; `align` picks the anchor edge (start | center | end).
//             These are menu-like: they close at once (closeInstantly).
// Never compute `placement` from `anchorItem`: hosts bind the anchor from the
// placement, so the two would form a binding loop.
// While open, the popup follows its anchor, its parent and the window overlay
// (moves, resizes, the first layout after start-up); `relayout++` still forces
// a fresh placement.
// Height fits the content up to maxHeight and the room available; the body
// scrolls beyond that, and follows keyboard focus. A leading ghost action in
// the footer sits on the content edge, like the close X. Enter: fade + 6px
// rise + 0.98 scale; exit: fade (none when closeInstantly).
// Lifecycle: aboutToShow() fires before the enter transition and opened()
// after it (durBase later), so do setup (focus, selection, data requests) in
// onAboutToShow.
// Cost: a closed popup holds only the containers for what its host declares
// (body, toolbar, header actions, footer) and the scrolling body. Its chrome
// (panel, shadow, header, toolbar strip, footer, close button, scroll bar) is
// built when the popup first shows, or on ensureBody() or with lazy: false,
// and its placement is computed from then on. A heavy body can be lazy too:
// put it in `bodyComponent` and it is built on the first open (after any
// declared body children; ids inside it stay local to it; ensureBody() builds
// it early). The toolbar, header actions and footer have the same option
// (toolbarComponent, headerActionsComponent, footerComponent,
// footerLeadingComponent; read back through toolbarItem and the like).
Popup {
    id: popup

    // ---- Content
    property string title
    property string subtitle
    property string iconName
    property bool showClose: true
    property bool compact: false            // 12px padding and a heading-size title
    property bool scrollable: true          // false: the body fills the height (own scrolling)
    property int bodySpacing: Theme.s3
    property int bodyPadding: pad           // side padding of the body (0 for edge-to-edge lists)
    default property alias body: bodyColumn.data
    property alias headerActions: headerActionsRow.data
    property alias toolbar: toolbarBox.data             // fixed strip under the header: tabs, a search field
    property alias footer: footerRow.data
    property alias footerLeading: footerLeadingRow.data
    property bool footerVisible: true       // false hides the footer (a save bar shown only while dirty)
    readonly property alias flickable: flick
    readonly property Item closeButton: internal.chrome ? internal.chrome.closeButton : null   // objectName "popupClose"; built on first show
    signal submitted()                      // Return/Enter not consumed by a child

    // ---- Lazy body
    property Component bodyComponent: null  // built into the body on first open (or at once: lazy false)
    property bool lazy: true                // false: build bodyComponent and the chrome up front
    readonly property Item bodyItem: internal.bodyItem
    function ensureBody() {
        internal.dress()
        return internal.bodyItem
    }
    // ---- Lazy slots: built into their slot with the chrome (first show, ensureBody() or
    // lazy: false), after any items declared in that slot. A pending one already counts for
    // hasHeader, hasToolbar and hasFooter. Ids inside stay local: reach them through *Item,
    // which is null until the first show (read it null-safe: footerItem?.width ?? 0). The
    // footer is built before footerLeading, which may size itself against it. Each is read
    // once: a change after it was built is ignored, with a warning.
    property Component toolbarComponent: null
    property Component headerActionsComponent: null
    property Component footerComponent: null
    property Component footerLeadingComponent: null
    readonly property Item toolbarItem: internal.toolbarItem
    readonly property Item headerActionsItem: internal.headerActionsItem
    readonly property Item footerItem: internal.footerItem
    readonly property Item footerLeadingItem: internal.footerLeadingItem
    onBodyComponentChanged: if (internal.bodyItem) internal.readOnce("bodyComponent")
    onToolbarComponentChanged: if (internal.chrome) internal.readOnce("toolbarComponent")
    onHeaderActionsComponentChanged: if (internal.chrome) internal.readOnce("headerActionsComponent")
    onFooterComponentChanged: if (internal.chrome) internal.readOnce("footerComponent")
    onFooterLeadingComponentChanged: if (internal.chrome) internal.readOnce("footerLeadingComponent")

    // ---- Placement and size
    property Item anchorItem: null
    property string placement: "center"     // above | below | center | fill
    property string align: "start"          // above/below: start | center | end
    property int edgeMargin: Theme.s3
    property int anchorGap: Theme.s2
    property real preferredWidth: GooseMetrics.px(400)   // 0: fit the content
    property real maxWidth: GooseMetrics.px(640)
    property real preferredHeight: 0                     // 0: fit the content
    property real maxHeight: GooseMetrics.px(720)
    property int elevation: modal ? 3 : 2
    property real radius: Theme.radiusLg    // 0 for a flush "fill" with edgeMargin 0
    property color backdrop: Theme.bg       // "fill": the region around the panel (match its canvas)
    // Anchored popups are menu-like: they close at once, so they never linger over
    // the control they just changed. Set false (or set `exit`) to fade instead.
    property bool closeInstantly: placement === "above" || placement === "below"

    readonly property int pad: compact ? Theme.s3 : Theme.s4
    readonly property bool hasHeader: title.length > 0 || subtitle.length > 0 || iconName.length > 0
                                      || showClose || headerActionsRow.children.length > 0
                                      || internal.pending(headerActionsComponent)
    readonly property bool hasFooter: footerVisible
                                      && (footerRow.children.length > 0 || footerLeadingRow.children.length > 0
                                          || internal.pending(footerComponent) || internal.pending(footerLeadingComponent))
    readonly property bool hasToolbar: toolbarBox.children.length > 0 || internal.pending(toolbarComponent)
    readonly property bool hasTop: hasHeader || hasToolbar
    readonly property bool overflowing: flick.contentHeight > flick.height + 1
    property real rise: 0                   // enter offset, animated
    property int relayout: 0                // bump to re-read the anchor geometry

    // ---- Geometry (parent coordinates), from the first show on
    function frame() {
        relayout
        internal.placementTick
        const p = popup.parent
        const o = popup.Overlay.overlay
        if (!p || !o)
            return null
        const w = p.mapFromItem(o, 0, 0)
        const win = {x: w.x, y: w.y, w: o.width, h: o.height}
        let ref = win
        const a = popup.anchorItem
        if (a) {
            a.x; a.y                        // follow moves inside the anchor's parent
            const at = p.mapFromItem(a, 0, 0)
            ref = {x: at.x, y: at.y, w: a.width, h: a.height}
        }
        return {win: win, ref: ref}
    }
    readonly property var geo: internal.chrome ? frame() : null
    readonly property real naturalWidth: preferredWidth > 0 ? preferredWidth : sheet.implicitWidth
    readonly property real naturalHeight: preferredHeight > 0 ? preferredHeight : sheet.implicitHeight
    readonly property real roomAbove: geo ? geo.ref.y - anchorGap - (geo.win.y + edgeMargin) : 0
    readonly property real roomBelow: geo ? geo.win.y + geo.win.h - edgeMargin - (geo.ref.y + geo.ref.h + anchorGap) : 0
    readonly property string side: {
        if (placement !== "above" && placement !== "below")
            return placement
        const want = Math.min(naturalHeight, maxHeight)
        if (placement === "above")
            return roomAbove >= want || roomAbove >= roomBelow ? "above" : "below"
        return roomBelow >= want || roomBelow >= roomAbove ? "below" : "above"
    }
    readonly property real fitWidth: {
        const g = geo
        if (!g)
            return naturalWidth
        const m = edgeMargin
        if (placement === "fill")
            return Math.max(0, Math.min(g.ref.x + g.ref.w, g.win.x + g.win.w) - Math.max(g.ref.x, g.win.x) - 2 * m)
        return Math.max(0, Math.min(naturalWidth, maxWidth, g.win.w - 2 * m))
    }
    readonly property real fitHeight: {
        const g = geo
        if (!g)
            return naturalHeight
        const m = edgeMargin
        if (placement === "fill")
            return Math.max(0, Math.min(g.ref.y + g.ref.h, g.win.y + g.win.h) - Math.max(g.ref.y, g.win.y) - 2 * m)
        const room = side === "above" ? roomAbove : side === "below" ? roomBelow : g.win.h - 2 * m
        return Math.max(0, Math.min(naturalHeight, maxHeight, room))
    }
    readonly property real fitX: {
        const g = geo
        if (!g)
            return 0
        const m = edgeMargin
        let x = g.ref.x
        if (placement === "fill")
            x = Math.max(g.ref.x, g.win.x) + m
        else if (placement === "center" || align === "center")
            x = g.ref.x + (g.ref.w - fitWidth) / 2
        else if (align === "end")
            x = g.ref.x + g.ref.w - fitWidth
        return Math.round(Math.max(g.win.x + m, Math.min(x, g.win.x + g.win.w - m - fitWidth)))
    }
    readonly property real fitY: {
        const g = geo
        if (!g)
            return 0
        const m = edgeMargin
        let y = g.ref.y + (g.ref.h - fitHeight) / 2
        if (placement === "fill")
            y = Math.max(g.ref.y, g.win.y) + m
        else if (side === "above")
            y = g.ref.y - anchorGap - fitHeight
        else if (side === "below")
            y = g.ref.y + g.ref.h + anchorGap
        return Math.round(Math.max(g.win.y + m, Math.min(y, g.win.y + g.win.h - m - fitHeight)))
    }

    x: fitX
    y: fitY
    width: fitWidth
    height: fitHeight
    margins: edgeMargin
    padding: 0
    focus: true
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
    transformOrigin: side === "above" ? Item.Bottom : side === "below" ? Item.Top : Item.Center
    onAboutToShow: {
        internal.dress()
        relayout++
    }
    Component.onCompleted: {
        if (!lazy)
            internal.dress()
    }

    enter: Transition {
        NumberAnimation {
            property: "opacity"; from: 0; to: 1; duration: Theme.durBase
            easing.type: Easing.BezierSpline; easing.bezierCurve: Theme.easeEmphasized
        }
        NumberAnimation {
            property: "scale"; from: 0.98; to: 1; duration: Theme.durBase
            easing.type: Easing.BezierSpline; easing.bezierCurve: Theme.easeEmphasized
        }
        NumberAnimation {
            property: "rise"; from: Theme.space(1.5); to: 0; duration: Theme.durBase
            easing.type: Easing.BezierSpline; easing.bezierCurve: Theme.easeEmphasized
        }
    }
    exit: closeInstantly ? null : fadeExit

    Overlay.modal: Rectangle {
        color: Theme.scrim
        Behavior on opacity {
            enabled: Theme.motion
            NumberAnimation { duration: Theme.durBase }
        }
    }
    Overlay.modeless: Rectangle {
        color: Theme.scrim
        Behavior on opacity {
            enabled: Theme.motion
            NumberAnimation { duration: Theme.durBase }
        }
    }

    // The background reaches past the panel by the shadow's extent, so the
    // shadow is part of it (grabs and popup windows include it); presses on the
    // shadow still count as outside the popup.
    leftInset: internal.surface ? -Math.ceil(internal.surface.shadow.reachSide) : 0
    rightInset: internal.surface ? -Math.ceil(internal.surface.shadow.reachSide) : 0
    topInset: internal.surface ? -Math.ceil(internal.surface.shadow.reachTop) : 0
    bottomInset: internal.surface ? -Math.ceil(internal.surface.shadow.reachBottom) : 0

    // The panel, its shadow and the "fill" backdrop are built into it on the first show.
    background: Item {
        id: backgroundRoot
    }

    contentItem: Item {
        id: sheet
        focus: true
        implicitWidth: internal.chrome ? internal.chrome.implicitWidth : 0
        implicitHeight: internal.chrome ? internal.chrome.implicitHeight : 0

        Accessible.role: Accessible.Dialog
        Accessible.name: popup.title
        Accessible.description: popup.subtitle
        Keys.onReturnPressed: popup.submitted()
        Keys.onEnterPressed: popup.submitted()

        // Body text never reaches the rounded corners: without a header or
        // footer the scroll area stops `radius` short of the edge.
        readonly property int edgeClear: Math.min(popup.pad, Math.ceil(popup.radius))
        readonly property int bodyTop: popup.hasTop ? Theme.s1 : popup.pad - edgeClear
        readonly property int bodyBottom: popup.hasFooter ? Theme.s2 : popup.pad - edgeClear

        // Internal state (ids are private to this file, so subclasses never collide).
        QtObject {
            id: internal
            property Item chrome: null          // the header, slots, footer and tools (chromeComponent)
            property Item surface: null         // the panel and its shadow (surfaceComponent)
            property Item bodyItem: null
            property Item toolbarItem: null
            property Item headerActionsItem: null
            property Item footerItem: null
            property Item footerLeadingItem: null
            property int placementTick: 0

            // A lazy slot that dress() has yet to build.
            function pending(component) {
                return !!component && !internal.chrome
            }
            function build(component, container, name) {
                if (!component)
                    return null
                const item = component.createObject(container)
                if (item)
                    container.ensurePolished()
                else
                    console.warn("GoosePopup: " + name + " failed:", component.errorString())
                return item
            }
            // A lazy component assigned after it was read is never built: say so, so a host
            // that binds one (`footerComponent: canEdit ? bar : null`) finds out in a --strict run.
            function readOnce(name) {
                console.warn("GoosePopup: " + name + " changed after the popup built it; it is read once"
                             + " (on the first show), so the change is ignored")
            }

            // The first show (or ensureBody(), or lazy: false) builds the lazy slots into
            // their containers, then the chrome and the panel, moves the containers and the
            // body into the chrome's slots, then builds the lazy body.
            function dress() {
                if (!internal.chrome) {
                    // Into the parked containers first, where declared items wait from mount, so
                    // the chrome measures them as it is made (the first frame has the full
                    // height) and a pending slot's has* flag never flickers. The footer comes
                    // before footerLeading, so a leading item sized against footerItem finds it.
                    internal.toolbarItem = internal.build(popup.toolbarComponent, toolbarBox, "toolbarComponent")
                    internal.headerActionsItem = internal.build(popup.headerActionsComponent, headerActionsRow,
                                                                "headerActionsComponent")
                    internal.footerItem = internal.build(popup.footerComponent, footerRow, "footerComponent")
                    internal.footerLeadingItem = internal.build(popup.footerLeadingComponent, footerLeadingRow,
                                                                "footerLeadingComponent")
                    internal.surface = surfaceComponent.createObject(backgroundRoot)
                    const c = chromeComponent.createObject(sheet)
                    toolbarBox.parent = c.toolbarSlot
                    flick.parent = c.bodySlot
                    footerLeadingRow.parent = c.footerLeadingSlot
                    footerRow.parent = c.footerSlot
                    headerActionsRow.parent = c.headerActionsSlot
                    flick.ScrollBar.vertical = scrollBarComponent.createObject(flick)
                    internal.chrome = c
                }
                if (!internal.bodyItem && popup.bodyComponent) {
                    const item = popup.bodyComponent.createObject(bodyColumn)
                    if (item) {
                        internal.bodyItem = item
                        bodyColumn.ensurePolished()
                        internal.chrome.layout.ensurePolished()
                    } else {
                        console.warn("GoosePopup: bodyComponent failed:", popup.bodyComponent.errorString())
                    }
                }
            }
        }
        Component {
            id: scrollBarComponent
            GooseScrollBar {}
        }
        Transition {
            id: fadeExit
            NumberAnimation { property: "opacity"; to: 0; duration: Theme.durFast; easing.type: Theme.easeStandard }
        }

        // ---- Made with the popup: containers for what the host declares, and the
        // scrolling body. dress() moves each into its slot in the chrome; they follow
        // the slot's size.
        ColumnLayout {
            id: toolbarBox
            width: parent ? parent.width : 0
            height: parent ? parent.height : 0
            spacing: Theme.s2
        }
        Flickable {
            id: flick
            width: parent ? parent.width : 0
            height: parent ? parent.height : 0
            // Counts the body when the popup fits its content (preferredWidth 0).
            implicitWidth: bodyColumn.implicitWidth + 2 * popup.bodyPadding
            clip: true
            contentWidth: width
            contentHeight: bodyColumn.implicitHeight + sheet.bodyTop + sheet.bodyBottom
            boundsBehavior: Flickable.StopAtBounds
            interactive: popup.scrollable && contentHeight > height
            // ScrollBar.vertical: a GooseScrollBar, attached on the first show (internal.dress).

            ColumnLayout {
                id: bodyColumn
                x: popup.bodyPadding
                y: sheet.bodyTop
                width: flick.width - 2 * popup.bodyPadding
                height: popup.scrollable ? implicitHeight
                                         : Math.max(implicitHeight, flick.height - sheet.bodyTop - sheet.bodyBottom)
                spacing: popup.bodySpacing
            }
        }
        RowLayout {
            id: footerLeadingRow
            width: parent ? parent.width : 0
            height: parent ? parent.height : 0
            spacing: Theme.s2
        }
        RowLayout {
            id: footerRow
            width: parent ? parent.width : 0
            height: parent ? parent.height : 0
            spacing: Theme.s2
        }
        RowLayout {
            id: headerActionsRow
            width: parent ? parent.width : 0
            height: parent ? parent.height : 0
            spacing: Theme.s1
        }

        // ---- Built on the first show (inside the sheet, so they never join the body)

        Component {
            id: surfaceComponent
            Item {
                readonly property alias shadow: dropShadow
                anchors.fill: parent
                // "fill" owns its whole region. The backdrop stays put while the panel
                // rises and scales in (it undoes the popup's scale about the same centre).
                Rectangle {
                    visible: popup.placement === "fill"
                    x: -popup.leftInset - popup.edgeMargin
                    y: -popup.topInset - popup.edgeMargin
                    width: popup.width + 2 * popup.edgeMargin
                    height: popup.height + 2 * popup.edgeMargin
                    scale: popup.scale > 0 ? 1 / popup.scale : 1
                    color: popup.backdrop
                }
                Item {
                    anchors.fill: parent
                    transform: Translate { y: popup.rise }
                    GooseShadow {
                        id: dropShadow
                        anchors.fill: panel
                        radius: popup.radius
                        level: popup.elevation
                    }
                    Rectangle {
                        id: panel
                        anchors.fill: parent
                        anchors.leftMargin: -popup.leftInset
                        anchors.rightMargin: -popup.rightInset
                        anchors.topMargin: -popup.topInset
                        anchors.bottomMargin: -popup.bottomInset
                        radius: popup.radius
                        color: Theme.overlay
                        // The hairline is drawn over the fill, so it reads the same over any
                        // window behind the popup (a translucent edge would show it through).
                        Rectangle {
                            anchors.fill: parent
                            radius: parent.radius
                            color: "transparent"
                            border.width: Theme.hairline
                            border.color: Theme.line
                        }
                    }
                }
            }
        }

        Component {
            id: chromeComponent
            Item {
                id: chromeItem
                anchors.fill: parent
                transform: Translate { y: popup.rise }
                implicitWidth: layout.implicitWidth
                implicitHeight: layout.implicitHeight

                readonly property alias layout: layout
                readonly property Item closeButton: closeLoader.item
                readonly property alias toolbarSlot: toolbarSlot
                readonly property alias bodySlot: bodySlot
                readonly property alias footerLeadingSlot: footerLeadingSlot
                readonly property alias footerSlot: footerSlot
                readonly property alias headerActionsSlot: headerActionsSlot
                readonly property int closeTrim: popup.showClose ? Theme.space(1.5) : 0   // X glyph aligns with the content edge

                // While open: every item whose move shifts the anchor or the popup's frame
                // in the window (both ancestor chains, up to the root, and the overlay).
                readonly property var watched: {
                    if (!popup.visible)
                        return []
                    const out = []
                    const add = item => {
                        for (let p = item; p; p = p.parent) {
                            if (out.indexOf(p) >= 0)
                                break
                            out.push(p)
                        }
                    }
                    add(popup.anchorItem)
                    add(popup.parent)
                    const o = popup.Overlay.overlay
                    if (o && out.indexOf(o) < 0)
                        out.push(o)
                    return out
                }
                Instantiator {
                    model: chromeItem.watched
                    delegate: Connections {
                        required property var modelData
                        target: modelData
                        ignoreUnknownSignals: true
                        function onXChanged() { internal.placementTick++ }
                        function onYChanged() { internal.placementTick++ }
                    }
                }

                ColumnLayout {
                    id: layout
                    anchors.fill: parent
                    spacing: 0

                    RowLayout {
                        id: header
                        visible: popup.hasHeader
                        Layout.fillWidth: true
                        Layout.topMargin: popup.pad
                        Layout.bottomMargin: Theme.s3
                        Layout.leftMargin: popup.pad
                        // Header tools sit outside the layout (see headerTools); keep their column free.
                        Layout.rightMargin: popup.pad + (headerTools.implicitWidth > 0
                                                         ? headerTools.implicitWidth - chromeItem.closeTrim + Theme.s2 : 0)
                        spacing: Theme.s3

                        Rectangle {
                            visible: popup.iconName.length > 0
                            Layout.alignment: Qt.AlignVCenter
                            implicitWidth: popup.compact ? Theme.controlSm : Theme.controlMd
                            implicitHeight: implicitWidth
                            radius: Theme.radiusMd
                            color: Theme.control
                            Loader {
                                anchors.centerIn: parent
                                active: popup.iconName.length > 0
                                sourceComponent: GooseIcon {
                                    name: popup.iconName
                                    size: popup.compact ? Theme.iconSm : Theme.iconMd
                                    stroke: Theme.iconStroke
                                    color: Theme.textMuted
                                }
                            }
                        }
                        ColumnLayout {
                            id: titles
                            Layout.fillWidth: true
                            Layout.alignment: Qt.AlignVCenter
                            spacing: Theme.space(0.5)
                            Text {
                                id: titleText
                                Layout.fillWidth: true
                                text: popup.title
                                textFormat: Text.PlainText
                                elide: Text.ElideRight
                                color: Theme.text
                                font.family: Theme.font
                                font.pixelSize: popup.compact ? Theme.fontHeading : Theme.fontTitle
                                font.weight: Theme.weightSemibold
                                font.letterSpacing: popup.compact ? 0 : Theme.trackingTight
                            }
                            Text {
                                Layout.fillWidth: true
                                visible: text.length > 0
                                text: popup.subtitle
                                textFormat: Text.PlainText
                                wrapMode: Text.Wrap
                                maximumLineCount: 3
                                elide: Text.ElideRight
                                color: Theme.textMuted
                                font.family: Theme.font
                                font.pixelSize: Theme.fontSmall
                            }
                        }
                    }

                    // The toolbar's container sits here.
                    Item {
                        id: toolbarSlot
                        visible: popup.hasToolbar
                        Layout.fillWidth: true
                        Layout.topMargin: popup.hasHeader ? 0 : popup.pad
                        Layout.bottomMargin: Theme.s3
                        Layout.leftMargin: popup.pad
                        Layout.rightMargin: popup.pad
                        implicitWidth: toolbarBox.implicitWidth
                        implicitHeight: toolbarBox.implicitHeight
                    }

                    // The scrolling body sits here.
                    Item {
                        id: bodySlot
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        Layout.preferredHeight: flick.contentHeight
                        Layout.topMargin: popup.hasTop ? 0 : sheet.edgeClear
                        Layout.bottomMargin: popup.hasFooter ? 0 : sheet.edgeClear
                        implicitWidth: flick.implicitWidth
                    }

                    Item {
                        id: footerBox
                        visible: popup.hasFooter
                        Layout.fillWidth: true
                        implicitWidth: footerLayout.implicitWidth + 2 * popup.pad
                        implicitHeight: footerLayout.implicitHeight + Theme.s3 + popup.pad
                        RowLayout {
                            id: footerLayout
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.bottom: parent.bottom
                            anchors.leftMargin: popup.pad
                            anchors.rightMargin: popup.pad
                            anchors.bottomMargin: popup.pad
                            spacing: Theme.s2
                            // footerLeading's container sits here.
                            Item {
                                id: footerLeadingSlot
                                visible: footerLeadingRow.children.length > 0
                                implicitWidth: footerLeadingRow.implicitWidth
                                implicitHeight: footerLeadingRow.implicitHeight
                                // A leading ghost action's icon or label sits on the content edge,
                                // also when it starts a row that wraps it (footerLeadingComponent's
                                // one root): the row moves as declared items would.
                                Layout.leftMargin: {
                                    let first = footerLeadingRow.visibleChildren.length > 0 ? footerLeadingRow.visibleChildren[0] : null
                                    if (first && (first instanceof RowLayout || first instanceof Row)
                                            && first.visibleChildren.length > 0)
                                        first = first.visibleChildren[0]
                                    return first && first.variant === "ghost" && first.leadInset !== undefined
                                           && !first.flushStart ? -first.leadInset : 0
                                }
                            }
                            Item { Layout.fillWidth: true }
                            // footer's container sits here.
                            Item {
                                id: footerSlot
                                implicitWidth: footerRow.implicitWidth
                                implicitHeight: footerRow.implicitHeight
                            }
                        }
                    }
                }

                // Keyboard focus moving into the body scrolls it into view (with room for
                // the focus ring).
                readonly property Item focusItem: popup.opened ? Window.activeFocusItem : null
                onFocusItemChanged: {
                    const item = focusItem
                    if (!item || !flick.interactive)
                        return
                    let p = item.parent
                    while (p && p !== bodyColumn)
                        p = p.parent
                    if (!p)
                        return
                    const top = item.mapToItem(flick.contentItem, 0, 0).y - Theme.s2
                    const bottom = top + item.height + 2 * Theme.s2
                    if (top < flick.contentY)
                        flick.contentY = Math.max(0, top)
                    else if (bottom > flick.contentY + flick.height)
                        flick.contentY = Math.min(flick.contentHeight - flick.height, bottom - flick.height)
                }

                // Hairlines appear only when they carry meaning: under the header (and
                // toolbar) once the body has scrolled, above the footer while content
                // runs underneath it.
                Rectangle {
                    visible: popup.hasTop
                    y: bodySlot.y
                    width: parent.width
                    height: Theme.hairline
                    color: Theme.line
                    opacity: flick.contentY > 1 ? 1 : 0
                    Behavior on opacity {
                        enabled: Theme.motion
                        NumberAnimation { duration: Theme.durFast }
                    }
                }
                Rectangle {
                    visible: popup.hasFooter && popup.overflowing
                    y: footerBox.y
                    width: parent.width
                    height: Theme.hairline
                    color: Theme.line
                }

                // Header actions and the close button, centred on the title's first line.
                // Kept outside the header layout so a button's size can never shift the title.
                RowLayout {
                    id: headerTools
                    visible: popup.hasHeader && implicitWidth > 0
                    x: parent.width - popup.pad - width + chromeItem.closeTrim
                    y: header.y + titles.y + Math.round((titleText.height - height) / 2)
                    height: Theme.controlSm
                    spacing: Theme.s1
                    // headerActions' container sits here.
                    Item {
                        id: headerActionsSlot
                        visible: headerActionsRow.children.length > 0
                        Layout.alignment: Qt.AlignVCenter
                        implicitWidth: headerActionsRow.implicitWidth
                        implicitHeight: headerActionsRow.implicitHeight
                    }
                    Item {
                        visible: popup.showClose
                        Layout.alignment: Qt.AlignVCenter
                        implicitWidth: Theme.controlSm
                        implicitHeight: Theme.controlSm
                        Loader {
                            id: closeLoader
                            anchors.fill: parent
                            active: popup.showClose
                            sourceComponent: GooseIconButton {
                                objectName: "popupClose"
                                iconName: "x"
                                hint: "Close"
                                size: "sm"
                                variant: "ghost"
                                onClicked: popup.close()
                            }
                        }
                    }
                }
            }
        }
    }
}
