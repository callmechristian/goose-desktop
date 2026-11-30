.pragma library

// App-local icons of the person database (CONTACTS-HUB.md 11.2): the extra outline icons the pinned Lucide subset lacks
// (baby, paw, gift, rings, cake...) and the brand glyphs of messengers and social networks. Simple monochrome marks on the
// same 24 grid as the shared kit; the shared kit in goose-style stays unchanged. PIcon.qml draws these and falls back
// to GooseIcon for every other name. Plain JS.

var extra = {
    "languages": "<path d=\"m5 8 6 6\"/><path d=\"m4 14 6-6 2-3\"/><path d=\"M2 5h12\"/><path d=\"M7 2h1\"/><path d=\"m22 22-5-10-5 10\"/><path d=\"M14 18h6\"/>",
    "building": "<path d=\"M6 22V4a2 2 0 0 1 2-2h8a2 2 0 0 1 2 2v18Z\"/><path d=\"M6 12H4a2 2 0 0 0-2 2v6a2 2 0 0 0 2 2h2\"/><path d=\"M18 9h2a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2h-2\"/><path d=\"M10 6h4M10 10h4M10 14h4M10 18h4\"/>",
    "briefcase": "<path d=\"M16 20V4a2 2 0 0 0-2-2h-4a2 2 0 0 0-2 2v16\"/><rect width=\"20\" height=\"14\" x=\"2\" y=\"6\" rx=\"2\"/>",
    "house": "<path d=\"M15 21v-8a1 1 0 0 0-1-1h-4a1 1 0 0 0-1 1v8\"/><path d=\"M3 10a2 2 0 0 1 .709-1.528l7-5.999a2 2 0 0 1 2.582 0l7 5.999A2 2 0 0 1 21 10v9a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z\"/>",
    "gift": "<rect x=\"3\" y=\"8\" width=\"18\" height=\"4\" rx=\"1\"/><path d=\"M12 8v13\"/><path d=\"M19 12v7a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2v-7\"/><path d=\"M7.5 8a2.5 2.5 0 0 1 0-5C11 3 12 8 12 8s1-5 4.5-5a2.5 2.5 0 0 1 0 5\"/>",
    "cake": "<path d=\"M20 21v-8a2 2 0 0 0-2-2H6a2 2 0 0 0-2 2v8\"/><path d=\"M4 16s.5-1 2-1 2.5 2 4 2 2.5-2 4-2 2.5 2 4 2 2-1 2-1\"/><path d=\"M2 21h20\"/><path d=\"M7 8v3M12 8v3M17 8v3\"/><path d=\"M7 4h.01M12 4h.01M17 4h.01\"/>",
    "graduation-cap": "<path d=\"M21.42 10.922a1 1 0 0 0-.019-1.838L12.83 5.18a2 2 0 0 0-1.66 0L2.6 9.08a1 1 0 0 0 0 1.832l8.57 3.908a2 2 0 0 0 1.66 0z\"/><path d=\"M22 10v6\"/><path d=\"M6 12.5V16a6 3 0 0 0 12 0v-3.5\"/>",
    "map-pin": "<path d=\"M20 10c0 6-8 12-8 12S4 16 4 10a8 8 0 0 1 16 0Z\"/><circle cx=\"12\" cy=\"10\" r=\"3\"/>",
    "arrow-left-right": "<path d=\"M8 3 4 7l4 4\"/><path d=\"M4 7h16\"/><path d=\"m16 21 4-4-4-4\"/><path d=\"M20 17H4\"/>",
    "rings": "<circle cx=\"8.5\" cy=\"14.5\" r=\"5.5\"/><circle cx=\"15.5\" cy=\"14.5\" r=\"5.5\"/><path d=\"M7 5.2 8.2 3h3.6M12.5 3h3.3l1.2 2.2\"/>",
    "baby": "<path d=\"M9 12h.01\"/><path d=\"M15 12h.01\"/><path d=\"M10 16c.5.3 1.2.5 2 .5s1.5-.2 2-.5\"/><path d=\"M19 6.3a9 9 0 0 1 1.8 3.9 2 2 0 0 1 0 3.6 9 9 0 0 1-17.6 0 2 2 0 0 1 0-3.6A9 9 0 0 1 12 3c2 0 3.5 1.1 3.5 2.5s-.9 2.5-2 2.5c-.8 0-1.5-.4-1.5-1\"/>",
    "paw": "<circle cx=\"11\" cy=\"4\" r=\"2\"/><circle cx=\"18\" cy=\"8\" r=\"2\"/><circle cx=\"20\" cy=\"16\" r=\"2\"/><path d=\"M9 10a5 5 0 0 1 5 5v3.5a3.5 3.5 0 0 1-6.84 1.045Q6.52 17.48 4.46 16.84A3.5 3.5 0 0 1 5.5 10Z\"/>",
    "utensils": "<path d=\"M3 2v7c0 1.1.9 2 2 2h4a2 2 0 0 0 2-2V2\"/><path d=\"M7 2v20\"/><path d=\"M21 15V2a5 5 0 0 0-5 5v6c0 1.1.9 2 2 2h3Zm0 0v7\"/>",
    "package": "<path d=\"M11 21.73a2 2 0 0 0 2 0l7-4A2 2 0 0 0 21 16V8a2 2 0 0 0-1-1.73l-7-4a2 2 0 0 0-2 0l-7 4A2 2 0 0 0 3 8v8a2 2 0 0 0 1 1.73z\"/><path d=\"M12 22V12\"/><path d=\"m3.3 7 8.7 5 8.7-5\"/>",
    "euro": "<path d=\"M4 10h12\"/><path d=\"M4 14h9\"/><path d=\"M19 6a7.7 7.7 0 0 0-5.2-2A7.9 7.9 0 0 0 6 12c0 4.4 3.5 8 7.8 8 2 0 3.8-.8 5.2-2\"/>",
    "trending-up": "<path d=\"M16 7h6v6\"/><path d=\"m22 7-8.5 8.5-5-5L2 17\"/>",
    "trending-down": "<path d=\"M16 17h6v-6\"/><path d=\"m22 17-8.5-8.5-5 5L2 7\"/>",
    "user-plus": "<path d=\"M2 21a8 8 0 0 1 13.292-6\"/><circle cx=\"10\" cy=\"8\" r=\"5\"/><path d=\"M19 16v6\"/><path d=\"M22 19h-6\"/>",
    "handshake": "<path d=\"m11 17 2 2a1 1 0 1 0 3-3\"/><path d=\"m14 14 2.5 2.5a1 1 0 1 0 3-3l-3.9-3.9a3 3 0 0 0-4.2 0l-.9.9a1 1 0 0 1-1.4 0L7 8.5\"/><path d=\"M2 8.5 6 5l4 3.5M22 8.5 18 5\"/><path d=\"m5 12 3.5 3.5\"/>",
    "calendar-heart": "<path d=\"M3 10h18V6a2 2 0 0 0-2-2H5a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2h7\"/><path d=\"M8 2v4M16 2v4\"/><path d=\"M21.29 14.7a2.43 2.43 0 0 0-2.65-.5c-.79.33-1.2 1-1.64 1.8-.44-.8-.85-1.47-1.64-1.8a2.43 2.43 0 0 0-2.65.5c-1 1-1.1 2.6.2 4.1L17 22l4-3.3c1.3-1.5 1.2-3.1.29-4z\"/>",
    "mountain": "<path d=\"m8 3 4 8 5-5 5 15H2L8 3z\"/>",
    "heart-crack": "<path d=\"M19 14c1.49-1.46 3-3.21 3-5.5A5.5 5.5 0 0 0 16.5 3c-1.76 0-3 .5-4.5 2-1.5-1.5-2.74-2-4.5-2A5.5 5.5 0 0 0 2 8.5c0 2.3 1.5 4.05 3 5.5l7 7Z\"/><path d=\"m12 13-1-1 2-2-3-3 2-2\"/>",
    "heart-pulse": "<path d=\"M19 14c1.49-1.46 3-3.21 3-5.5A5.5 5.5 0 0 0 16.5 3c-1.76 0-3 .5-4.5 2-1.5-1.5-2.74-2-4.5-2A5.5 5.5 0 0 0 2 8.5c0 2.3 1.5 4.05 3 5.5l7 7Z\"/><path d=\"M3.22 12H9.5l.5-1 2 4.5 2-7 1.5 3.5h5.27\"/>",
    "message-circle-off": "<path d=\"M20.5 14.9A9 9 0 0 0 9.1 3.5\"/><path d=\"m2 2 20 20\"/><path d=\"M5.6 5.6C3 8.3 2.2 12.5 4 16l-2 6 6-2c3.4 1.8 7.6 1.1 10.3-1.7\"/>",
    "ban": "<circle cx=\"12\" cy=\"12\" r=\"10\"/><path d=\"m4.9 4.9 14.2 14.2\"/>",
    "calendar-check": "<path d=\"M8 2v4M16 2v4\"/><rect width=\"18\" height=\"18\" x=\"3\" y=\"4\" rx=\"2\"/><path d=\"M3 10h18\"/><path d=\"m9 16 2 2 4-4\"/>",
    "grip-dots": "<circle cx=\"9\" cy=\"6\" r=\"1.1\"/><circle cx=\"15\" cy=\"6\" r=\"1.1\"/><circle cx=\"9\" cy=\"12\" r=\"1.1\"/><circle cx=\"15\" cy=\"12\" r=\"1.1\"/><circle cx=\"9\" cy=\"18\" r=\"1.1\"/><circle cx=\"15\" cy=\"18\" r=\"1.1\"/>"
};

