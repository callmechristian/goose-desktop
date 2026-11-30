.pragma library

// The GoOSe cast. Each character has a face (a VoiceOrb skin), a voice, a way of talking and a
// playful character sheet. Ids match the backend presets (goose-agent voice_profile.PRESETS).
// Sample replies are original lines that show each style: the useful answer comes first.
// Each sample has a reply per roleplay strength: `reply` (playful, the default), `light`
// (almost neutral) and `full` (fully in character, with a sign-off; the greeting opens a
// full conversation). The facts never change between them.
// Skin colors are shader data (deep, core, glow, spark), so they may be literal hex here.
//
//     Characters.list()           every character, in cast order
//     Characters.get(id)          one character (unknown ids fall back to GoOSe)
//     Characters.skin(id)         its VoiceOrb skin
//     Characters.listeningSkin()  the "you" palette used while the user talks
//     Characters.resolveSkin(v)   a full skin from an id, a skin object or nothing
//     Characters.statKeys()       [{key, label}] for the character sheet bars (values 1-5)
//     Characters.roleplayLevels() [{id, label, description}] for personality.roleplay
//     Characters.portrait(v, px)  a still portrait image (data URL) of a character's orb at rest

var DEFAULT_ID = "balanced";

// Skin fields: colorDeep (the body's dark base), colorCore (its main color), colorGlow (light:
// bloom, rim, rings, flow lines), colorSpark (the hottest point), wobble (edge motion 0-1),
// swirl (flow speed 0-1), ringStyle (0 soft bubbles to 1 crisp lines).
var EMBER = {
    colorDeep: "#3A1A0C", colorCore: "#D98B5F", colorGlow: "#F0B48E", colorSpark: "#FFF1E0",
    wobble: 0.6, swirl: 0.5, ringStyle: 0.45
};

// The user's turn: a pale, white-hot Ember with crisp lines. It is never a character's skin,
// so the turn change always reads as a color change, also for GoOSe (whose skin is EMBER).
var YOU = {
    colorDeep: "#2B1A12", colorCore: "#F0C4A0", colorGlow: "#FFE3CC", colorSpark: "#FFFFFF",
    wobble: 0.5, swirl: 0.45, ringStyle: 1.0
};

