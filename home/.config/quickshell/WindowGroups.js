.pragma library
.import "SteamApps.js" as Steam

function identity(window) {
    const ipc = window.lastIpcObject || {};
    return String((window.wayland && window.wayland.appId) || ipc.initialClass || ipc.class || "").trim();
}

function fallbackName(appId) {
    if (Steam.isSteamApp(appId))
        return Steam.nameFor([], appId);
    // "From_The_Depths.x86_64" names the game, not "X86 64": drop executable suffixes first.
    const part = (Steam.stem(appId) || appId).split(".").pop().replace(/[-_]/g, " ").trim();
    return part ? part[0].toUpperCase() + part.slice(1) : "Window";
}

function build(windows, nameForId) {
    const groups = [];
    windows.forEach((window, index) => {
        if (!window)
            return;
        const appId = identity(window);
        // Unknown applications must not all collapse into one group.
        const key = appId ? "app:" + appId.toLowerCase() : "window:" + (window.address || index);
        let group = groups.find(candidate => candidate.key === key);
        if (!group) {
            group = {key: key, name: appId ? (nameForId(appId) || fallbackName(appId)) : "Window", windows: []};
            groups.push(group);
        }
        group.windows.push(window);
    });
    return groups;
}
