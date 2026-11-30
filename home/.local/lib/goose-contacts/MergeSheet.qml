pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "Tier.js" as Tier
import "MergeLogic.js" as MergeLogic

// The merge sheet (CONTACTS-HUB.md 9.9), a Signal-panel tool: the members side by side, the name to keep (a radio per
// distinct name, or Custom with given, middle and family), the tier (1-7, 0 for none; hidden for a business), the kind,
// and a preview of what the merged contact keeps. Enter merges, Esc cancels.
FocusScope {
    id: sheet
    objectName: "mergeSheet"
    property var store: null
    property var tiers: []
    property var uids: []
    property var members: []
    property bool loading: false
    property string loadError: ""
    // -1: Custom. Otherwise an index into `choices`.
    property int nameIndex: 0
    property string customGiven: ""
    property string customMiddle: ""
    property string customFamily: ""
    property string customBusiness: ""
    property string tierSlug: ""
    property string kindValue: "person"
    property int loadToken: 0
    signal cancelRequested()

    readonly property bool busy: store ? store.mergeBusy : false
    readonly property string error: store ? store.mergeError : ""
    readonly property bool business: kindValue === "business"
    readonly property var choices: MergeLogic.nameChoices(members)
    readonly property var chosenParts: {
        if (nameIndex >= 0 && nameIndex < choices.length) return choices[nameIndex].name;
        return {prefix: "", given: customGiven, middle: customMiddle, family: customFamily, suffix: ""};
    }
    readonly property string chosenName: {
        if (business) return nameIndex >= 0 && nameIndex < choices.length ? choices[nameIndex].label : customBusiness.trim();
        return MergeLogic.compose(chosenParts);
    }
    readonly property var preview: MergeLogic.preview(members, chosenName)
    readonly property bool typing: customGivenField.input.activeFocus || customMiddleField.input.activeFocus
        || customFamilyField.input.activeFocus || customBusinessField.input.activeFocus
    readonly property bool ready: members.length === uids.length && uids.length >= 2 && !loading
    readonly property bool valid: ready && chosenName.length > 0
    readonly property string tierText: tierSlug.length ? Tier.name(tiers, tierSlug) : "No tier"

    function open(list): void {
        uids = list;
        members = [];
        loading = true;
        loadError = "";
        loadToken++;
        const token = loadToken;
        if (store) store.mergeError = "";
        const found = new Array(list.length);
        let left = list.length;
        list.forEach((uid, at) => {
            store.ask("get", {uid: uid}, reply => {
                if (token !== sheet.loadToken) return;
                if (!reply.ok) sheet.loadError = (reply.error && reply.error.message) || "A contact could not be opened";
                else found[at] = MergeLogic.member(reply.contact);
                left--;
                if (left === 0) sheet.finishLoading(found);
            });
        });
        forceActiveFocus();
    }
    function finishLoading(found): void {
        loading = false;
        if (loadError.length) { members = []; return; }
        members = found;
        nameIndex = choices.length ? choices.findIndex(choice => choice.memberIndex === MergeLogic.fullestName(found)) : -1;
        if (nameIndex < 0) nameIndex = 0;
        const first = found[MergeLogic.fullestName(found)];
        customGiven = first.name.given;
        customMiddle = first.name.middle;
        customFamily = first.name.family;
        customBusiness = first.fn;
        kindValue = MergeLogic.allBusiness(found) ? "business" : "person";
        tierSlug = MergeLogic.closestTier(tiers, found);
        forceActiveFocus();
    }
    function pickName(index): void {
        const previous = nameIndex;
        nameIndex = index;
        if (index < 0) {   // Custom starts from the name that was selected
            if (previous >= 0 && previous < choices.length) {
                customGiven = choices[previous].name.given;
                customMiddle = choices[previous].name.middle;
                customFamily = choices[previous].name.family;
                customBusiness = choices[previous].label;
            }
            (business ? customBusinessField : customGivenField).input.forceActiveFocus();
        } else {
            sheet.forceActiveFocus();
        }
    }
    function pickTier(slug): void { tierSlug = slug; sheet.forceActiveFocus(); }
    function pickKind(kind): void { kindValue = kind; sheet.forceActiveFocus(); }
    function request(): var {
        const parts = chosenParts;
        const name = business
            ? {fn: chosenName}
            : {prefix: parts.prefix, given: parts.given, middle: parts.middle, family: parts.family, suffix: parts.suffix,
               fn: chosenName};
        return {uids: uids, name: name, tier: business || !tierSlug.length ? null : tierSlug, kind: kindValue};
    }
    function submit(): void {
        if (!valid || busy || !store) return;
        store.mergeManual(request());
    }
    function memberRect(index): string {
        const item = membersView.itemAtIndex(index);
        if (!item) return "";
        const spot = item.mapToItem(null, 0, 0);
        return Math.round(spot.x) + "," + Math.round(spot.y) + "," + Math.round(item.width) + "," + Math.round(item.height);
    }
    function buttonRect(name): string {
        const choice = name.indexOf("choice") === 0 ? nameRepeater.itemAt(parseInt(name.slice(6))) : null;
        const item = choice ? choice : name === "merge" ? mergeButton : name === "cancel" ? cancelButton : name === "custom" ? customRadio
                   : name === "none" ? noneTier : name === "business" ? kindToggle : null;
        if (!item) return "";
        const spot = item.mapToItem(null, 0, 0);
        return Math.round(spot.x) + "," + Math.round(spot.y) + "," + Math.round(item.width) + "," + Math.round(item.height);
    }
    function snapshot(): var {
        return {loading: loading, ready: ready, members: members.length, nameIndex: nameIndex, choices: choices.length,
                name: chosenName, tier: tierSlug, kind: kindValue, valid: valid, busy: busy, typing: typing,
                phones: preview.phones.length, emails: preview.emails.length, keeps: preview.nicknames, error: error};
    }

    Keys.onPressed: event => {
        if (typing) return;
        if (event.key >= Qt.Key_0 && event.key <= Qt.Key_9 && !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier))) {
            if (business) { event.accepted = true; return; }
            const number = event.key - Qt.Key_0;
            if (number === 0) pickTier("");
            else if (number <= tiers.length) pickTier(tiers[number - 1].slug);
            event.accepted = true;
        } else if (event.key === Qt.Key_B) { pickKind("business"); event.accepted = true; }
        else if (event.key === Qt.Key_P) { pickKind("person"); event.accepted = true; }
        else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) { submit(); event.accepted = true; }
    }

    component Radio: AbstractButton {
        id: radio
        property bool on: false
        property string caption: ""
        property string detail: ""
        hoverEnabled: true
        implicitHeight: GooseMetrics.px(40)
        Layout.fillWidth: true
        Accessible.name: caption
        Accessible.checkable: true
        Accessible.checked: on
        background: Rectangle {
            radius: GooseMetrics.controlRadius
            color: radio.on ? Qt.rgba(0.851, 0.545, 0.373, 0.12) : radio.hovered ? Qt.rgba(0.933, 0.918, 0.894, 0.05) : "transparent"
            border.width: radio.on || radio.visualFocus ? GooseMetrics.border : 0
            border.color: Qt.rgba(0.851, 0.545, 0.373, radio.on ? 0.55 : 0.35)
        }
        contentItem: RowLayout {
            spacing: GooseMetrics.px(10)
            Rectangle {
                Layout.leftMargin: GooseMetrics.px(10)
                implicitWidth: GooseMetrics.px(18)
                implicitHeight: GooseMetrics.px(18)
                radius: width / 2
                color: "#0E1012"
                border.width: radio.on ? 1.5 : GooseMetrics.border
                border.color: radio.on ? Style.accent : Qt.rgba(0.933, 0.918, 0.894, 0.3)
                Rectangle {
                    anchors.centerIn: parent
                    visible: radio.on
                    width: GooseMetrics.px(8)
                    height: width
                    radius: width / 2
                    color: Style.accent
                }
            }
            Text {
                Layout.fillWidth: true
                text: radio.caption
                color: Style.text
                font.family: Style.font
                font.pixelSize: GooseMetrics.px(15)
                font.weight: radio.on ? Font.Bold : Font.DemiBold
                elide: Text.ElideRight
            }
            Text {
                visible: radio.detail.length > 0
                text: radio.detail
                color: Style.subtle
                font.family: Style.font
                font.pixelSize: GooseMetrics.fontCaption
                Layout.rightMargin: GooseMetrics.px(10)
            }
        }
    }

    ScrollView {
        id: scroll
        anchors { fill: parent; bottomMargin: footer.height }
        clip: true
        contentWidth: availableWidth
        ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
        ColumnLayout {
            width: scroll.availableWidth
            spacing: GooseMetrics.px(12)
            ColumnLayout {
                Layout.fillWidth: true
                Layout.leftMargin: GooseMetrics.px(18)
                Layout.rightMargin: GooseMetrics.px(18)
                Layout.topMargin: GooseMetrics.px(2)
                spacing: GooseMetrics.px(2)
                MonoLabel { text: "Merge" }
                Text {
                    objectName: "mergeTitle"
                    Layout.fillWidth: true
                    text: sheet.loading ? "Opening the contacts…"
                        : sheet.loadError.length ? sheet.loadError
                        : "Merge " + sheet.uids.length + " contacts into " + (sheet.chosenName.length ? sheet.chosenName : "one")
                    color: sheet.loadError.length ? Style.red : Style.text
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.px(22)
                    font.weight: Font.Bold
                    font.letterSpacing: -0.4
                    elide: Text.ElideRight
                }
                Text {
                    Layout.fillWidth: true
                    text: "One contact is kept with everything from the others. You can undo the merge afterwards."
                    color: Style.muted
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.fontSmall
                }
            }
            // ---- the members, side by side
            ListView {
                id: membersView
                objectName: "mergeMembers"
                Layout.fillWidth: true
                Layout.preferredHeight: GooseMetrics.px(188)
                Layout.leftMargin: GooseMetrics.px(18)
                Layout.rightMargin: GooseMetrics.px(18)
                orientation: ListView.Horizontal
                spacing: GooseMetrics.px(10)
                clip: true
                interactive: contentWidth > width
                boundsBehavior: Flickable.StopAtBounds
                model: sheet.members
                delegate: Panel {
                    id: card
                    required property var modelData
                    required property int index
                    width: Math.max(GooseMetrics.px(200), Math.min(GooseMetrics.px(300), (membersView.width - (sheet.members.length - 1) * GooseMetrics.px(10)) / Math.max(1, sheet.members.length)))
                    height: membersView.height
                    ColumnLayout {
                        anchors { fill: parent; margins: GooseMetrics.px(12) }
                        spacing: GooseMetrics.px(4)
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: GooseMetrics.px(10)
                            ContactMark {
                                name: card.modelData.fn
                                photo: card.modelData.photo
                                kind: card.modelData.kind
                                tier: card.modelData.tier
                                tiers: sheet.tiers
                                size: GooseMetrics.px(50)
                            }
                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 0
                                Text {
                                    Layout.fillWidth: true
                                    text: card.modelData.label
                                    color: Style.text
                                    font.family: Style.font
                                    font.pixelSize: GooseMetrics.px(15.5)
                                    font.weight: Font.Bold
                                    font.letterSpacing: -0.2
                                    elide: Text.ElideRight
                                }
                                Text {
                                    Layout.fillWidth: true
                                    text: card.modelData.kind === "business" ? "Business"
                                        : card.modelData.tier.length ? Tier.name(sheet.tiers, card.modelData.tier) : "No tier yet"
                                    color: card.modelData.kind === "business" ? Tier.BUSINESS
                                         : card.modelData.tier.length ? Tier.color(sheet.tiers, card.modelData.tier) : Style.subtle
                                    font.family: Style.font
                                    font.pixelSize: GooseMetrics.px(10.5)
                                    font.weight: Font.Bold
                                    font.letterSpacing: 0.5
                                    font.capitalization: Font.AllUppercase
                                    elide: Text.ElideRight
                                }
                            }
                        }
                        Repeater {
                            model: card.modelData.phones.slice(0, 3)
                            delegate: Text {
                                required property string modelData
                                Layout.fillWidth: true
                                text: modelData
                                color: Style.muted
                                font.family: Style.mono
                                font.pixelSize: GooseMetrics.px(12)
                                elide: Text.ElideRight
                            }
                        }
                        Repeater {
                            model: card.modelData.emails.slice(0, 2)
                            delegate: Text {
                                required property string modelData
                                Layout.fillWidth: true
                                text: modelData
                                color: Style.muted
                                font.family: Style.font
                                font.pixelSize: GooseMetrics.px(12.5)
                                elide: Text.ElideRight
                            }
                        }
                        Text {
                            Layout.fillWidth: true
                            visible: card.modelData.phones.length > 3 || card.modelData.emails.length > 2
                            text: "+ " + (Math.max(0, card.modelData.phones.length - 3) + Math.max(0, card.modelData.emails.length - 2)) + " more"
                            color: Style.subtle
                            font.family: Style.font
                            font.pixelSize: GooseMetrics.fontCaption
                        }
                        Item { Layout.fillHeight: true }
                        Row {
                            spacing: GooseMetrics.px(5)
                            Repeater {
                                model: card.modelData.sources.slice(0, 3)
                                delegate: Rectangle {
                                    required property string modelData
                                    implicitHeight: GooseMetrics.px(20)
                                    implicitWidth: sourceText.implicitWidth + 2 * GooseMetrics.px(7)
                                    radius: height / 2
                                    color: "#171B1D"
                                    border.width: GooseMetrics.border
                                    border.color: Qt.rgba(0.933, 0.918, 0.894, 0.13)
                                    Text {
                                        id: sourceText
                                        anchors.centerIn: parent
                                        text: parent.modelData
                                        color: Style.subtle
                                        font.family: Style.mono
                                        font.pixelSize: GooseMetrics.px(10)
                                        font.weight: Font.DemiBold
                                        font.capitalization: Font.AllUppercase
                                    }
                                }
                            }
                            Text {
                                visible: card.modelData.sources.length === 0
                                text: "Saved here"
                                color: Style.subtle
                                font.family: Style.font
                                font.pixelSize: GooseMetrics.fontCaption
                            }
                        }
                    }
                }
            }
            // ---- the choices
            RowLayout {
                Layout.fillWidth: true
                Layout.leftMargin: GooseMetrics.px(18)
                Layout.rightMargin: GooseMetrics.px(18)
                Layout.alignment: Qt.AlignTop
                spacing: GooseMetrics.px(12)
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.preferredWidth: 1
                    Layout.alignment: Qt.AlignTop
                    spacing: GooseMetrics.px(12)
                    Panel {
                        Layout.fillWidth: true
                        implicitHeight: nameColumn.implicitHeight + 2 * GooseMetrics.px(14)
                        ColumnLayout {
                            id: nameColumn
                            anchors { fill: parent; margins: GooseMetrics.px(14) }
                            spacing: GooseMetrics.px(6)
                            MonoLabel { text: sheet.business ? "Business name to keep" : "Name to keep" }
                            Repeater {
                                id: nameRepeater
                                model: sheet.choices
                                delegate: Radio {
                                    required property var modelData
                                    required property int index
                                    objectName: "nameChoice" + index
                                    on: sheet.nameIndex === index
                                    caption: modelData.label
                                    onClicked: sheet.pickName(index)
                                }
                            }
                            Radio {
                                id: customRadio
                                objectName: "nameCustom"
                                on: sheet.nameIndex < 0
                                caption: "Custom"
                                onClicked: sheet.pickName(-1)
                            }
                            RowLayout {
                                Layout.fillWidth: true
                                visible: sheet.nameIndex < 0 && !sheet.business
                                spacing: GooseMetrics.px(8)
                                FormField {
                                    id: customGivenField
                                    objectName: "customGiven"
                                    Layout.fillWidth: true
                                    Layout.preferredWidth: 1
                                    label: "Given name"
                                    text: sheet.customGiven
                                    onTextEdited: sheet.customGiven = text
                                    input.onAccepted: sheet.submit()
                                }
                                FormField {
                                    id: customMiddleField
                                    objectName: "customMiddle"
                                    Layout.fillWidth: true
                                    Layout.preferredWidth: 1
                                    label: "Middle name"
                                    text: sheet.customMiddle
                                    onTextEdited: sheet.customMiddle = text
                                    input.onAccepted: sheet.submit()
                                }
                                FormField {
                                    id: customFamilyField
                                    objectName: "customFamily"
                                    Layout.fillWidth: true
                                    Layout.preferredWidth: 1
                                    label: "Family name"
                                    text: sheet.customFamily
                                    onTextEdited: sheet.customFamily = text
                                    input.onAccepted: sheet.submit()
                                }
                            }
                            FormField {
                                id: customBusinessField
                                objectName: "customBusiness"
                                Layout.fillWidth: true
                                visible: sheet.nameIndex < 0 && sheet.business
                                label: "Business name"
                                text: sheet.customBusiness
                                onTextEdited: sheet.customBusiness = text
                                input.onAccepted: sheet.submit()
                            }
                            Text {
                                objectName: "mergeFullName"
                                Layout.fillWidth: true
                                visible: sheet.nameIndex < 0 && !sheet.business
                                text: sheet.chosenName.length ? "Full name: " + sheet.chosenName : "Fill in at least a given or family name"
                                color: sheet.chosenName.length ? Style.muted : Style.red
                                font.family: Style.font
                                font.pixelSize: GooseMetrics.fontSmall
                            }
                        }
                    }
                    Panel {
                        Layout.fillWidth: true
                        implicitHeight: kindColumn.implicitHeight + 2 * GooseMetrics.px(14)
                        ColumnLayout {
                            id: kindColumn
                            anchors { fill: parent; margins: GooseMetrics.px(14) }
                            spacing: GooseMetrics.px(8)
                            MonoLabel { text: "Kind" }
                            KindToggle {
                                id: kindToggle
                                objectName: "mergeKind"
                                Layout.alignment: Qt.AlignLeft
                                kind: sheet.kindValue
                                showKey: true
                                onPicked: kind => sheet.pickKind(kind)
                            }
                            Text {
                                Layout.fillWidth: true
                                text: sheet.business ? "A business keeps one name and no tier." : "A person with a tier and a Given Family name."
                                color: Style.subtle
                                font.family: Style.font
                                font.pixelSize: GooseMetrics.fontCaption
                            }
                        }
                    }
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.preferredWidth: 1
                    Layout.alignment: Qt.AlignTop
                    spacing: GooseMetrics.px(12)
                    Panel {
                        objectName: "mergeTierPanel"
                        Layout.fillWidth: true
                        visible: !sheet.business
                        implicitHeight: tierColumn.implicitHeight + 2 * GooseMetrics.px(14)
                        ColumnLayout {
                            id: tierColumn
                            anchors { fill: parent; margins: GooseMetrics.px(14) }
                            spacing: GooseMetrics.px(8)
                            MonoLabel { text: "Tier" }
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: GooseMetrics.px(2)
                                Repeater {
                                    model: sheet.tiers
                                    delegate: AbstractButton {
                                        id: tierPick
                                        required property var modelData
                                        required property int index
                                        readonly property bool on: sheet.tierSlug === modelData.slug
                                        objectName: "mergeTier" + (index + 1)
                                        Layout.fillWidth: true
                                        implicitHeight: GooseMetrics.px(52)
                                        hoverEnabled: true
                                        Accessible.name: modelData.name
                                        onClicked: sheet.pickTier(modelData.slug)
                                        ToolTip.visible: hovered
                                        ToolTip.delay: 400
                                        ToolTip.text: modelData.name + (modelData.description ? ": " + modelData.description : "")
                                        background: Rectangle {
                                            radius: GooseMetrics.px(10)
                                            color: tierPick.on ? Qt.rgba(1, 1, 1, 0.06) : tierPick.hovered ? Qt.rgba(0.933, 0.918, 0.894, 0.05) : "transparent"
                                            border.width: tierPick.on ? 1.5 : tierPick.visualFocus ? 1 : 0
                                            border.color: tierPick.on ? Tier.colorAt(sheet.tiers, tierPick.index) : Style.text
                                        }
                                        contentItem: ColumnLayout {
                                            spacing: GooseMetrics.px(3)
                                            TierRing {
                                                Layout.alignment: Qt.AlignHCenter
                                                Layout.topMargin: GooseMetrics.px(5)
                                                size: GooseMetrics.px(28)
                                                thickness: GooseMetrics.px(4)
                                                segments: sheet.tiers.length
                                                level: Tier.level(sheet.tiers, tierPick.modelData.slug)
                                                color: Tier.colorAt(sheet.tiers, tierPick.index)
                                            }
                                            Text {
                                                Layout.alignment: Qt.AlignHCenter
                                                text: tierPick.index + 1
                                                color: tierPick.on ? Style.text : Style.subtle
                                                font.family: Style.mono
                                                font.pixelSize: GooseMetrics.px(10.5)
                                                font.weight: Font.Bold
                                            }
                                        }
                                    }
                                }
                                AbstractButton {
                                    id: noneTier
                                    objectName: "mergeTierNone"
                                    readonly property bool on: sheet.tierSlug.length === 0
                                    Layout.preferredWidth: GooseMetrics.px(46)
                                    implicitHeight: GooseMetrics.px(52)
                                    hoverEnabled: true
                                    Accessible.name: "No tier"
                                    onClicked: sheet.pickTier("")
                                    background: Rectangle {
                                        radius: GooseMetrics.px(10)
                                        color: noneTier.on ? Qt.rgba(1, 1, 1, 0.06) : noneTier.hovered ? Qt.rgba(0.933, 0.918, 0.894, 0.05) : "transparent"
                                        border.width: noneTier.on ? 1.5 : 0
                                        border.color: Style.subtle
                                    }
                                    contentItem: ColumnLayout {
                                        spacing: GooseMetrics.px(3)
                                        TierRing {
                                            Layout.alignment: Qt.AlignHCenter
                                            Layout.topMargin: GooseMetrics.px(6)
                                            size: GooseMetrics.px(26)
                                            thickness: GooseMetrics.px(2)
                                            dashed: true
                                        }
                                        Text {
                                            Layout.alignment: Qt.AlignHCenter
                                            text: "0"
                                            color: noneTier.on ? Style.text : Style.subtle
                                            font.family: Style.mono
                                            font.pixelSize: GooseMetrics.px(10.5)
                                            font.weight: Font.Bold
                                        }
                                    }
                                }
                            }
                            Text {
                                objectName: "mergeTierName"
                                Layout.fillWidth: true
                                text: sheet.tierText
                                color: sheet.tierSlug.length ? Tier.color(sheet.tiers, sheet.tierSlug) : Style.subtle
                                font.family: Style.font
                                font.pixelSize: GooseMetrics.fontSmall
                                font.weight: Font.DemiBold
                            }
                            Text {
                                objectName: "mergeTierDescription"
                                Layout.fillWidth: true
                                Layout.preferredHeight: Math.ceil(font.pixelSize * 1.3) * 2
                                text: Tier.describe(sheet.tiers, sheet.tierSlug)
                                color: Style.muted
                                font.family: Style.font
                                font.pixelSize: GooseMetrics.fontCaption
                                wrapMode: Text.WordWrap
                                maximumLineCount: 2
                                elide: Text.ElideRight
                            }
                            Text {
                                objectName: "mergeTierPrinciple"
                                Layout.fillWidth: true
                                text: Tier.PRINCIPLE
                                color: Style.subtle
                                font.family: Style.font
                                font.pixelSize: GooseMetrics.fontCaption
                                font.italic: true
                                wrapMode: Text.WordWrap
                            }
                        }
                    }
                    Panel {
                        Layout.fillWidth: true
                        implicitHeight: previewColumn.implicitHeight + 2 * GooseMetrics.px(14)
                        ColumnLayout {
                            id: previewColumn
                            anchors { fill: parent; margins: GooseMetrics.px(14) }
                            spacing: GooseMetrics.px(6)
                            MonoLabel { text: "The merged contact keeps" }
                            Text {
                                objectName: "previewName"
                                Layout.fillWidth: true
                                text: sheet.chosenName.length ? sheet.chosenName : "—"
                                color: Style.text
                                font.family: Style.font
                                font.pixelSize: GooseMetrics.px(18)
                                font.weight: Font.Bold
                                font.letterSpacing: -0.3
                                elide: Text.ElideRight
                            }
                            Text {
                                objectName: "previewPhones"
                                Layout.fillWidth: true
                                visible: sheet.preview.phones.length > 0
                                text: "Phones: " + sheet.preview.phones.join("  ·  ")
                                color: Style.muted
                                font.family: Style.font
                                font.pixelSize: GooseMetrics.fontSmall
                                wrapMode: Text.WordWrap
                            }
                            Text {
                                objectName: "previewEmails"
                                Layout.fillWidth: true
                                visible: sheet.preview.emails.length > 0
                                text: "E-mails: " + sheet.preview.emails.join("  ·  ")
                                color: Style.muted
                                font.family: Style.font
                                font.pixelSize: GooseMetrics.fontSmall
                                wrapMode: Text.WordWrap
                            }
                            Text {
                                objectName: "previewKeeps"
                                Layout.fillWidth: true
                                visible: sheet.preview.nicknames.length > 0
                                text: "Keeps " + sheet.preview.nicknames.map(name => "“" + name + "”").join(", ") + " as nickname"
                                    + (sheet.preview.nicknames.length === 1 ? "" : "s")
                                color: Style.focus
                                font.family: Style.font
                                font.pixelSize: GooseMetrics.fontSmall
                                font.weight: Font.DemiBold
                                wrapMode: Text.WordWrap
                            }
                            Text {
                                Layout.fillWidth: true
                                visible: sheet.preview.notes > 1
                                text: "Notes from " + sheet.preview.notes + " contacts are joined."
                                color: Style.muted
                                font.family: Style.font
                                font.pixelSize: GooseMetrics.fontSmall
                            }
                        }
                    }
                }
            }
            Item { Layout.preferredHeight: GooseMetrics.px(6) }
        }
    }

    Rectangle {
        id: footer
        anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
        height: GooseMetrics.px(64)
        color: Style.background
        Rectangle { width: parent.width; height: GooseMetrics.border; color: Qt.rgba(0.933, 0.918, 0.894, 0.075) }
        RowLayout {
            anchors { fill: parent; leftMargin: GooseMetrics.px(18); rightMargin: GooseMetrics.px(18) }
            spacing: GooseMetrics.px(10)
            Text {
                objectName: "mergeError"
                Layout.fillWidth: true
                text: sheet.error
                color: Style.red
                font.family: Style.font
                font.pixelSize: GooseMetrics.fontSmall
                font.weight: Font.DemiBold
                elide: Text.ElideRight
            }
            ContactButton {
                id: cancelButton
                objectName: "mergeCancel"
                text: "Cancel (Esc)"
                enabled: !sheet.busy
                onClicked: sheet.cancelRequested()
            }
            ContactButton {
                id: mergeButton
                objectName: "mergeConfirm"
                text: sheet.busy ? "Merging…" : "Merge " + sheet.uids.length + " contacts (Enter)"
                iconName: "users"
                primary: true
                enabled: sheet.valid && !sheet.busy
                Accessible.name: "Merge the contacts"
                onClicked: sheet.submit()
            }
        }
    }
}