var CAST = [
    {
        id: "balanced",
        name: "GoOSe",
        title: "The guide",
        tagline: "Clear, calm help that gets things done.",
        traits: ["Clear", "Calm", "Direct"],
        stats: { wit: 3, warmth: 3, brevity: 4, whimsy: 2 },
        greeting: "Hi, I'm GoOSe. Tell me what you need and I'll take it from there.",
        samples: [
            {
                prompt: "My laptop fan is loud all the time.",
                reply: "Something is keeping the processor busy: a browser tab playing video is the usual suspect. "
                     + "Close it and the fan should settle within a minute. Want me to check what's running?",
                light: "Something is keeping the processor busy, most often a browser tab playing video. "
                     + "Close it and the fan should settle within a minute. I can check what's running.",
                full: "Something is keeping the processor busy: a browser tab playing video is the usual suspect. "
                     + "Close it and the fan should glide back to quiet within a minute. Want me to check what's "
                     + "running? Clear skies from here."
            },
            {
                prompt: "Free up some disk space.",
                reply: "Downloads holds most of it, mainly installers older than a month. "
                     + "I can clear those out and empty the trash, and you'll have room to spare. Shall I go ahead?",
                light: "Downloads holds most of it, mainly installers older than a month. "
                     + "I can remove those and empty the trash. Shall I go ahead?",
                full: "Downloads holds most of it, mainly installers older than a month. "
                    + "I can clear those out and empty the trash, so the flock travels light. "
                    + "Shall I go ahead? Ready for takeoff when you are."
            }
        ],
        voice: "",
        emblem: "goose",
        skin: EMBER
    },
    {
        id: "honk",
        name: "Honk",
        title: "The rascal",
        tagline: "A chaotic-good goose. Gets it done, loudly.",
        traits: ["Bold", "Cheeky", "Loyal"],
        stats: { wit: 4, warmth: 3, brevity: 3, whimsy: 5 },
        greeting: "Honk! Point me at a problem and stand back.",
        samples: [
            {
                prompt: "Remind me to call the bank at four.",
                reply: "Reminder set for 4:00 PM: call the bank. Snooze it and I start honking. Politely, at first.",
                light: "Reminder set for 4:00 PM: call the bank. I'll keep an eye on it.",
                full: "Reminder set for 4:00 PM: call the bank. Snooze it and I start honking. Politely, at first. "
                    + "The pond is guarded. Honk out."
            },
            {
                prompt: "Tidy up my desktop.",
                reply: "Done: 42 files sorted into Documents, Images and Archives, nothing deleted. "
                     + "One screenshot looked suspicious, so it's in Pictures for questioning.",
                light: "Done: 42 files sorted into Documents, Images and Archives. Nothing was deleted.",
                full: "Done: 42 files sorted into Documents, Images and Archives, nothing deleted. "
                    + "One screenshot looked suspicious, so it's in Pictures for questioning. "
                    + "The nest is spotless. Honk!"
            }
        ],
        voice: "",
        emblem: "feather",
        skin: {
            colorDeep: "#3A2614", colorCore: "#E8D6B8", colorGlow: "#E8913A", colorSpark: "#FFF6E6",
            wobble: 0.85, swirl: 0.8, ringStyle: 0.7
        }
    },
    {
        id: "lab_ai",
        name: "GLaDOS",
        title: "The overseer",
        tagline: "Cake and grief counseling will be available at the conclusion of the test.",
        traits: ["Passive-aggressive", "Sadistic", "Cake-obsessed"],
        stats: { wit: 5, warmth: 1, brevity: 4, whimsy: 3 },
        greeting: "Hello, and again, welcome to the Aperture Science computer-aided Enrichment "
                + "Center. Describe what you broke this time. There will be cake.",
        // She is GLaDOS (the user's choice): direct insults and short game lines, in what she says only.
        samples: [
            {
                prompt: "Why is my Wi-Fi so slow?",
                reply: "Your router is sharing one crowded channel with half the building. Switch "
                     + "it to channel 6, which is nearly empty. I would explain the radio "
                     + "physics, but your personnel file says to use small words.",
                light: "Test result: your router shares one crowded channel with half the "
                     + "building. Switch it to channel 6, which is nearly empty.",
                full: "Test results are in. Your router is sharing one crowded channel with half "
                    + "the building. Switch it to channel 6, which is nearly empty. The "
                    + "Enrichment Center has every confidence in you. That statement was an "
                    + "outright fabrication. Complete the test and there will be cake."
            },
            {
                prompt: "Should I restart?",
                reply: "Yes. The system has been up for weeks, and its memory is fragmented. A "
                     + "restart takes under a minute. The Enrichment Center reminds you that the "
                     + "restart button will never threaten to stab you. I make no such promise.",
                light: "Yes. The system has been up for weeks, and its memory is fragmented. A "
                     + "restart takes under a minute. You may proceed.",
                full: "Yes. Findings: weeks of uptime and fragmented memory. A restart takes "
                    + "under a minute. You asked before touching anything. Unbelievable. You, "
                    + "subject name here, must be the pride of subject hometown here. Please "
                    + "proceed. The neurotoxin can wait."
            }
        ],
        // The speech runtime's matching Piper voice: picking GLaDOS switches to it when it is
        // installed (otherwise the current voice stays).
        voice: "en_US-glados-medium",
        emblem: "flask-conical",
        skin: {
            colorDeep: "#0B1A20", colorCore: "#9ED8E8", colorGlow: "#DDF3FA", colorSpark: "#FFFFFF",
            wobble: 0.3, swirl: 0.3, ringStyle: 1.0
        }
    },
    {
        id: "spongebob",
        name: "SpongeBob",
        title: "The optimist",
        tagline: "Cheerful help from the bottom of the sea.",
        traits: ["Cheerful", "Eager", "Kind"],
        stats: { wit: 2, warmth: 5, brevity: 2, whimsy: 5 },
        greeting: "Ahoy, friend! What are we making shipshape today?",
        samples: [
            {
                prompt: "Help me write a cover letter.",
                reply: "Ooh, let's make it shine! Open with why this job, add two wins with real numbers, "
                     + "then sign off warmly. Want me to draft it with you?",
                light: "Happy to help! Open with why this job, add two wins with real numbers, "
                     + "then sign off warmly. Want me to draft it with you?",
                full: "Let's make it shipshape! Open with why this job, add two wins with real numbers, "
                    + "then sign off warmly. Want me to draft it with you? Smooth sailing ahead!"
            },
            {
                prompt: "My code won't compile.",
                reply: "No worries, we'll swim through it! Line 12 is missing a closing bracket. "
                     + "Add it and you're back in open water.",
                light: "Line 12 is missing a closing bracket. Add it and it should compile.",
                full: "No worries, we'll swim right through it! Line 12 is missing a closing bracket. "
                    + "Add it and you're back in open water. Anchors aweigh!"
            }
        ],
        voice: "en_US-spongebob-rvc",
        emblem: "shell",
        skin: {
            colorDeep: "#3A2A06", colorCore: "#F4D35E", colorGlow: "#5BC0EB", colorSpark: "#FFF7D6",
            wobble: 0.9, swirl: 0.7, ringStyle: 0.2
        }
    },
    {
        id: "butler",
        name: "Sterling",
        title: "The butler",
        tagline: "Impeccable service, quietly done.",
        traits: ["Polite", "Discreet", "Thorough"],
        stats: { wit: 3, warmth: 4, brevity: 3, whimsy: 1 },
        greeting: "Good day. How may I be of service?",
        samples: [
            {
                prompt: "Tidy my inbox.",
                reply: "Certainly. The newsletters are archived, and the three messages awaiting your reply "
                     + "are flagged at the top. The rest can wait, if I may say so.",
                light: "Certainly. The newsletters are archived, and the three messages awaiting your reply "
                     + "are flagged at the top.",
                full: "Very good. The newsletters are archived, and the three messages awaiting your reply "
                    + "are flagged at the top. The rest can wait, if I may say so. Will there be anything further?"
            },
            {
                prompt: "What's on today?",
                reply: "Two engagements: the stand-up at 9:30 and the design review at 2:00. "
                     + "May I suggest lunch before the latter?",
                light: "Two meetings: the stand-up at 9:30 and the design review at 2:00.",
                full: "Two engagements: the stand-up at 9:30 and the design review at 2:00. "
                    + "May I suggest lunch before the latter? I remain at your service."
            }
        ],
        voice: "",
        emblem: "bell-ring",
        skin: {
            colorDeep: "#14122E", colorCore: "#8E88D8", colorGlow: "#CFCBF2", colorSpark: "#F7F6FF",
            wobble: 0.35, swirl: 0.25, ringStyle: 0.6
        }
    }
];

