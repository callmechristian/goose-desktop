import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import "style"

// Settings > Desktop > Backgrounds: the wallpaper each workspace shows, read from
// the wallpaper's config (Settings only reads it; the Backgrounds picker changes
// it). Workspace 1 is always listed, then every workspace with its own wallpaper,
// each Flow group (named by its workspaces, as the picker names it) and the
// default the rest share. A row opens the picker on that target; Wallpaper motion
// opens its Motion page, and All backgrounds opens it on the workspace you are on.
//     BackgroundsGroup { onOpen: args => win.request(["backgrounds"].concat(args)) }
GooseRowGroup {
    id: group

    property bool testing: false
    // GOOSE_BACKGROUND_CONFIG points a check or a screenshot at a scratch config.
    readonly property string configPath: Quickshell.env("GOOSE_BACKGROUND_CONFIG")
        || (testing ? "" : (Quickshell.env("XDG_CONFIG_HOME") || (Quickshell.env("HOME") || "/home/xhr1s") + "/.config")
                           + "/xhr1s-backgrounds/config.json")
    property var config: null
    // The picker's target as backend arguments: ["workspace", "1"], ["default"], ["flow", ID],
    // ["motion"] or [].
    signal open(var args)

    readonly property var presetNames: ({"plasma": "Plasma", "character-rain": "Character rain", "ember-drift": "Ember drift",
                                         "starfield": "Starfield", "flow-field": "Flow field"})
    readonly property var modelNames: ({"torus": "Torus", "sphere": "Sphere", "cube": "Cube", "goose": "GoOSe"})
    // The picker's Motion choices (PickerModel.js MODES, `short`).
    readonly property var modeNames: ({"visible": "Pauses when covered", "empty": "Empty desktop only",
                                       "off": "Never"})

    // "Ember drift · Animated scene", as the picker words it.
    function describe(wall) {
        if (!wall || typeof wall !== "object")
            return ""
        const animation = wall.animation || {}
        const poster = String(wall.poster || "").split("/").pop()
        if (animation.kind === "ascii-preset")
            return (presetNames[animation.id] || wall.name) + " · Animated scene"
        if (animation.kind === "ascii-3d")
            return (animation.model && modelNames[animation.model.id] || wall.name) + " · 3D object"
        if (animation.kind === "ascii-file")
            return wall.name + " · ASCII loop"
        if (animation.kind === "gif")
            return wall.name + " · GIF"
        if (poster === "goose-ember.svg" || poster === "dark-aurora.svg" || wall.name === "GoOSe Ember" || wall.name === "Aurora")
            return (poster === "dark-aurora.svg" || wall.name === "Aurora" ? "Aurora" : "GoOSe Ember") + " · Still"
        return wall.name + " · Image"
    }
    function words(list) {
        return list.length < 2 ? list.join("") : list.slice(0, -1).join(", ") + " and " + list[list.length - 1]
    }
    readonly property bool known: !!config && !!config.default && !!config.workspaces && !!config.flows
    readonly property var entries: {
        const c = config
        if (!known)
            return []
        const flowOf = id => Object.keys(c.flows).find(name => c.flows[name].workspace_ids.indexOf(id) >= 0) || ""
        const out = []
        const ids = Object.keys(c.workspaces).map(Number).filter(id => Number.isInteger(id) && id >= 1 && id <= 999)
        if (ids.indexOf(1) < 0)
            ids.push(1)
        ids.sort((a, b) => a - b)
        for (const id of ids) {
            const flow = flowOf(id)
            const wall = flow ? c.flows[flow].wallpaper : c.workspaces[String(id)] || c.default
            out.push({key: "workspace:" + id, icon: "layers", title: "Workspace " + id,
                      subtitle: describe(wall) + (flow ? " · in " + flow : c.workspaces[String(id)] ? "" : " · the default"),
                      args: ["workspace", String(id)]})
        }
        for (const name of Object.keys(c.flows).sort()) {
            const members = c.flows[name].workspace_ids.slice()
            out.push({key: "flow:" + name, icon: "link", title: "Workspaces " + words(members.map(String)),
                      subtitle: describe(c.flows[name].wallpaper).split(" · ")[0] + " · " + name,
                      args: ["flow", name]})
        }
        out.push({key: "default", icon: "layers", title: "Other workspaces", subtitle: describe(c.default),
                  args: ["default"]})
        return out
    }
    // "Pauses when covered · workspace 3 paused"
    readonly property string motionText: {
        if (!known)
            return ""
        const paused = (Array.isArray(config.paused_workspaces) ? config.paused_workspaces : [])
            .filter(id => Number.isInteger(id)).sort((a, b) => a - b)
        return (modeNames[config.mode] || modeNames.visible)
            + (paused.length ? " · " + (paused.length === 1 ? "workspace " : "workspaces ") + words(paused.map(String)) + " paused" : "")
    }

    title: "Backgrounds"
    description: "Each workspace can have its own wallpaper; the rest share one."

    property FileView file: FileView {
        path: group.configPath
        watchChanges: group.configPath.length > 0
        printErrors: false
        onFileChanged: reload()
        onLoaded: {
            try {
                group.config = JSON.parse(text())
            } catch (error) {
                group.config = null
            }
        }
        onLoadFailed: group.config = null
    }

    Repeater {
        model: group.entries
        delegate: GooseRow {
            required property var modelData
            objectName: "background-" + modelData.key
            iconName: modelData.icon
            title: modelData.title
            subtitle: modelData.subtitle
            subtitleLines: 1
            clickable: true
            external: true
            Accessible.description: modelData.subtitle + ". Opens Backgrounds."
            onClicked: group.open(modelData.args)
        }
    }
    // When animated wallpapers move: the picker's Motion page.
    GooseRow {
        objectName: "background-motion"
        visible: group.known
        iconName: "circle-play"
        title: "Wallpaper motion"
        subtitle: group.motionText
        subtitleLines: 1
        clickable: true
        external: true
        Accessible.description: group.motionText + ". Opens Backgrounds."
        onClicked: group.open(["motion"])
    }
    // Opens the picker on the workspace you are on: every workspace, the groups and Motion are there.
    GooseRow {
        objectName: "action-Backgrounds"
        iconName: "image"
        title: group.known ? "All backgrounds" : "Choose a wallpaper"
        subtitle: group.known ? "Every workspace, flow groups and motion"
                              : "A picture or an animated scene for each workspace"
        subtitleLines: 1
        clickable: true
        external: true
        onClicked: group.open([])
    }
}