var brand = {
    "whatsapp": "<path d=\"M3.5 20.5l1.3-4.2A8.6 8.6 0 1 1 8 19.3z\"/><path d=\"M9.2 8.4c-.4.8-.1 2.2 1.2 3.7s2.8 2.4 3.9 2.4c.7 0 1.4-.6 1.5-1.3l-1.9-.9-.7.7c-.8-.3-1.8-1.2-2.2-2l.7-.7-.9-1.9c-.4 0-.9.1-1.6 0z\" fill=\"currentColor\" stroke=\"none\"/>",
    "telegram": "<path d=\"M21.2 3.6 2.9 10.7c-.8.3-.8 1.3 0 1.6l4.6 1.5 1.8 5.6c.2.7 1.1.9 1.6.4l2.5-2.3 4.7 3.4c.6.4 1.4.1 1.6-.6L22.8 5c.2-.9-.7-1.7-1.6-1.4z\"/><path d=\"m7.6 13.9 10.5-6.6-7.9 7.8-.3 4.1\"/>",
    "signal": "<circle cx=\"12\" cy=\"12\" r=\"9.6\" stroke-dasharray=\"2.3 2.7\"/><path d=\"M12 6.8a5.2 5.2 0 0 0-4.5 7.8l-.7 2.6 2.7-.7A5.2 5.2 0 1 0 12 6.8z\"/>",
    "imessage": "<path d=\"M12 4C7 4 3 7.3 3 11.4c0 2.3 1.3 4.3 3.3 5.7-.1 1.2-.6 2.2-1.4 3 1.7-.1 3.1-.8 4.1-1.6.9.2 1.9.4 3 .4 5 0 9-3.3 9-7.5S17 4 12 4z\"/>",
    "discord": "<path d=\"M7.6 6.4c1.4-.8 2.9-1.2 4.4-1.2s3 .4 4.4 1.2c1.7 2.6 2.6 5.3 2.8 8.5-1.3 1-2.6 1.5-4 1.9l-.9-1.5M7.6 6.4C5.9 9 5 11.7 4.8 14.9c1.3 1 2.6 1.5 4 1.9l.9-1.5\"/><path d=\"M8.6 15.9c2.2.7 4.8.7 6.8 0\"/><circle cx=\"9.3\" cy=\"11.4\" r=\"1.25\" fill=\"currentColor\" stroke=\"none\"/><circle cx=\"14.7\" cy=\"11.4\" r=\"1.25\" fill=\"currentColor\" stroke=\"none\"/>",
    "slack": "<path d=\"M9.6 3.5 8 20.5M16 3.5l-1.6 17M4 9h16.5M3.5 15H20\"/>",
    "teams": "<rect x=\"2.8\" y=\"5.2\" width=\"13\" height=\"13.6\" rx=\"3\"/><path d=\"M6.6 9.6h5.4M9.3 9.6V16\"/><circle cx=\"18\" cy=\"8\" r=\"2.2\"/><path d=\"M17 12.4h3.5a1.5 1.5 0 0 1 1.5 1.5v2.6a3.2 3.2 0 0 1-4.6 2.5\"/>",
    "linkedin": "<rect x=\"3\" y=\"3\" width=\"18\" height=\"18\" rx=\"3.5\"/><path d=\"M8 10.4v6.2M12 16.6v-6.2M12 13c0-1.7 1-2.7 2.4-2.7s2.1 1 2.1 2.7v3.6\"/><circle cx=\"8\" cy=\"7.6\" r=\".9\" fill=\"currentColor\" stroke=\"none\"/>",
    "instagram": "<rect x=\"3\" y=\"3\" width=\"18\" height=\"18\" rx=\"5.5\"/><circle cx=\"12\" cy=\"12\" r=\"4.2\"/><circle cx=\"17.2\" cy=\"6.8\" r=\".9\" fill=\"currentColor\" stroke=\"none\"/>",
    "facebook": "<path d=\"M14 21v-8h2.8l.5-3.3H14V7.8c0-1 .5-1.8 1.9-1.8h1.5V3.2S16.1 3 15 3c-2.6 0-4.2 1.5-4.2 4.2v2.5H8V13h2.8v8\"/>",
    "brand-x": "<path d=\"M4 3.5h4.3l11.7 17h-4.3z\"/><path d=\"M19.5 3.5 13.2 10.8M4.5 20.5l6.4-7.3\"/>",
    "tiktok": "<path d=\"M14.5 3v11.2a3.7 3.7 0 1 1-3.7-3.7\"/><path d=\"M14.5 3c.3 2.7 2 4.5 4.7 4.7\"/>",
    "youtube": "<rect x=\"2.5\" y=\"5.5\" width=\"19\" height=\"13\" rx=\"4\"/><path d=\"M10 9.2v5.6l5-2.8z\" fill=\"currentColor\" stroke=\"none\"/>",
    "github": "<path d=\"M15 22v-4a4.8 4.8 0 0 0-1-3.5c3 0 6-2 6-5.5.08-1.25-.27-2.48-1-3.5.28-1.15.28-2.35 0-3.5 0 0-1 0-3 1.5-2.64-.5-5.36-.5-8 0C6 2 5 2 5 2c-.3 1.15-.3 2.35 0 3.5A5.403 5.403 0 0 0 4 9c0 3.5 3 5.5 6 5.5-.39.49-.68 1.05-.85 1.65S8.93 17.38 9 18v4\"/><path d=\"M9 18c-4.51 2-5-2-7-2\"/>",
    "strava": "<path d=\"M9.5 3 4 14h3.8l1.7-3.4 1.7 3.4H15z\"/><path d=\"m15 14-2 4-2-4M17.6 21l-2.6-5\"/>"
};