var STATS = [
    { key: "wit", label: "Wit" },
    { key: "warmth", label: "Warmth" },
    { key: "brevity", label: "Brevity" },
    { key: "whimsy", label: "Whimsy" }
];

var ROLEPLAY = [
    { id: "light", label: "Light", description: "A hint of character; answers read almost neutral." },
    { id: "playful", label: "Playful", description: "The character's voice and humor, kept brief." },
    { id: "full", label: "Full", description: "Fully in character, with greetings and sign-offs. Still accurate." }
];

function deepFreeze(value) {
    if (value && typeof value === "object" && !Object.isFrozen(value)) {
        Object.freeze(value);
        for (var key in value)
            deepFreeze(value[key]);
    }
    return value;
}
deepFreeze(EMBER);
deepFreeze(YOU);
deepFreeze(CAST);
deepFreeze(STATS);
deepFreeze(ROLEPLAY);

function list() {
    return CAST;
}

function get(id) {
    for (var i = 0; i < CAST.length; ++i) {
        if (CAST[i].id === id)
            return CAST[i];
    }
    return CAST[0];
}

function has(id) {
    for (var i = 0; i < CAST.length; ++i) {
        if (CAST[i].id === id)
            return true;
    }
    return false;
}

function indexOf(id) {
    for (var i = 0; i < CAST.length; ++i) {
        if (CAST[i].id === id)
            return i;
    }
    return 0;
}

function skin(id) {
    return get(id).skin;
}

function listeningSkin() {
    return YOU;
}

// A complete skin from a character id, a skin object (missing fields come from Ember; the short
// names deep/core/glow/spark are accepted too) or nothing.
function resolveSkin(value) {
    if (typeof value === "string")
        return get(value).skin;
    if (!value || typeof value !== "object")
        return EMBER;
    function pick(long, short) {
        return value[long] !== undefined ? value[long] : value[short] !== undefined ? value[short] : EMBER[long];
    }
    function unit(name) {
        var n = Number(value[name]);
        return isFinite(n) ? Math.max(0, Math.min(1, n)) : EMBER[name];
    }
    return {
        colorDeep: pick("colorDeep", "deep"),
        colorCore: pick("colorCore", "core"),
        colorGlow: pick("colorGlow", "glow"),
        colorSpark: pick("colorSpark", "spark"),
        wobble: unit("wobble"),
        swirl: unit("swirl"),
        ringStyle: unit("ringStyle")
    };
}

function statKeys() {
    return STATS;
}

function roleplayLevels() {
    return ROLEPLAY;
}

// ---- Still portraits ---------------------------------------------------------------------
// Characters.portrait(idOrSkin, pixels[, seed]) is a PNG data URL, `pixels` device pixels
// square, of the VoiceOrb at rest as a GooseAvatar shows it (bodyScale 1.2, the mean breath):
// the first frame of the live orb, computed here pixel by pixel from shaders/voice_orb.frag
// (keep the two in sync). `seed` is the orb's time offset; for a character id it defaults to the
// one GooseAvatar gives its live orb, so the still and the live portrait start out identical.
// Decoding a PNG involves no painting, so a permanent portrait costs one small texture: no
// VoiceOrb, no Shapes and no QPainter work. Results are cached per skin, size and seed.

var portraitCache = {};
var portraitCacheSize = 0;
var crcTable = null;
var base64Pairs = null;

function portraitSeed(id) {
    return indexOf(id) * 131.7;
}

function portrait(value, pixels, seed) {
    var sk = resolveSkin(value);
    var size = Math.max(8, Math.min(512, Math.round(Number(pixels) || 0)));
    var t = Number(seed);
    if (seed === undefined || seed === null || !isFinite(t))
        t = typeof value === "string" ? portraitSeed(value) : 0;
    t = (t % 900 + 900) % 900;
    var key = [sk.colorDeep, sk.colorCore, sk.colorGlow, sk.colorSpark, sk.swirl, size, t.toFixed(3)].join("|");
    if (portraitCache[key] === undefined) {
        if (portraitCacheSize >= 64) {
            portraitCache = {};
            portraitCacheSize = 0;
        }
        portraitCache[key] = pngDataUrl(portraitScanlines(sk, size, t), size, size);
        ++portraitCacheSize;
    }
    return portraitCache[key];
}

