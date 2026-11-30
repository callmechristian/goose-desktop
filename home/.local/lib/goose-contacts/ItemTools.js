.pragma library

// Test hooks for the panes' IPC handlers: find items by objectName and report where they are in the window. Plain JS.

function kids(item) {
    var found = [];
    var list = item.children || [];
    for (var at = 0; at < list.length; at++)
        found.push(list[at]);
    if (item.contentItem && found.indexOf(item.contentItem) < 0)
        found.push(item.contentItem);
    if (item.item && found.indexOf(item.item) < 0)
        found.push(item.item);
    return found;
}

// The first item under root whose objectName is name (depth first); null when there is none.
function find(root, name) {
    if (!root)
        return null;
    if (root.objectName === name)
        return root;
    var list = kids(root);
    for (var at = 0; at < list.length; at++) {
        var hit = find(list[at], name);
        if (hit)
            return hit;
    }
    return null;
}

// Every item under root whose objectName starts with prefix, in tree order.
function findAll(root, prefix, found) {
    found = found || [];
    if (!root)
        return found;
    if (root.objectName && String(root.objectName).indexOf(prefix) === 0)
        found.push(root);
    var list = kids(root);
    for (var at = 0; at < list.length; at++)
        findAll(list[at], prefix, found);
    return found;
}

// "x,y,w,h" in the window, "" when the item is missing or not visible.
function rect(item) {
    if (!item || !item.visible)
        return "";
    var spot = item.mapToItem(null, 0, 0);
    return Math.round(spot.x) + "," + Math.round(spot.y) + "," + Math.round(item.width) + "," + Math.round(item.height);
}
