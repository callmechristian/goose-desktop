pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "Tier.js" as Tier
import "ProfileLogic.js" as Profile
import "PersonLogic.js" as Person

// The profile hero (CONTACTS-HUB.md 11.2): the Rings avatar with the tier, the composed name (title, nickname), the job,
// where they live and are from, pronouns and age, a quiet second row of language flags with level dots and the photos, and
// the knowledge sunburst with its legend. Unknown things are dashed ghosts with a "+ Add" that opens the matching picker.
// `compact` is the narrow (phone-width) arrangement.
Rectangle {
    id: hero
    property var contact: null
    property var schema: ({sections: [], fields: [], vocab: {}})
    property var tiers: []
    property bool compact: false
    property real nowMs: Date.now()
    signal fieldRequested(string key, string tab)    // a ghost's "+ Add": the picker of that field
    signal sliceClicked(var slice)
    signal decided(var items)
    signal photoAddRequested()
    signal photoClicked(int index)

    readonly property var profile: contact && contact.profile ? contact.profile : ({})
    readonly property var parts: contact && contact.name_parts ? contact.name_parts : ({})
    readonly property bool business: contact ? contact.kind === "business" : false
    readonly property string tier: contact ? contact.tier || "" : ""
    readonly property int tierIndex: Tier.indexOf(tiers, tier)
    readonly property color tierColor: Tier.color(tiers, tier)
    readonly property var knownKeys: profile.known ? profile.known.keys : []
    readonly property var burst: Person.sunburst(schema, knownKeys)
    readonly property var countries: profile.countries || []
    readonly property var home: countries.find(entry => entry.role === "home") || null
    readonly property var origin: countries.find(entry => entry.role === "origin") || null
    readonly property var languages: profile.languages || []
    readonly property var photos: contact ? Person.listOf(contact.photos) : []
    readonly property int age: contact ? Person.ageOf(contact.birthday, nowMs) : -1
    readonly property string city: {
        if (!contact) return "";
        const first = (contact.addresses || []).find(entry => entry.city && entry.city.length);
        return first ? first.city : "";
    }
    readonly property string nickname: contact && (contact.nicknames || []).length ? contact.nicknames[0] : ""
    readonly property string lastName: {
        if (!contact) return "";
        if (business) return contact.fn || "";
        const words = [parts.given, parts.middle, parts.family].filter(word => word && word.length).join(" ");
        const composed = (words + (parts.suffix ? ", " + parts.suffix : "")).trim();
        return composed.length ? composed : contact.fn || "";
    }
    readonly property string honorific: business ? "" : parts.prefix || ""
    readonly property string jobTitle: contact ? contact.title || "" : ""
    readonly property string jobOrg: contact ? contact.org || "" : ""
    readonly property var countrySuggestions: Profile.suggestionsFor(contact, "country")
    objectName: "profileHero"

    radius: GooseMetrics.px(18)
    color: "#121517"
    border.width: GooseMetrics.border
    border.color: P.lineStrong
    gradient: Gradient {
        GradientStop { position: 0; color: "#14181A" }
        GradientStop { position: 1; color: "#101315" }
    }
    implicitHeight: layout.implicitHeight + 2 * GooseMetrics.px(compact ? 16 : 24)
    clip: true

    // A soft tier-coloured halo behind the avatar.
    Canvas {
        x: -GooseMetrics.px(60); y: -GooseMetrics.px(70)
        width: GooseMetrics.px(420); height: width
        readonly property color ink: hero.tierIndex >= 0 ? hero.tierColor : "#9AADB8"
        onInkChanged: requestPaint()
        onPaint: {
            const ctx = getContext("2d");
            ctx.reset();
            const gradient = ctx.createRadialGradient(width / 2, height / 2, 0, width / 2, height / 2, width / 2);
            gradient.addColorStop(0, Qt.rgba(ink.r, ink.g, ink.b, 0.2));
            gradient.addColorStop(0.66, Qt.rgba(ink.r, ink.g, ink.b, 0));
            ctx.fillStyle = gradient;
            ctx.fillRect(0, 0, width, height);
        }
        Component.onCompleted: requestPaint()
    }

    component Pill: Rectangle {
        id: pill
        property string tag: ""
        property string flag: ""
        property string label: ""
        property string iconName: ""
        property bool strong: true
        implicitHeight: GooseMetrics.px(34)
        implicitWidth: pillRow.implicitWidth + GooseMetrics.px(24)
        radius: height / 2
        color: P.control
        border.width: GooseMetrics.border
        border.color: P.lineStrong
        Row {
            id: pillRow
            anchors.centerIn: parent
            spacing: GooseMetrics.px(7)
            Text {
                visible: pill.tag.length > 0
                anchors.verticalCenter: parent.verticalCenter
                text: pill.tag
                color: P.subtle
                font.family: Style.mono
                font.pixelSize: GooseMetrics.px(9.5)
                font.weight: Font.DemiBold
                font.letterSpacing: 1
                font.capitalization: Font.AllUppercase
            }
            Text {
                visible: pill.flag.length > 0
                anchors.verticalCenter: parent.verticalCenter
                text: pill.flag
                font.family: "Noto Color Emoji"
                font.pixelSize: GooseMetrics.px(18)
            }
            PIcon { visible: pill.iconName.length > 0; anchors.verticalCenter: parent.verticalCenter; name: pill.iconName; size: GooseMetrics.px(15); stroke: 1.9; color: P.muted }
            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: pill.label
                color: P.text
                font.family: Style.font
                font.pixelSize: GooseMetrics.px(14.5)
                font.weight: Font.Bold
            }
        }
    }
    // The ghost of an unknown: dashed, with the "+ Add" call in Ember.
    component GhostPill: Item {
        id: ghost
        property string tag: ""
        property string iconName: ""
        property string label: "Add"
        property bool hot: true
        signal clicked()
        implicitHeight: GooseMetrics.px(34)
        implicitWidth: ghostRow.implicitWidth + GooseMetrics.px(26)
        DashedRect {
            anchors.fill: parent
            radius: height / 2
            fill: ghostArea.containsMouse ? P.accentSoft : "transparent"
        }
        Row {
            id: ghostRow
            anchors.centerIn: parent
            spacing: GooseMetrics.px(7)
            Text {
                visible: ghost.tag.length > 0
                anchors.verticalCenter: parent.verticalCenter
                text: ghost.tag
                color: P.subtle
                font.family: Style.mono
                font.pixelSize: GooseMetrics.px(9.5)
                font.weight: Font.DemiBold
                font.letterSpacing: 1
                font.capitalization: Font.AllUppercase
            }
            PIcon { visible: ghost.iconName.length > 0; anchors.verticalCenter: parent.verticalCenter; name: ghost.iconName; size: GooseMetrics.px(15); stroke: 1.8; color: P.subtle }
            PIcon { anchors.verticalCenter: parent.verticalCenter; name: "plus"; size: GooseMetrics.px(12); stroke: 2.6; color: P.accentText }
            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: ghost.label
                color: P.accentText
                font.family: Style.font
                font.pixelSize: GooseMetrics.px(12.5)
                font.weight: Font.Bold
            }
        }
        MouseArea { id: ghostArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: ghost.clicked() }
    }

    Component {
        id: nameBlock
        Flow {
            spacing: GooseMetrics.px(10)
            Text {
                visible: hero.honorific.length > 0
                text: hero.honorific
                color: P.subtle
                font.family: Style.font
                font.pixelSize: GooseMetrics.px(hero.compact ? 32 : 42)
                font.weight: Font.Light
                font.letterSpacing: -1
            }
            Text {
                objectName: "detailName"
                text: hero.lastName
                color: P.text
                font.family: Style.font
                font.pixelSize: GooseMetrics.px(hero.compact ? 32 : 42)
                font.weight: Font.Bold
                font.letterSpacing: hero.compact ? -0.9 : -1.3
                wrapMode: Text.WordWrap
                width: Math.min(implicitWidth, parent ? parent.width : implicitWidth)
            }
            Text {
                visible: hero.nickname.length > 0
                text: "“" + hero.nickname + "”"
                color: P.accentText
                font.family: Style.font
                font.pixelSize: GooseMetrics.px(17)
                font.weight: Font.DemiBold
                topPadding: GooseMetrics.px(hero.compact ? 12 : 20)
            }
        }
    }

    GridLayout {
        id: layout
        anchors { fill: parent; margins: GooseMetrics.px(hero.compact ? 16 : 24) }
        columns: hero.compact ? 1 : 3
        columnSpacing: GooseMetrics.px(22)
        rowSpacing: GooseMetrics.px(16)

        // ---- avatar and tier (compact: the avatar beside the name)
        RowLayout {
            Layout.alignment: Qt.AlignTop
            Layout.preferredWidth: hero.compact ? -1 : GooseMetrics.px(182)
            Layout.fillWidth: hero.compact
            spacing: GooseMetrics.px(16)
            ColumnLayout {
                spacing: GooseMetrics.px(10)
                ContactMark {
                    Layout.alignment: Qt.AlignHCenter
                    objectName: "detailMark"
                    size: GooseMetrics.px(hero.compact ? 118 : 168)
                    name: hero.contact ? hero.contact.fn : ""
                    photo: hero.contact ? hero.contact.photo || "" : ""
                    kind: hero.business ? "business" : "person"
                    tier: hero.tier
                    tiers: hero.tiers
                    fontScale: 0.3
                    thickness: GooseMetrics.px(hero.compact ? 8 : 10)
                }
                ColumnLayout {
                    visible: !hero.compact
                    Layout.alignment: Qt.AlignHCenter
                    spacing: GooseMetrics.px(2)
                    Text {
                        Layout.alignment: Qt.AlignHCenter
                        text: hero.business ? "Business" : hero.tierIndex >= 0 ? Tier.name(hero.tiers, hero.tier) : "No tier yet"
                        color: hero.business ? Tier.BUSINESS : hero.tierIndex >= 0 ? hero.tierColor : P.subtle
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.px(15)
                        font.weight: Font.Bold
                    }
                    MonoLabel {
                        Layout.alignment: Qt.AlignHCenter
                        visible: !hero.business && hero.tierIndex >= 0
                        text: "Tier " + (hero.tierIndex + 1) + " of " + Tier.segments(hero.tiers)
                    }
                }
            }
            ColumnLayout {
                visible: hero.compact
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                spacing: GooseMetrics.px(6)
                Text {
                    text: hero.business ? "Business" : hero.tierIndex >= 0 ? Tier.name(hero.tiers, hero.tier) : "No tier yet"
                    color: hero.business ? Tier.BUSINESS : hero.tierIndex >= 0 ? hero.tierColor : P.subtle
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.px(16)
                    font.weight: Font.Bold
                }
                MonoLabel { visible: !hero.business && hero.tierIndex >= 0; text: "Tier " + (hero.tierIndex + 1) + " of " + Tier.segments(hero.tiers) }
                Loader { Layout.fillWidth: true; active: hero.compact; sourceComponent: nameBlock }
            }
        }

        // ---- the middle: name, job, places, pronouns and age, the quiet row
        ColumnLayout {
            Layout.fillWidth: true
            Layout.alignment: Qt.AlignTop
            spacing: GooseMetrics.px(11)
            Loader { Layout.fillWidth: true; active: !hero.compact; sourceComponent: nameBlock }
            RowLayout {
                objectName: "heroJob"
                spacing: GooseMetrics.px(8)
                PIcon { name: "briefcase"; size: GooseMetrics.px(16); stroke: 1.8; color: hero.jobTitle.length || hero.jobOrg.length ? P.muted : P.subtle }
                Text {
                    visible: hero.jobTitle.length > 0 || hero.jobOrg.length > 0
                    text: hero.jobTitle.length && hero.jobOrg.length ? "<b><font color='#EEEAE4'>" + hero.jobTitle + "</font></b> · " + hero.jobOrg
                                                                       : "<b><font color='#EEEAE4'>" + (hero.jobTitle || hero.jobOrg) + "</font></b>"
                    textFormat: Text.StyledText
                    color: P.muted
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.px(15)
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                }
                Text {
                    visible: !(hero.jobTitle.length > 0 || hero.jobOrg.length > 0) && !hero.business
                    text: "Work unknown"
                    color: P.subtle
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.px(15)
                }
                GhostPill {
                    visible: !(hero.jobTitle.length > 0 || hero.jobOrg.length > 0) && !hero.business
                    objectName: "add_org"
                    label: "Add"
                    onClicked: hero.fieldRequested("title", "")
                }
                Item { Layout.fillWidth: !(hero.jobTitle.length > 0 || hero.jobOrg.length > 0) }
            }
            Flow {
                Layout.fillWidth: true
                spacing: GooseMetrics.px(7)
                visible: !hero.business
                Pill { visible: hero.home !== null; objectName: "heroHome"; tag: "Lives in"; flag: hero.home ? hero.home.flag : ""; label: hero.city.length ? hero.city : hero.home ? hero.home.name : "" }
                GhostPill { visible: hero.home === null; objectName: "add_country"; tag: "Lives in"; iconName: "globe"; label: "Country"; onClicked: hero.fieldRequested("country", "home") }
                Pill {
                    visible: hero.origin !== null
                    objectName: "heroOrigin"
                    tag: "From"
                    flag: hero.origin ? hero.origin.flag : ""
                    label: hero.contact && hero.contact.birthplace ? hero.contact.birthplace : hero.origin ? hero.origin.name : ""
                }
                GhostPill { visible: hero.origin === null; tag: "From"; iconName: "map-pin"; label: "Country"; onClicked: hero.fieldRequested("country", "origin") }
                Rectangle {
                    visible: hero.contact !== null && (hero.contact.pronouns || "").length > 0
                    objectName: "heroPronouns"
                    implicitHeight: GooseMetrics.px(34)
                    implicitWidth: pronounText.implicitWidth + GooseMetrics.px(26)
                    radius: height / 2
                    color: P.rgba("#9AADB8", 0.12)
                    border.width: GooseMetrics.border
                    border.color: P.rgba("#9AADB8", 0.4)
                    Text { id: pronounText; anchors.centerIn: parent; text: hero.contact ? hero.contact.pronouns || "" : ""; color: "#BBCBD4"; font.family: Style.font; font.pixelSize: GooseMetrics.px(14); font.weight: Font.Bold }
                }
                GhostPill { visible: hero.contact !== null && !(hero.contact.pronouns || "").length; objectName: "add_pronouns"; tag: "Pronouns"; iconName: "user-round"; label: "Add"; onClicked: hero.fieldRequested("pronouns", "") }
                Pill { visible: hero.age >= 0; objectName: "heroAge"; iconName: "cake"; label: hero.age + " Y" }
                GhostPill { visible: hero.age < 0; objectName: "add_birthday"; tag: "Age"; iconName: "cake"; label: "Birthday"; onClicked: hero.fieldRequested("birthday", "") }
            }
            // Suggested countries (from the phone's country code, an address...): accept or dismiss.
            Repeater {
                model: hero.countrySuggestions
                delegate: Rectangle {
                    id: suggestion
                    required property var modelData
                    objectName: "suggestion_" + modelData.id
                    implicitHeight: GooseMetrics.px(36)
                    implicitWidth: suggestionRow.implicitWidth + GooseMetrics.px(20)
                    radius: GooseMetrics.px(12)
                    color: P.rgba("#E9C75F", 0.08)
                    border.width: GooseMetrics.border
                    border.color: P.rgba("#E9C75F", 0.5)
                    Row {
                        id: suggestionRow
                        anchors { left: parent.left; leftMargin: GooseMetrics.px(10); verticalCenter: parent.verticalCenter }
                        spacing: GooseMetrics.px(8)
                        Text { anchors.verticalCenter: parent.verticalCenter; text: "Suggested"; color: P.warning; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9); font.weight: Font.Bold; font.letterSpacing: 1; font.capitalization: Font.AllUppercase }
                        Text { anchors.verticalCenter: parent.verticalCenter; visible: suggestion.modelData.flag.length > 0; text: suggestion.modelData.flag; font.family: "Noto Color Emoji"; font.pixelSize: GooseMetrics.px(18) }
                        Text { anchors.verticalCenter: parent.verticalCenter; text: suggestion.modelData.label; color: P.text; font.family: Style.font; font.pixelSize: GooseMetrics.px(13); font.weight: Font.DemiBold }
                        Text { anchors.verticalCenter: parent.verticalCenter; text: suggestion.modelData.source_label; color: P.subtle; font.family: Style.font; font.pixelSize: GooseMetrics.px(11.5) }
                        Rectangle {
                            objectName: "accept_" + suggestion.modelData.id
                            anchors.verticalCenter: parent.verticalCenter
                            width: acceptRow.implicitWidth + GooseMetrics.px(16); height: GooseMetrics.px(24); radius: GooseMetrics.px(7)
                            color: P.warning
                            Row { id: acceptRow; anchors.centerIn: parent; spacing: GooseMetrics.px(4)
                                PIcon { anchors.verticalCenter: parent.verticalCenter; name: "check"; size: GooseMetrics.px(12); stroke: 2.8; color: "#1a1405" }
                                Text { anchors.verticalCenter: parent.verticalCenter; text: "Accept"; color: "#1a1405"; font.family: Style.font; font.pixelSize: GooseMetrics.px(11.5); font.weight: Font.Bold } }
                            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: hero.decided([{id: suggestion.modelData.id, accept: true}]) }
                        }
                        Rectangle {
                            objectName: "dismiss_" + suggestion.modelData.id
                            anchors.verticalCenter: parent.verticalCenter
                            width: GooseMetrics.px(24); height: width; radius: GooseMetrics.px(7); color: P.control
                            PIcon { anchors.centerIn: parent; name: "x"; size: GooseMetrics.px(12); stroke: 2.4; color: P.subtle }
                            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: hero.decided([{id: suggestion.modelData.id, dismiss: true}]) }
                        }
                    }
                }
            }
            // The quiet second row: language flags with level dots, then the photos.
            Flow {
                Layout.fillWidth: true
                Layout.topMargin: GooseMetrics.px(2)
                spacing: GooseMetrics.px(14)
                visible: !hero.business
                Row {
                    spacing: GooseMetrics.px(10)
                    objectName: "heroLanguages"
                    Repeater {
                        model: hero.languages
                        delegate: Item {
                            id: lang
                            required property var modelData
                            readonly property string flag: Person.langFlag(modelData.code)
                            implicitWidth: langRow.implicitWidth
                            implicitHeight: langRow.implicitHeight
                            width: implicitWidth
                            height: implicitHeight
                            ToolTip.visible: langArea.containsMouse
                            ToolTip.text: modelData.name + (modelData.level ? " · " + modelData.level : "")
                            MouseArea { id: langArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: hero.fieldRequested("languages", "") }
                            Row {
                            id: langRow
                            spacing: GooseMetrics.px(4)
                            Text { anchors.verticalCenter: parent.verticalCenter; visible: lang.flag.length > 0; text: lang.flag; font.family: "Noto Color Emoji"; font.pixelSize: GooseMetrics.px(17) }
                            Text { anchors.verticalCenter: parent.verticalCenter; visible: lang.flag.length === 0; text: lang.modelData.code.toUpperCase(); color: P.muted; font.family: Style.mono; font.pixelSize: GooseMetrics.px(11); font.weight: Font.Bold }
                            Row {
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: GooseMetrics.px(2)
                                visible: Profile.levelDots(lang.modelData.level) > 0
                                Repeater {
                                    model: 3
                                    delegate: Rectangle {
                                        required property int index
                                        width: GooseMetrics.px(4); height: width; radius: width / 2
                                        color: index < Profile.levelDots(lang.modelData.level) ? P.accent : P.rgba("#EEEAE4", 0.18)
                                    }
                                }
                            }
                            }
                        }
                    }
                    GhostPill { visible: hero.languages.length === 0; objectName: "add_languages"; tag: "Languages"; iconName: "languages"; label: "Add"; onClicked: hero.fieldRequested("languages", "") }
                }
                Row {
                    spacing: GooseMetrics.px(6)
                    objectName: "heroPhotos"
                    MonoLabel { anchors.verticalCenter: parent.verticalCenter; text: "Photos" }
                    Repeater {
                        model: hero.photos
                        delegate: Rectangle {
                            id: thumb
                            required property var modelData
                            required property int index
                            width: GooseMetrics.px(36); height: width; radius: GooseMetrics.px(10)
                            color: P.control
                            border.width: GooseMetrics.border
                            border.color: P.lineStrong
                            clip: true
                            Image {
                                anchors.fill: parent
                                source: thumb.modelData ? "file://" + thumb.modelData : ""
                                fillMode: Image.PreserveAspectCrop
                                asynchronous: true
                                sourceSize.width: GooseMetrics.px(72)
                                sourceSize.height: GooseMetrics.px(72)
                            }
                        }
                    }
                    Item {
                        width: GooseMetrics.px(36); height: width
                        objectName: "add_photos"
                        DashedRect { anchors.fill: parent; radius: GooseMetrics.px(10) }
                        PIcon { anchors.centerIn: parent; name: hero.photos.length ? "plus" : "camera"; size: GooseMetrics.px(15); stroke: 2; color: P.accentText }
                        MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: hero.photoAddRequested() }
                    }
                }
            }
        }

        // ---- the sunburst and its legend
        ColumnLayout {
            Layout.alignment: hero.compact ? Qt.AlignLeft : Qt.AlignTop | Qt.AlignHCenter
            Layout.fillWidth: hero.compact
            Layout.preferredWidth: hero.compact ? -1 : GooseMetrics.px(250)
            visible: !hero.business && hero.burst.length > 0
            spacing: GooseMetrics.px(10)
            RowLayout {
                spacing: GooseMetrics.px(12)
                Layout.fillWidth: true
                Sunburst {
                    objectName: "sunburst"
                    Layout.alignment: Qt.AlignTop | Qt.AlignHCenter
                    size: GooseMetrics.px(hero.compact ? 150 : 238)
                    sections: hero.burst
                    known: hero.profile.known ? hero.profile.known.n : 0
                    total: hero.profile.known ? hero.profile.known.m : 0
                    onSliceClicked: slice => hero.sliceClicked(slice)
                }
                GridLayout {
                    visible: hero.compact
                    Layout.fillWidth: true
                    columns: 2
                    columnSpacing: GooseMetrics.px(8)
                    rowSpacing: GooseMetrics.px(7)
                    Repeater {
                        model: hero.compact ? hero.burst : []
                        delegate: Row {
                            required property var modelData
                            spacing: GooseMetrics.px(5)
                            Rectangle { anchors.verticalCenter: parent.verticalCenter; width: GooseMetrics.px(7); height: width; radius: GooseMetrics.px(2); color: modelData.color; opacity: modelData.n ? 1 : 0.3 }
                            Text { anchors.verticalCenter: parent.verticalCenter; text: modelData.short; color: P.muted; font.family: Style.mono; font.pixelSize: GooseMetrics.px(10); font.weight: Font.DemiBold }
                            Text { anchors.verticalCenter: parent.verticalCenter; text: modelData.n + "/" + modelData.m; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(10) }
                        }
                    }
                }
            }
            GridLayout {
                visible: !hero.compact
                Layout.fillWidth: true
                columns: 3
                columnSpacing: GooseMetrics.px(4)
                rowSpacing: GooseMetrics.px(6)
                objectName: "sunburstLegend"
                Repeater {
                    model: !hero.compact ? hero.burst : []
                    delegate: Row {
                        required property var modelData
                        Layout.alignment: Qt.AlignHCenter
                        spacing: GooseMetrics.px(5)
                        Rectangle { anchors.verticalCenter: parent.verticalCenter; width: GooseMetrics.px(7); height: width; radius: GooseMetrics.px(2); color: modelData.color; opacity: modelData.n ? 1 : 0.3 }
                        Text { anchors.verticalCenter: parent.verticalCenter; text: modelData.short; color: P.muted; font.family: Style.mono; font.pixelSize: GooseMetrics.px(10); font.weight: Font.DemiBold }
                        Text { anchors.verticalCenter: parent.verticalCenter; text: modelData.n + "/" + modelData.m; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(10) }
                    }
                }
            }
        }
    }
}