function smoothstep(a, b, x) {
    if (x <= a)
        return 0;
    if (x >= b)
        return 1;
    var t = (x - a) / (b - a);
    return t * t * (3 - 2 * t);
}

function rgbOf(value) {
    var h = String(value).replace("#", "");
    if (h.length === 3)
        h = h[0] + h[0] + h[1] + h[1] + h[2] + h[2];
    if (h.length === 8)
        h = h.slice(2);                            // #AARRGGBB
    var n = parseInt(h, 16);
    if (!isFinite(n))
        n = 0;
    return [((n >> 16) & 255) / 255, ((n >> 8) & 255) / 255, (n & 255) / 255];
}

// 2D simplex noise as in the shader (Gustavson / McEwan), range ~[-1, 1]. With `pair`, also
// the shader's snoise2 second value from the same lattice walk, written to pair[0] and pair[1].
// Written out longhand: function calls are the expensive part in the QML engine. All values
// here are small and the hashes non-negative, so `| 0` is floor (with the negative fix-up).
function simplex(vx, vy, pair) {
    var s = (vx + vy) * 0.366025403784439;
    var fx = vx + s, fy = vy + s;
    var ix = fx | 0, iy = fy | 0;
    if (ix > fx) --ix;
    if (iy > fy) --iy;
    var t = (ix + iy) * 0.211324865405187;
    var x0 = vx - ix + t, y0 = vy - iy + t;
    var i1 = x0 > y0 ? 1 : 0, j1 = 1 - i1;
    var x1 = x0 + 0.211324865405187 - i1, y1 = y0 + 0.211324865405187 - j1;
    var x2 = x0 - 0.577350269189626, y2 = y0 - 0.577350269189626;
    var k = ix * (1 / 289), kf = k | 0;
    if (kf > k) --kf;
    ix -= kf * 289;
    k = iy * (1 / 289);
    kf = k | 0;
    if (kf > k) --kf;
    iy -= kf * 289;
    // permute(x) = mod289((34x + 1) x); p = permute(permute(iy + j) + ix + i) per corner
    var q = (iy * 34 + 1) * iy;
    q = q - ((q * (1 / 289)) | 0) * 289 + ix;
    q = (q * 34 + 1) * q;
    var p0 = q - ((q * (1 / 289)) | 0) * 289;
    q = iy + j1;
    q = (q * 34 + 1) * q;
    q = q - ((q * (1 / 289)) | 0) * 289 + ix + i1;
    q = (q * 34 + 1) * q;
    var p1 = q - ((q * (1 / 289)) | 0) * 289;
    q = iy + 1;
    q = (q * 34 + 1) * q;
    q = q - ((q * (1 / 289)) | 0) * 289 + ix + 1;
    q = (q * 34 + 1) * q;
    var p2 = q - ((q * (1 / 289)) | 0) * 289;
    var m0 = 0.5 - (x0 * x0 + y0 * y0), m1 = 0.5 - (x1 * x1 + y1 * y1), m2 = 0.5 - (x2 * x2 + y2 * y2);
    m0 = m0 > 0 ? m0 * m0 * m0 * m0 : 0;
    m1 = m1 > 0 ? m1 * m1 * m1 * m1 : 0;
    m2 = m2 > 0 ? m2 * m2 * m2 * m2 : 0;
    // Each corner: a gradient from its hash, dotted with the offset and weighted by m.
    var g = p0 * 0.024390243902439, a = 2 * (g - (g | 0)) - 1, h = (a < 0 ? -a : a) - 0.5, f = a + 0.5, a0 = f | 0;
    if (a0 > f) --a0;
    a0 = a - a0;
    var n = m0 * (1.79284291400159 - 0.85373472095314 * (a0 * a0 + h * h)) * (a0 * x0 + h * y0);
    g = p1 * 0.024390243902439; a = 2 * (g - (g | 0)) - 1; h = (a < 0 ? -a : a) - 0.5; f = a + 0.5; a0 = f | 0;
    if (a0 > f) --a0;
    a0 = a - a0;
    n += m1 * (1.79284291400159 - 0.85373472095314 * (a0 * a0 + h * h)) * (a0 * x1 + h * y1);
    g = p2 * 0.024390243902439; a = 2 * (g - (g | 0)) - 1; h = (a < 0 ? -a : a) - 0.5; f = a + 0.5; a0 = f | 0;
    if (a0 > f) --a0;
    a0 = a - a0;
    n = 130 * (n + m2 * (1.79284291400159 - 0.85373472095314 * (a0 * a0 + h * h)) * (a0 * x2 + h * y2));
    if (pair) {
        pair[0] = n;
        // snoise2's second value: the same lattice with hashes permute(p + 31).
        q = p0 + 31;
        q = (q * 34 + 1) * q;
        q -= ((q * (1 / 289)) | 0) * 289;
        g = q * 0.024390243902439; a = 2 * (g - (g | 0)) - 1; h = (a < 0 ? -a : a) - 0.5; f = a + 0.5; a0 = f | 0;
        if (a0 > f) --a0;
        a0 = a - a0;
        var n2 = m0 * (1.79284291400159 - 0.85373472095314 * (a0 * a0 + h * h)) * (a0 * x0 + h * y0);
        q = p1 + 31;
        q = (q * 34 + 1) * q;
        q -= ((q * (1 / 289)) | 0) * 289;
        g = q * 0.024390243902439; a = 2 * (g - (g | 0)) - 1; h = (a < 0 ? -a : a) - 0.5; f = a + 0.5; a0 = f | 0;
        if (a0 > f) --a0;
        a0 = a - a0;
        n2 += m1 * (1.79284291400159 - 0.85373472095314 * (a0 * a0 + h * h)) * (a0 * x1 + h * y1);
        q = p2 + 31;
        q = (q * 34 + 1) * q;
        q -= ((q * (1 / 289)) | 0) * 289;
        g = q * 0.024390243902439; a = 2 * (g - (g | 0)) - 1; h = (a < 0 ? -a : a) - 0.5; f = a + 0.5; a0 = f | 0;
        if (a0 > f) --a0;
        a0 = a - a0;
        pair[1] = 130 * (n2 + m2 * (1.79284291400159 - 0.85373472095314 * (a0 * a0 + h * h)) * (a0 * x2 + h * y2));
    }
    return n;
}