// Brand marks that are drawn with fills (the dots and small solids), as opposed to the outline of the rest.
var BRAND_LABEL = {"whatsapp": "WhatsApp", "telegram": "Telegram", "signal": "Signal", "imessage": "iMessage", "discord": "Discord", "slack": "Slack", "teams": "Teams", "linkedin": "LinkedIn", "instagram": "Instagram", "facebook": "Facebook", "x": "X", "tiktok": "TikTok", "youtube": "YouTube", "github": "GitHub", "strava": "Strava", "website": "Website", "mail": "E-mail", "phone": "Phone"};

var cache = {};

function has(name) {
    return Object.prototype.hasOwnProperty.call(extra, name) || Object.prototype.hasOwnProperty.call(brand, name);
}

// The data: URL of an icon in one ink and stroke width (24-unit space; 1.75 is the kit's stroke for new UI).
function source(name, color, stroke) {
    var ink = String(color || "#EEEAE4");
    var width = Number(stroke);
    width = isFinite(width) && width > 0 ? width : 1.75;
    var key = name + ":" + ink + ":" + width;
    if (!Object.prototype.hasOwnProperty.call(cache, key)) {
        var inner = Object.prototype.hasOwnProperty.call(extra, name) ? extra[name] : brand[name];
        var svg = '<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="' + ink + '" stroke-width="' + width + '" stroke-linecap="round" stroke-linejoin="round">' + inner.replace(/currentColor/g, ink) + '</svg>';
        cache[key] = "data:image/svg+xml," + encodeURIComponent(svg);
    }
    return cache[key];
}
