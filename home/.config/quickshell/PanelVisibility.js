// Pure policy: compositor metadata only; no title inspection or process polling.
function client(window) {
    return window && window.lastIpcObject ? window.lastIpcObject : {};
}

function isSteamGame(window) {
    const data = client(window);
    // games.lua tags games `game`; hyprctl lists the dynamic tag as "game*". The class is the fallback.
    const tags = data.tags || [];
    for (let i = 0; i < tags.length; i++)
        if (tags[i] === "game" || tags[i] === "game*")
            return true;
    return /^steam_app_[0-9]+$/.test(data.class || data.initialClass || "");
}

function isFullscreen(window) {
    // Hyprland: 0 = ordinary, 1 = maximized, 2 = fullscreen, 3 = both.
    // fullscreenClient is deliberately not used: the compositor may ignore it.
    return (Number(client(window).fullscreen || 0) & 2) !== 0;
}

function coversScreen(window, geometry, panelHeight) {
    const data = client(window);
    const at = data.at;
    const size = data.size;
    if (!geometry || geometry.width <= 0 || geometry.height <= 0
        // QVariantList values are QML sequences, not JavaScript Array instances.
        || !at || !size || at.length !== 2 || size.length !== 2
        || ![at[0], at[1], size[0], size[1]].every(value => typeof value === "number" && isFinite(value)))
        return false;
    // ShellScreen geometry is already logical and rotation-adjusted. A borderless
    // game can be centered against the old 42px work area (Warframe y = -21).
    const tolerance = Math.max(4, panelHeight);
    return size[0] >= geometry.width - 4 && size[0] <= geometry.width + tolerance
        && size[1] >= geometry.height - tolerance && size[1] <= geometry.height + tolerance
        && Math.abs(at[0] - geometry.x) <= tolerance
        && Math.abs(at[1] - geometry.y) <= tolerance;
}

function foregroundWindow(visible, activeWindow) {
    // Preserve the foreground choice on an unfocused monitor. Global focus on
    // another monitor must not make its still-visible game acquire a panel.
    let foreground = visible.indexOf(activeWindow) !== -1 ? activeWindow : null;
    if (!foreground)
        foreground = visible.find(window => window.activated) || null;
    if (!foreground) {
        let best = Infinity;
        for (const window of visible) {
            const rank = client(window).focusHistoryID;
            if (typeof rank === "number" && rank >= 0 && rank < best) {
                foreground = window;
                best = rank;
            }
        }
    }
    return foreground;
}

// Hyprland writes "0x5626…", Quickshell's own address "5626…".
function sameAddress(window, address) {
    const bare = value => String(value || "").toLowerCase().replace(/^0x/, "");
    return !!window && bare(address) !== "" && bare(client(window).address || window.address) === bare(address);
}

// `released`: the window whose mouse Super+Escape released (mouse-escape.lua), "" for none.
function mode(windows, activeWindow, geometry, panelHeight, smartHide, released) {
    if (smartHide === undefined) smartHide = true;
    const visible = (windows || []).filter(window => {
        const data = client(window);
        return data.mapped !== false && data.hidden !== true;
    });
    if (!visible.length)
        return "normal";

    const foreground = foregroundWindow(visible, activeWindow);
    const games = visible.filter(window => isSteamGame(window)
        && (isFullscreen(window) || coversScreen(window, geometry, panelHeight)));
    // A game whose mouse is released gets the edge reveal of a fullscreen app until it takes the mouse back.
    if (games.length && (!foreground || isSteamGame(foreground)))
        return sameAddress(foreground, released) ? "app-fullscreen" : "game-fullscreen";

    // Focusing a regular app over a borderless game restores normal access.
    // Maximized apps retain a stable reservation, independent of reveal state.
    if (foreground && !isSteamGame(foreground))
        return isFullscreen(foreground) ? "app-fullscreen"
            : smartHide && (Number(client(foreground).fullscreen || 0) & 1) !== 0 ? "app-maximized" : "normal";
    return visible.some(isFullscreen) ? "app-fullscreen"
        : smartHide && visible.some(window => (Number(client(window).fullscreen || 0) & 1) !== 0) ? "app-maximized" : "normal";
}

// The dock overlays maximized apps in smart-hide mode, so reserve no area there
// (fullscreen and hidden modes also reserve nothing). Normal layout reserves the
// island plus the window gap below it; Hyprland's gaps_out (the same gap)
// supplies the space between application windows and the island.
function reservation(mode, windows, activeWindow, islandHeight, gap) {
    if (islandHeight === undefined) islandHeight = 56;
    if (gap === undefined) gap = 14;
    if (mode !== "normal") return 0;
    return islandHeight + gap;
}

function nearPointer(x, y, screenWidth, screenHeight, islandX, islandWidth) {
    return x >= 0 && x < screenWidth && y >= screenHeight - 64 && y < screenHeight
        && x >= islandX - 24 && x <= islandX + islandWidth + 24;
}

// Keep trigger geometry independent of whether the dock window is mapped.
// Each edge pixel belongs to at most one segment, including narrow displays.
// `beads` ({x, width}, optional) is the Messenger beads' strip: a fourth segment, appended after the three
// islands', that lies in the free space between the left and the center island and takes nothing from either.
// It is empty (width 0) while no conversation is active.
function edgeRegions(screenWidth, workspace, main, status, beads) {
    const width = isFinite(screenWidth) ? Math.max(0, screenWidth) : 0;
    const clamp = value => Math.max(0, Math.min(width, isFinite(value) ? value : 0));
    const leftEnd = clamp(workspace.x + workspace.width);
    const centerStart = clamp(Math.max(leftEnd, main.x));
    const centerEnd = clamp(Math.max(centerStart, Math.min(main.x + main.width, status.x)));
    const rightStart = clamp(Math.max(centerEnd, status.x));
    const regions = [
        {name: "left", x: 0, width: leftEnd},
        {name: "center", x: centerStart, width: centerEnd - centerStart},
        {name: "right", x: rightStart, width: width - rightStart}
    ];
    if (beads) {
        const start = Math.max(leftEnd, Math.min(centerStart, clamp(beads.x)));
        const end = Math.max(start, Math.min(centerStart, clamp(beads.x + beads.width)));
        regions.push({name: "beads", x: start, width: end - start});
    }
    return regions;
}

// A nearby pointer paints one cue; it never creates an application input surface.
function proximitySegment(x, y, screenWidth, screenHeight, regions) {
    if (!isFinite(x) || !isFinite(y) || x < 0 || x >= screenWidth
        || y < screenHeight - 64 || y >= screenHeight)
        return "";
    let nearest = "";
    let distance = 25;
    for (const region of regions) {
        if (region.width <= 0) continue;
        const end = region.x + region.width;
        if (x >= region.x && x < end) return region.name;
        const gap = x < region.x ? region.x - x : x - end;
        if (gap < distance) {
            distance = gap;
            nearest = region.name;
        }
    }
    return nearest;
}