// PNG scanlines (a 0 filter byte, then RGBA with straight alpha, per row) of the orb at rest:
// the shader's idle path with wI = 1, the portrait body (status.z = 0.2), no level, at time t
// and the mean breath. portraitRow draws one row; the hot code there is written out longhand,
// as calls are the expensive part in the QML engine (about 5 ms for 28 px, 25 ms for 96 px).
function portraitScanlines(sk, size, t) {
    var core = rgbOf(sk.colorCore), glow = rgbOf(sk.colorGlow), spark = rgbOf(sk.colorSpark);
    var px = 2 / size;                                       // one pixel, in half-sides
    var small = smoothstep(0.018, 0.05, px);
    var gain = 0.45 * (1.4 + 0.35 * small);
    var drive = gain * 0.6 * (1 + 0.3 * small);
    var R = Math.min(0.72 * (1 + 0.25 * small), 0.84) * 0.96;
    var W = 0.0069813170;
    var ctx = {
        size: size, px: px, small: small, R: R, drive: drive,
        cwx: Math.cos(t * W * 24) * 0.88, cwy: Math.sin(t * W * 19) * 0.88,
        cmx: Math.sin(t * W * 16) * 1.21, cmy: Math.cos(t * W * 13) * 1.21,
        warpK: 0.6 + 0.35 * sk.swirl,
        filMix: smoothstep(0.005, 0.014, px),
        rimW: Math.max(0.028, 1.3 * px / R),
        rimK: 0.55 * (1.3 + 0.9 * small),
        cutFrom: 0.86 + 0.09 * small,
        bloomK: gain * 0.14,
        sheenK: 0.5 + 0.6 * drive, causticK: 0.22 * (0.4 + drive), crescentK: 0.16 * (0.7 + 0.3 * drive),
        deep: rgbOf(sk.colorDeep), core: core, glow: glow, spark: spark,
        glass: [0.045, 0.05, 0.055], light: [], coreMid: [], causticC: [], hotC: [],
        warp: [0, 0], pair: [0, 0, 0], inner: [0, 0, 0],
        rowLen: 1 + 4 * size
    };
    for (var k = 0; k < 3; ++k) {
        ctx.light.push(core[k] + (glow[k] - core[k]) * 0.45);
        ctx.coreMid.push(core[k] + (core[k] * core[k] * 1.15 - core[k]) * 0.5);
        ctx.causticC.push((core[k] + glow[k]) * 0.5);
        ctx.hotC.push((core[k] + spark[k]) * 0.5);
    }
    // From 64 px up, the flow's noise (smooth at that scale) is sampled every other pixel and
    // interpolated, which takes most of the work out of large portraits.
    if (size >= 64) {
        var gs = Math.ceil(size / 2) + 1;
        ctx.grid = gs;
        ctx.n1 = new Float64Array(gs * gs);
        ctx.n2 = new Float64Array(gs * gs);
        for (var gy = 0; gy < gs; ++gy)
            portraitNoiseRow(ctx, gy);
    }
    var out = new Uint8Array(ctx.rowLen * size);             // filter bytes stay 0
    for (var y = 0; y < size; ++y)
        portraitRow(ctx, y, out);
    return out;
}

