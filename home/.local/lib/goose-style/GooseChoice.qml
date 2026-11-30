import QtQuick
import QtQuick.Controls

// One choice out of a few, for a setting a helper applies: a GooseSegmented
// (2-5 short options) that becomes a GooseSelect with `compact` (narrow rows,
// longer labels). `currentId` is the confirmed value and is never assigned
// here, so bind it straight to your state. A pick shows at once and emits
// activated(id); the control follows currentId again as soon as it changes, or
// after settleTime if the change never lands, so a failed change never keeps
// showing. Each form is built the first time it shows.
//     GooseChoice { size: "sm"; compact: narrow; currentId: dock.mode
//                   model: [{id: "smart", label: "Smart hide"}, {id: "always", label: "Always visible"}]
//                   Accessible.name: "Dock visibility"; onActivated: id => dock.request(id) }
Item {
    id: choice

    property var model: []                  // [{id, label, iconName?, enabled?, objectName?}] or strings
    property string currentId               // the confirmed value
    property bool compact: false            // a GooseSelect instead of a GooseSegmented
    property string size: "md"
    property string placeholder: "Choose"   // the select's text while no option matches currentId
    property string emptyText: "Nothing to choose"
    property string objectNamePrefix        // names each segment prefix + id (GooseSegmented)
    property string controlObjectName       // the objectName of the form on screen (checks find it)
    property int settleTime: 4000           // ms a pick shows without a confirming currentId
    signal activated(string id)

    // {id, label} entries, ids as strings.
    readonly property var options: (model || []).map(entry => typeof entry === "string"
        ? {id: entry, label: entry}
        : Object.assign({}, entry, {id: String(entry.id), label: String(entry.label !== undefined ? entry.label : entry.id)}))
    readonly property string shownId: internal.pendingId.length > 0 ? internal.pendingId : currentId
    readonly property bool pending: internal.pendingId.length > 0
    readonly property Item control: compact ? selectLoader.item : segmentedLoader.item   // the form on screen

    // Choose as the user would: show it at once and emit activated (no-op for the shown id).
    function pick(id) {
        id = String(id)
        if (!id.length || id === shownId)
            return
        internal.pendingId = id
        settle.restart()
        activated(id)
    }

    implicitWidth: control ? control.implicitWidth : 0
    implicitHeight: Theme.controlHeight(size)
    onCurrentIdChanged: internal.pendingId = ""
    onCompactChanged: internal.want()
    Component.onCompleted: internal.want()

    QtObject {
        id: internal
        property string pendingId
        property bool segmentedWanted: false
        property bool selectWanted: false
        // Build the form that shows (and keep it), never both up front.
        function want() {
            if (choice.compact)
                selectWanted = true
            else
                segmentedWanted = true
        }
    }
    Timer {
        id: settle
        interval: choice.settleTime
        onTriggered: internal.pendingId = ""
    }

    Loader {
        id: segmentedLoader
        anchors.fill: parent
        visible: !choice.compact
        active: internal.segmentedWanted
        sourceComponent: GooseSegmented {
            objectName: choice.compact ? "" : choice.controlObjectName
            size: choice.size
            model: choice.options
            currentId: choice.shownId
            objectNamePrefix: choice.objectNamePrefix
            Accessible.name: choice.Accessible.name
            onActivated: id => {
                choice.pick(id)
                currentId = Qt.binding(() => choice.shownId)
            }
        }
    }
    Loader {
        id: selectLoader
        anchors.fill: parent
        visible: choice.compact
        active: internal.selectWanted
        sourceComponent: GooseSelect {
            objectName: choice.compact ? choice.controlObjectName : ""
            size: choice.size
            model: choice.options
            textRole: "label"
            valueRole: "id"
            currentIndex: choice.options.findIndex(entry => entry.id === choice.shownId)
            placeholder: choice.options.length > 0 ? choice.placeholder : choice.emptyText
            emptyText: choice.emptyText
            enabled: choice.options.length > 0
            Accessible.name: choice.Accessible.name
            // A new model resets ComboBox's index to 0 while the binding's value may not
            // change (an option added after the current one), so re-apply it.
            onModelChanged: currentIndex = Qt.binding(() => choice.options.findIndex(entry => entry.id === choice.shownId))
            onActivated: index => {
                if (index >= 0 && index < choice.options.length)
                    choice.pick(choice.options[index].id)
                currentIndex = Qt.binding(() => choice.options.findIndex(entry => entry.id === choice.shownId))
            }
        }
    }
}
