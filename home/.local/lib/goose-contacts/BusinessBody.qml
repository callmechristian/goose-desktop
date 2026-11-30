pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "PersonLogic.js" as Person
import "HoursLogic.js" as Hours

// What the profile of a business knows about the company itself (CONTACTS-HUB.md 12.1): legal name, company numbers (a CUI,
// a KBO number, a VAT number, with a check mark once a registry confirmed them), status and VAT chips, what they do, and the
// opening hours as a week strip. Unknown things are dashed "+ Add" chips that open the matching sheet.
ColumnLayout {
    id: body
    property var contact: null
    property var schema: ({vocab: {}})
    property real nowMs: Date.now()
    property bool compact: false
    signal fieldRequested(string key, string tab)
    spacing: GooseMetrics.px(12)
    objectName: "businessBody"

    readonly property var ids: contact ? Person.listOf(contact.company_id) : []
    readonly property string legalName: contact ? contact.legal_name || "" : ""
    readonly property string status: contact ? contact.company_status || "" : ""
    readonly property string vat: contact ? contact.vat_status || "" : ""
    readonly property string activity: contact ? contact.activity || "" : ""
    readonly property string industry: contact ? contact.industry || "" : ""
    readonly property var week: Hours.weekOf(contact ? contact.opening_hours : null)
    function schemeLabel(entry) {
        const item = Person.entryOf(schema, "company_id_schemes", entry.scheme || "other");
        return item.label || "ID";
    }
    function numberText(entry) {
        if (entry.scheme === "kbo" && /^\d{10}$/.test(entry.value)) return entry.value.slice(0, 4) + "." + entry.value.slice(4, 7) + "." + entry.value.slice(7);
        return entry.value;
    }
    function dump() {
        return {legalName: legalName, ids: ids.map(entry => schemeLabel(entry) + " " + numberText(entry) + (entry.checked ? " checked " + entry.checked : "")),
                status: status, vat: vat, activity: activity, industry: industry, hours: hoursStrip.visible ? hoursStrip.dump() : null};
    }

    component Label: Text {
        color: P.muted
        font.family: Style.mono
        font.pixelSize: GooseMetrics.px(10.5)
        font.weight: Font.DemiBold
        font.letterSpacing: 1
        font.capitalization: Font.AllUppercase
    }
    component Group: ColumnLayout {
        id: group
        property string title: ""
        property string icon: ""
        Layout.fillWidth: true
        spacing: GooseMetrics.px(7)
        RowLayout {
            spacing: GooseMetrics.px(8)
            PIcon { visible: group.icon.length > 0; name: group.icon; size: GooseMetrics.px(13); stroke: 2; color: P.subtle }
            Label { text: group.title }
        }
    }

    Group {
        title: "Legal name"; icon: "building"
        objectName: "bizGroup_legal_name"
        Flow {
            Layout.fillWidth: true
            spacing: GooseMetrics.px(7)
            EmojiChip { visible: body.legalName.length > 0; objectName: "bizLegalName"; iconName: "building"; label: body.legalName; clickable: true
                onClicked: body.fieldRequested("legal_name", "") }
            AddChip { objectName: "add_legal_name"; visible: body.legalName.length === 0; label: "Legal name"; hot: true; onClicked: body.fieldRequested("legal_name", "") }
        }
    }
    Group {
        title: "Company ID"; icon: "briefcase"
        objectName: "bizGroup_company_id"
        Flow {
            Layout.fillWidth: true
            spacing: GooseMetrics.px(7)
            Repeater {
                model: body.ids
                delegate: EmojiChip {
                    required property var modelData
                    required property int index
                    objectName: "bizId_" + index
                    emoji: modelData.country ? Person.flagOf(modelData.country) : ""
                    iconName: modelData.country ? "" : "briefcase"
                    label: body.schemeLabel(modelData) + " " + body.numberText(modelData)
                    sub: modelData.checked ? "checked" : ""
                    tone: modelData.checked ? "ok" : "normal"
                    clickable: true
                    onClicked: body.fieldRequested("company_id", "edit:" + index)
                }
            }
            AddChip { objectName: "add_company_id"; label: body.ids.length ? "Number" : "CUI, KBO or VAT number"; iconOnly: false; hot: body.ids.length === 0
                onClicked: body.fieldRequested("company_id", "add") }
        }
    }
    Group {
        title: "Status"; icon: "circle-check"
        objectName: "bizGroup_status"
        Flow {
            Layout.fillWidth: true
            spacing: GooseMetrics.px(7)
            EmojiChip {
                visible: body.status.length > 0
                objectName: "bizStatus"
                emoji: Person.entryOf(body.schema, "company_status", body.status).emoji || ""
                label: Person.entryOf(body.schema, "company_status", body.status).label || ""
                tone: body.status === "active" ? "ok" : "warn"
                clickable: true
                onClicked: body.fieldRequested("company_status", "")
            }
            EmojiChip {
                visible: body.vat.length > 0
                objectName: "bizVat"
                emoji: Person.entryOf(body.schema, "vat_status", body.vat).emoji || ""
                label: Person.entryOf(body.schema, "vat_status", body.vat).label || ""
                clickable: true
                onClicked: body.fieldRequested("vat_status", "")
            }
            AddChip { objectName: "add_company_status"; visible: body.status.length === 0; label: "Status"; onClicked: body.fieldRequested("company_status", "") }
            AddChip { objectName: "add_vat_status"; visible: body.vat.length === 0; label: "VAT"; onClicked: body.fieldRequested("vat_status", "") }
        }
    }
    Group {
        title: "What they do"; icon: "sparkles"
        objectName: "bizGroup_activity"
        Flow {
            Layout.fillWidth: true
            spacing: GooseMetrics.px(7)
            Text {
                visible: body.activity.length > 0
                objectName: "bizActivity"
                text: body.activity
                color: P.text
                font.family: Style.font
                font.pixelSize: GooseMetrics.px(14.5)
                wrapMode: Text.WordWrap
                width: Math.min(implicitWidth, body.width)
                height: GooseMetrics.px(32)
                verticalAlignment: Text.AlignVCenter
                MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: body.fieldRequested("activity", "") }
            }
            EmojiChip {
                visible: body.industry.length > 0
                objectName: "bizIndustry"
                emoji: Person.entryOf(body.schema, "industries", body.industry).emoji || ""
                label: Person.entryOf(body.schema, "industries", body.industry).label || ""
                clickable: true
                onClicked: body.fieldRequested("industry", "")
            }
            AddChip { objectName: "add_activity"; visible: body.activity.length === 0; label: "What they do"; onClicked: body.fieldRequested("activity", "") }
            AddChip { objectName: "add_industry"; visible: body.industry.length === 0; label: "Industry"; onClicked: body.fieldRequested("industry", "") }
        }
    }
    Group {
        title: "Opening hours"; icon: "clock"
        objectName: "bizGroup_hours"
        HoursStrip {
            id: hoursStrip
            visible: Hours.filled(body.week)
            Layout.fillWidth: true
            week: body.week
            nowMs: body.nowMs
            compact: body.compact
            onClicked: body.fieldRequested("opening_hours", "")
        }
        Flow {
            visible: !Hours.filled(body.week)
            Layout.fillWidth: true
            AddChip { objectName: "add_opening_hours"; label: "Opening hours"; onClicked: body.fieldRequested("opening_hours", "") }
        }
    }
}