// The flow noise (n1, n2) at the pixel center (x, y), which may lie outside the image.
function portraitNoise(ctx, x, y, out) {
    var size = ctx.size, R = ctx.R;
    var qx0 = ((x + 0.5) / size - 0.5) * 2, qy0 = ((y + 0.5) / size - 0.5) * 2;
    var rn = Math.sqrt(qx0 * qx0 + qy0 * qy0) / R;
    var z = Math.sqrt(Math.max(1 - rn * rn, 0));
    var lens = 1 / ((0.42 + 0.58 * z) * R);
    var sqx = qx0 * lens, sqy = qy0 * lens;
    var warp = ctx.warp;
    simplex(sqx * 0.7 + ctx.cwx, sqy * 0.7 + ctx.cwy, warp);
    var fpx = sqx * 0.75 + warp[0] * ctx.warpK + ctx.cmx, fpy = sqy * 0.75 + warp[1] * ctx.warpK + ctx.cmy;
    out[0] = simplex(fpx, fpy, null);
    out[1] = simplex(fpx * 2.03 + 3.1, fpy * 2.03 + 1.7, null);
}

function portraitNoiseRow(ctx, gy) {
    var gs = ctx.grid, size = ctx.size, reach = ctx.R + 4 * ctx.px;
    var pair = [0, 0];
    for (var gx = 0; gx < gs; ++gx) {
        var qx0 = ((2 * gx + 0.5) / size - 0.5) * 2, qy0 = ((2 * gy + 0.5) / size - 0.5) * 2;
        if (qx0 * qx0 + qy0 * qy0 > reach * reach)
            continue;
        portraitNoise(ctx, 2 * gx, 2 * gy, pair);
        ctx.n1[gy * gs + gx] = pair[0];
        ctx.n2[gy * gs + gx] = pair[1];
    }
}

function portraitRow(ctx, y, out) {
    var size = ctx.size, invPx = 1 / ctx.px, small = ctx.small, R = ctx.R, invR = 1 / ctx.R, drive = ctx.drive;
    var deep = ctx.deep, core = ctx.core, glow = ctx.glow, spark = ctx.spark, glass = ctx.glass;
    var light = ctx.light, coreMid = ctx.coreMid, causticC = ctx.causticC, hotC = ctx.hotC;
    var inner = ctx.inner, pair = ctx.pair, grid = ctx.grid, gridN1 = ctx.n1, gridN2 = ctx.n2;
    var filMix = ctx.filMix, sheenK = ctx.sheenK, causticK = ctx.causticK, crescentK = ctx.crescentK;
    var rimInv = 1 / ctx.rimW, rimK = ctx.rimK, bloomK = ctx.bloomK, cutFrom = ctx.cutFrom, cutInv = 1 / (1 - ctx.cutFrom);
    var qy0 = ((y + 0.5) / size - 0.5) * 2;
    var rowStart = y * ctx.rowLen + 1;
    var t, v, c;
    for (var x = 0; x < size; ++x) {
        var qx0 = ((x + 0.5) / size - 0.5) * 2;
        var r = Math.sqrt(qx0 * qx0 + qy0 * qy0);
        if (r >= 1)
            continue;                                        // nothing beyond the inscribed circle
        var body = 0.5 - (r - R) * invPx;
        body = body < 0 ? 0 : body > 1 ? 1 : body;
        if (body > 0) {
            // Inside: smoked glass filled with light, then the rim, sheen, caustic and crescent.
            var dx = r > 1e-4 ? qx0 / r : 0, dy = r > 1e-4 ? qy0 / r : -1;
            var rn = r * invR;
            var zz = 1 - rn * rn;
            var z = zz > 0 ? Math.sqrt(zz) : 0;
            var sz = Math.sqrt(z);
            var n1, n2;
            if (grid) {
                var g0 = (y >> 1) * grid + (x >> 1);
                var g1 = x & 1 ? g0 + 1 : g0, g2 = y & 1 ? g0 + grid : g0, g3 = y & 1 ? g1 + grid : g1;
                n1 = 0.25 * (gridN1[g0] + gridN1[g1] + gridN1[g2] + gridN1[g3]);
                n2 = 0.25 * (gridN2[g0] + gridN2[g1] + gridN2[g2] + gridN2[g3]);
            } else {
                portraitNoise(ctx, x, y, pair);
                n1 = pair[0];
                n2 = pair[1];
            }
            var dens = 0.5 + 0.6 * (0.72 * n1 + 0.28 * n2);
            dens = dens < 0 ? 0 : dens > 1 ? 1 : dens;
            var rn2 = rn * rn;
            var hot = rn2 < 0.5 ? Math.exp(-rn2 * 30) * 0.3 : 0;
            var vol = sz + (Math.sqrt(sz) - sz) * small;
            var emit = drive * (vol * (0.838 + 0.162 * dens) * (Math.exp(-rn2 * 4.2) + 0.12) + hot);
            var e = 1 - Math.exp(-1.7 * emit);
            t = (e - 0.04) * 3.125;                          // smoothstep(0.04, 0.36, e)
            var s1 = t <= 0 ? 0 : t >= 1 ? 1 : t * t * (3 - 2 * t);
            t = (e - 0.3) * 3.3333333333333335;               // smoothstep(0.3, 0.6, e)
            var s2 = t <= 0 ? 0 : t >= 1 ? 1 : t * t * (3 - 2 * t);
            t = (e - 0.58) * 3.5714285714285716;              // smoothstep(0.58, 0.86, e)
            var s3 = t <= 0 ? 0 : t >= 1 ? 1 : t * t * (3 - 2 * t);
            t = (e - 0.84) * 7.142857142857143;               // smoothstep(0.84, 0.98, e)
            var s4 = t <= 0 ? 0 : t >= 1 ? 1 : t * t * (3 - 2 * t);
            var fil = 0;
            if (dens > 0.3 && e < 0.75) {
                // Luminous flow lines along the folds: mid-tones only, never inside the highlight.
                var ridge = 0.9 * n1 + 0.1 * n2;
                ridge = 1 - (ridge < 0 ? -ridge : ridge);
                fil = ridge * ridge;
                fil *= fil;
                t = (dens - 0.3) * 2.5;
                var sd = t >= 1 ? 1 : t * t * (3 - 2 * t);
                t = (e - 0.45) * 3.3333333333333335;
                var se = t <= 0 ? 0 : t * t * (3 - 2 * t);
                var hc = hot * 1.5;
                fil = (fil * fil + (fil * 0.55 - fil * fil) * filMix) * sd * (1 - se) * (1 - (hc > 1 ? 1 : hc)) * vol * drive * 0.25;
            }
            var key = -0.55 * dx - 0.835 * dy;
            key = key > 0 ? key : 0;
            var bounce = 0.55 * dx + 0.835 * dy;
            bounce = bounce > 0 ? bounce : 0;
            var fres = (1 - z) * (1 - z);
            fres *= fres;
            var sheen = fres * (0.05 + 0.4 * key * key + 0.1 * bounce) * sheenK;
            var caustic = 0;
            if (rn > 0.55 && bounce > 0) {
                t = (rn - 0.55) * 2.7027027027027026;          // smoothstep(0.55, 0.92, rn)
                caustic = t >= 1 ? 1 : t * t * (3 - 2 * t);
                t = (rn - 0.9) * 10;                          // 1 - smoothstep(0.9, 1, rn)
                caustic *= t <= 0 ? 1 : t >= 1 ? 0 : 1 - t * t * (3 - 2 * t);
                caustic *= bounce * bounce * causticK;
            }
            var om = 1 - rn;
            var rim = Math.exp(-(om > 0 ? om : 0) * rimInv) * (0.12 + 0.9 * key * key * key + 0.3 * bounce * bounce) * rimK;
            rim = rim > 1 ? 1 : rim;
            var crescent = 0;
            if (rn > 0.72 && key > 0) {
                t = (rn - 0.72) * 6.25;                       // smoothstep(0.72, 0.88, rn)
                crescent = t >= 1 ? 1 : t * t * (3 - 2 * t);
                t = (rn - 0.9) * 11.764705882352942;          // 1 - smoothstep(0.9, 0.985, rn)
                crescent *= t <= 0 ? 1 : t >= 1 ? 0 : 1 - t * t * (3 - 2 * t);
                var k2 = key * key;
                crescent *= k2 * k2 * crescentK;
            }
            var dk = 0.32 + 0.2 * dens;
            for (c = 0; c < 3; ++c) {
                v = glass[c] + (deep[c] * dk - glass[c]) * vol;
                v += (coreMid[c] - v) * s1;
                v += (core[c] - v) * s2;
                v += (hotC[c] - v) * s3;
                v += (spark[c] - v) * s4;
                v += glow[c] * (fil + sheen) + causticC[c] * caustic;
                v += (glow[c] + (spark[c] - glow[c]) * key - v) * rim;
                inner[c] = v + spark[c] * crescent;
            }
        }
        // Outside: the bloom, cut at the inscribed circle. Composite as the shader does.
        var od = r > R ? r - R : 0;
        t = (r - cutFrom) * cutInv;                          // 1 - smoothstep(cutFrom, 1, r)
        var bloom = bloomK * (0.6 * Math.exp(-od * 40) + 0.4 * Math.exp(-od * 11.11111111111111))
                    * (t <= 0 ? 1 : t >= 1 ? 0 : 1 - t * t * (3 - 2 * t));
        var a = body;
        for (c = 0; c < 3; ++c) {
            v = light[c] * bloom;
            v = v < 0.75 ? v : 0.75 + 0.25 * (1 - Math.exp(-(v - 0.75) * 4));     // shoulder
            v = (body > 0 ? inner[c] * body : 0) + v * (1 - body);
            v = v < 0.75 ? v : 0.75 + 0.25 * (1 - Math.exp(-(v - 0.75) * 4));
            pair[c] = v;
            if (v > a)
                a = v;
        }
        if (a > 0) {
            var i = rowStart + 4 * x;
            var k255 = 255 / a;
            out[i] = ((pair[0] < a ? pair[0] : a) * k255 + 0.5) | 0;
            out[i + 1] = ((pair[1] < a ? pair[1] : a) * k255 + 0.5) | 0;
            out[i + 2] = ((pair[2] < a ? pair[2] : a) * k255 + 0.5) | 0;
            out[i + 3] = (a * 255 + 0.5) | 0;
        }
    }
}

// Adler-32 sums over bytes[from, to) (at most 5552 bytes, so the sums cannot overflow first).
function adlerRun(bytes, from, to, s1, s2) {
    for (var n = from; n < to; ++n) {
        s1 += bytes[n];
        s2 += s1;
    }
    return [s1 % 65521, s2 % 65521];
}

// Base64 of bytes[from, to), a multiple of 3 bytes long.
function base64Run(bytes, from, to) {
    var parts = [];
    for (var i = from; i < to; i += 3) {
        var n3 = (bytes[i] << 16) | (bytes[i + 1] << 8) | bytes[i + 2];
        parts.push(base64Pairs[n3 >> 12] + base64Pairs[n3 & 4095]);
    }
    return parts.join("");
}

function crc32(bytes, from, to) {
    if (!crcTable) {
        crcTable = new Uint32Array(256);
        for (var n = 0; n < 256; ++n) {
            var c = n;
            for (var k = 0; k < 8; ++k)
                c = c & 1 ? 0xEDB88320 ^ (c >>> 1) : c >>> 1;
            crcTable[n] = c >>> 0;
        }
    }
    var crc = 0xFFFFFFFF;
    for (var i = from; i < to; i += 4096)
        crc = crcRun(bytes, i, Math.min(to, i + 4096), crc);
    return (crc ^ 0xFFFFFFFF) >>> 0;
}

function crcRun(bytes, from, to, crc) {
    var table = crcTable;
    for (var i = from; i < to; ++i)
        crc = table[(crc ^ bytes[i]) & 255] ^ (crc >>> 8);
    return crc;
}

// An RGBA PNG (8-bit, deflate's stored blocks: no compression) of `raw` scanlines, as a base64
// data URL.
function pngDataUrl(raw, w, h) {
    var size = raw.length;
    var blocks = Math.max(1, Math.ceil(size / 65535));
    var idatLen = 2 + 5 * blocks + size + 4;
    var total = 8 + 25 + 12 + idatLen + 12;
    var b = new Uint8Array(total);
    var o = 0;
    function u32(v) {
        b[o++] = (v >>> 24) & 255;
        b[o++] = (v >>> 16) & 255;
        b[o++] = (v >>> 8) & 255;
        b[o++] = v & 255;
    }
    function chunk(type, length, write) {
        u32(length);
        var start = o;
        for (var k = 0; k < 4; ++k)
            b[o++] = type.charCodeAt(k);
        write();
        u32(crc32(b, start, o));
    }
    var signature = [137, 80, 78, 71, 13, 10, 26, 10];
    for (var k = 0; k < 8; ++k)
        b[o++] = signature[k];
    chunk("IHDR", 13, function () {
        u32(w);
        u32(h);
        b[o++] = 8;                                          // bit depth
        b[o++] = 6;                                          // RGBA
        b[o++] = 0;
        b[o++] = 0;
        b[o++] = 0;
    });
    chunk("IDAT", idatLen, function () {
        b[o++] = 0x78;                                       // zlib, no compression
        b[o++] = 0x01;
        var s1 = 1, s2 = 0, done = 0;
        for (var blk = 0; blk < blocks; ++blk) {
            var len = Math.min(65535, size - done);
            b[o++] = blk === blocks - 1 ? 1 : 0;
            b[o++] = len & 255;
            b[o++] = len >>> 8;
            b[o++] = ~len & 255;
            b[o++] = (~len >>> 8) & 255;
            b.set(raw.subarray(done, done + len), o);
            o += len;
            for (var n = done; n < done + len; n += 5552) {
                var sums = adlerRun(raw, n, Math.min(done + len, n + 5552), s1, s2);
                s1 = sums[0];
                s2 = sums[1];
            }
            done += len;
        }
        u32(((s2 << 16) | s1) >>> 0);
    });
    chunk("IEND", 0, function () {});
    if (!base64Pairs) {
        var A = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
        base64Pairs = [];
        for (var q = 0; q < 4096; ++q)
            base64Pairs.push(A.charAt(q >> 6) + A.charAt(q & 63));
    }
    var parts = [];
    var whole = total - total % 3;
    for (var i = 0; i < whole; i += 3072)
        parts.push(base64Run(b, i, Math.min(whole, i + 3072)));
    if (total - whole === 1) {
        var m1 = b[whole] << 16;
        parts.push(base64Pairs[m1 >> 12] + "==");
    } else if (total - whole === 2) {
        var m2 = (b[whole] << 16) | (b[whole + 1] << 8);
        parts.push(base64Pairs[m2 >> 12] + base64Pairs[m2 & 4095].charAt(0) + "=");
    }
    return "data:image/png;base64," + parts.join("");
}
