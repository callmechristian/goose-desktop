#version 440
// GoOSe VoiceOrb, "Ember Plasma": the talk indicator.
// A dark smoked-glass bead filled with glowing liquid light. Domain-warped flow is lit by a hot
// core; the edge wobbles with the voice; the glass has a key-lit rim, Fresnel sheen and caustic;
// bloom grows with level. Each voice onset is one linked pulse: a light front runs from the core
// to the glass, the rim flashes as it arrives, and a shockwave ring leaves. Listening adds a
// spectrum dial on the orbit the thinking comet later takes. Small orbs grow their body and widen
// the orbit (below ~110 px), and draw the listening dial as one crisp ring (blending in below
// ~150 px, complete at ~105 px), so listening (a crisp ring) and speaking (a soft bloom) differ by
// shape as well as by palette.
//
// Output is valid premultiplied alpha (alpha >= max(rgb)) on a transparent background.
// Clocks: QML wraps `time` every 900 s, and every rate below is a whole number of cycles per
// 900 s (W = 2*pi/900), so the wrap is seamless and float precision never degrades. Phase
// weights only scale bounded things (amplitude, brightness, visibility), never a rate that is
// multiplied by time, so blending phases cannot make the pattern jump.

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;
layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    float time;      // seconds, monotonically increasing while running (QML wraps it every 900 s)
    float level;     // 0..1 smoothed audio level (mic while listening, TTS while speaking)
    float energy;    // 0..1 fast attack / slow release envelope of level (punchier transients)
    float reduced;   // 1 = reduced motion: no swirl/rings, static glow scaled by level
    vec4 mode;       // blended phase weights (sum ~1): x listening, y thinking (transcribing/sending/preparing), z speaking, w idle
    vec4 status;     // x error 0..1, y paused/desaturate 0..1, z body scale - 1 (portraits, 0 = default), w free
    vec4 rings;      // ages of up to 4 ripple rings in [0,1), >= 1 means inactive
    vec4 params;     // x wobble 0..1, y swirl speed 0..1, z ring style 0..1 (soft to crisp), w aspect (width/height)
    vec4 colorDeep;  // skin colors (rgb, a unused)
    vec4 colorCore;
    vec4 colorGlow;
    vec4 colorSpark;
};

const float TAU = 6.2831853;
const float W = 0.0069813170;                     // 2*pi / 900: one cycle per time wrap
const float ORBIT = 0.792;                        // listening dial and thinking comet radius (large orbs)
const vec3 DANGER = vec3(0.949, 0.533, 0.608);    // Theme.danger
const vec3 GLASS = vec3(0.045, 0.05, 0.055);      // smoked glass at the limb

vec3 mod289(vec3 x) { return x - floor(x * (1.0 / 289.0)) * 289.0; }
vec3 permute(vec3 x) { return mod289((x * 34.0 + 1.0) * x); }

// 2D simplex noise (Gustavson / McEwan). Range ~[-1, 1].
float snoise(vec2 v) {
    const vec4 C = vec4(0.211324865405187, 0.366025403784439, -0.577350269189626, 0.024390243902439);
    vec2 i = floor(v + dot(v, C.yy));
    vec2 x0 = v - i + dot(i, C.xx);
    vec2 i1 = (x0.x > x0.y) ? vec2(1.0, 0.0) : vec2(0.0, 1.0);
    vec4 x12 = x0.xyxy + C.xxzz;
    x12.xy -= i1;
    i = i - floor(i * (1.0 / 289.0)) * 289.0;
    vec3 p = permute(permute(i.y + vec3(0.0, i1.y, 1.0)) + i.x + vec3(0.0, i1.x, 1.0));
    vec3 m = max(0.5 - vec3(dot(x0, x0), dot(x12.xy, x12.xy), dot(x12.zw, x12.zw)), 0.0);
    m = m * m;
    m = m * m;
    vec3 x = 2.0 * fract(p * C.www) - 1.0;
    vec3 h = abs(x) - 0.5;
    vec3 a0 = x - floor(x + 0.5);
    m *= 1.79284291400159 - 0.85373472095314 * (a0 * a0 + h * h);
    vec3 g = vec3(a0.x * x0.x + h.x * x0.y, a0.yz * x12.xz + h.yz * x12.yw);
    return 130.0 * dot(m, g);
}

// Two decorrelated simplex values from one lattice walk: a warp vector for the price of ~1 octave.
vec2 snoise2(vec2 v) {
    const vec4 C = vec4(0.211324865405187, 0.366025403784439, -0.577350269189626, 0.024390243902439);
    vec2 i = floor(v + dot(v, C.yy));
    vec2 x0 = v - i + dot(i, C.xx);
    vec2 i1 = (x0.x > x0.y) ? vec2(1.0, 0.0) : vec2(0.0, 1.0);
    vec4 x12 = x0.xyxy + C.xxzz;
    x12.xy -= i1;
    i = i - floor(i * (1.0 / 289.0)) * 289.0;
    vec3 p = permute(permute(i.y + vec3(0.0, i1.y, 1.0)) + i.x + vec3(0.0, i1.x, 1.0));
    vec3 m = max(0.5 - vec3(dot(x0, x0), dot(x12.xy, x12.xy), dot(x12.zw, x12.zw)), 0.0);
    m = m * m;
    m = m * m;
    vec3 xa = 2.0 * fract(p * C.www) - 1.0;
    vec3 xb = 2.0 * fract(permute(p + 31.0) * C.www) - 1.0;
    vec3 ha = abs(xa) - 0.5;
    vec3 hb = abs(xb) - 0.5;
    vec3 aa = xa - floor(xa + 0.5);
    vec3 ab = xb - floor(xb + 0.5);
    vec3 ma = m * (1.79284291400159 - 0.85373472095314 * (aa * aa + ha * ha));
    vec3 mb = m * (1.79284291400159 - 0.85373472095314 * (ab * ab + hb * hb));
    vec3 ga = vec3(aa.x * x0.x + ha.x * x0.y, aa.yz * x12.xz + ha.yz * x12.yw);
    vec3 gb = vec3(ab.x * x0.x + hb.x * x0.y, ab.yz * x12.xz + hb.yz * x12.yw);
    return 130.0 * vec2(dot(ma, ga), dot(mb, gb));
}

float hash12(vec2 p) {
    vec3 p3 = fract(vec3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

// Value noise 0..1 that wraps every n.x cells in x (seamless around the circle) and n.y in y
// (seamless across the time wrap).
float wnoise(vec2 p, vec2 n) {
    vec2 i = floor(p);
    vec2 f = fract(p);
    vec2 u = f * f * (3.0 - 2.0 * f);
    vec2 i0 = mod(i, n);
    vec2 i1 = mod(i + 1.0, n);
    float a = hash12(i0);
    float b = hash12(vec2(i1.x, i0.y));
    float c = hash12(vec2(i0.x, i1.y));
    float d = hash12(i1);
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

vec2 rot(vec2 v, float a) {
    float c = cos(a);
    float s = sin(a);
    return vec2(c * v.x - s * v.y, s * v.x + c * v.y);
}

// Coverage of a line of half width hw at distance d. Below a pixel it dims instead of breaking up.
float hairline(float d, float hw, float px) {
    float w = max(hw, 0.5 * px);
    return (hw / w) * (1.0 - smoothstep(w - 0.5 * px, w + 0.5 * px, d));
}

// Film-like roll-off: identity up to 0.75 (skin colors stay exact), then highlights ease toward 1.
vec3 shoulder(vec3 c) {
    vec3 over = max(c - 0.75, 0.0);
    return min(c, vec3(0.75)) + 0.25 * (1.0 - exp(-over * 4.0));
}

// sin(k*theta + ph) from the precomputed harmonic pair (cos k*theta, sin k*theta).
float harm(vec2 cs, float ph) { return cs.y * cos(ph) + cs.x * sin(ph); }

// A shockwave ring b of its own life in (0,1): a sharp leading front and a soft wake, easing out
// from r0 to r1 and fading over the first 2/3 of its life so successive rings never bunch.
float shock(float b, float r, float r0, float r1, float width, float sharp, float wake) {
    if (b <= 0.0 || b >= 1.0)
        return 0.0;
    float va = min(b * 1.5, 1.0);
    float k = 1.0 - va;
    float rr = mix(r0, r1, 1.0 - k * k * k);
    float x = (r - rr) / (width * (1.0 + 1.5 * va));
    float profile = x > 0.0 ? exp(-x * x * sharp) : exp(-x * x * wake);
    return profile * k * k * smoothstep(0.0, 0.08, b);
}

void main() {
    // p: units of half the shorter side, so the quad's inscribed circle is |p| = 1 (y points down).
    float aspect = params.w > 0.001 ? params.w : 1.0;
    vec2 p = (qt_TexCoord0 - 0.5) * 2.0 * vec2(max(aspect, 1.0), max(1.0 / aspect, 1.0));
    float r = length(p);
    vec2 dir = r > 1e-4 ? p / r : vec2(0.0, -1.0);
    float px = max(fwidth(p.x), fwidth(p.y));          // one pixel in p units
    // Avatar sizes: 0 above ~110 px, 1 at 40 px.
    float small = smoothstep(0.018, 0.05, px);
    float orbit = mix(ORBIT, 0.9, small);               // small bodies are larger: give the dial room

    // Angular harmonics of the direction (no atan): cos/sin of 2, 3, 4 and 5 theta.
    vec2 h2 = vec2(dir.x * dir.x - dir.y * dir.y, 2.0 * dir.x * dir.y);
    vec2 h3 = vec2(dir.x * h2.x - dir.y * h2.y, dir.x * h2.y + dir.y * h2.x);
    vec2 h4 = vec2(h2.x * h2.x - h2.y * h2.y, 2.0 * h2.x * h2.y);
    vec2 h5 = vec2(dir.x * h4.x - dir.y * h4.y, dir.x * h4.y + dir.y * h4.x);

    // ---- Phase weights and drivers.
    float msum = dot(mode, vec4(1.0));
    vec4 w = msum > 0.001 ? mode / msum : vec4(0.0, 0.0, 0.0, 1.0);
    float wL = w.x;
    float wT = w.y;
    float wS = w.z;
    float wI = w.w;
    float err = clamp(status.x, 0.0, 1.0);
    float pause = clamp(status.y, 0.0, 1.0);
    float rm = clamp(reduced, 0.0, 1.0);
    float motion = 1.0 - rm;
    float voiced = (wL + wS) * (1.0 - pause);           // thinking and idle ignore the level
    float lv = clamp(level, 0.0, 1.0) * voiced;
    float en = clamp(energy, 0.0, 1.0) * voiced;
    float t = mix(time, 11.0, rm);                      // reduced motion freezes everything on one frame
    float wob = clamp(params.x, 0.0, 1.0);
    float swirl = clamp(params.y, 0.0, 1.0);
    float crispR = clamp(params.z, 0.0, 1.0);
    float calm = clamp(wI + pause, 0.0, 1.0);

    // Slow breath at rest (4.5 s) and a "lub-dub" double beat for errors (2 s).
    float breath = 0.5 - 0.5 * cos(TAU * fract(t / 4.5));
    float eph = fract(t * 0.5);
    float b1 = (eph - 0.10) / 0.045;
    float b2 = (eph - 0.31) / 0.055;
    float lubdub = (exp(-b1 * b1) + 0.75 * exp(-b2 * b2)) * err * motion;

    // ---- Palette. Errors pull every skin toward Theme.danger with its chroma pushed 1.5x and its
    // blue held back, so it reads as an alarm red rather than a pink skin.
    float dl = dot(DANGER, vec3(0.2126, 0.7152, 0.0722));
    vec3 alarm = clamp(vec3(dl) + (DANGER - vec3(dl)) * 1.5, 0.0, 1.0) * vec3(1.0, 1.0, 0.82);
    float et = err * 0.9;
    vec3 cDeep = mix(colorDeep.rgb, vec3(0.26, 0.06, 0.05), et);
    vec3 cCore = mix(colorCore.rgb, alarm * 0.92, et);
    vec3 cGlow = mix(colorGlow.rgb, alarm, et);
    vec3 cSpark = mix(colorSpark.rgb, vec3(1.0, 0.9, 0.87), et);

    // ---- Body radius: tightens while thinking, breathes at rest, inflates with the voice. Small
    // orbs grow up to 1.25x (the glow and rings that the margin is for barely show there), capped
    // so a small portrait keeps a rim of its well.
    float portrait = clamp(status.z, -0.3, 0.4);          // larger body for avatars (idle and speaking)
    float R = min(0.60 * (1.0 + portrait) * (1.0 + 0.25 * small), 0.84) * (1.0 - 0.10 * wT - 0.04 * wI);
    R *= 1.0 + motion * (0.024 * (breath - 0.5) * calm + 0.075 * lv + 0.045 * en + 0.03 * lubdub);

    // ---- Organic edge: a drop that talks. Low harmonics with drifting phases give round lobes
    // (2-3 when speaking, shallower 3-5 when listening); energy turns them, so syllables change
    // the shape and not just the size. A little seamless noise keeps it from looking mechanical.
    float sh = 0.9 * en;
    float roundE = 0.62 * harm(h2, t * W * 44.0 + sh + 0.4) + 0.38 * harm(h3, -t * W * 33.0 - sh + 2.1);
    float crispE = 0.4 * harm(h3, t * W * 102.0 + sh + 1.3) + 0.35 * harm(h4, -t * W * 76.0 - 1.4 * sh)
                 + 0.25 * harm(h5, t * W * 131.0 + 0.8 * sh + 4.0);
    vec2 edrift = vec2(cos(t * W * 44.0), sin(t * W * 33.0)) * 1.7;
    float en1 = snoise(dir * 0.8 + edrift);
    float eshape = mix(roundE, crispE, wL) * 0.85 + 0.3 * en1;
    float amp = 0.008 + 0.006 * wT + wob * (0.03 * lv + 0.032 * en) * mix(1.0, 0.75, wL);
    amp = motion * 0.032 * (1.0 - exp(-amp / 0.032));   // soft limit: never a dented potato
    float edgeR = R * (1.0 + amp * eshape);
    float d = r - edgeR;                                // < 0 inside
    float body = clamp(0.5 - d / px, 0.0, 1.0);

    // Overall intensity per phase.
    float gain = 0.45 * wI + 0.9 * wL + 0.85 * wT + 1.0 * wS;
    gain *= (1.0 - 0.3 * pause) * (1.0 + 0.3 * (breath - 0.5) * calm * motion);
    gain *= 1.0 + (0.35 * small + 2.0 * max(portrait, 0.0)) * calm;   // small and portrait idle orbs show their skin
    float drive = gain * (0.6 + 0.7 * lv + 0.3 * en) + 0.5 * lubdub;
    drive *= 1.0 + 0.3 * small;

    // Thinking comet clock, Kepler-like: faster on one side of the orbit, where its tail stretches.
    float th = TAU * fract(t * 0.42);
    float head = th + 0.32 * sin(th);
    vec2 headDir = vec2(cos(head), sin(head));

    // ---- Voice onsets. Per ring: a light front runs from the hot core to the glass (age 0..0.15),
    // the rim flashes as it arrives, then the shockwave ring leaves the glass.
    float rn = r / edgeR;
    float sweep = 0.0;
    float ping = 0.0;
    float crisp = clamp(crispR + 0.35 * wL - 0.2 * wS, 0.0, 1.0);   // listening crisper, speaking softer
    float rw = mix(0.026, 0.008, crisp) + 0.6 * px;
    float rsh = mix(1.5, 6.0, crisp);
    float rwk = mix(0.3, 1.1, crisp);                   // crisp rings drag a shorter wake
    float rr0 = edgeR * 1.02;
    float rings4 = 0.0;
    for (int k = 0; k < 4; k++) {
        float a = rings[k];
        if (a < 1.0) {
            a = max(a, 0.0);
            // A thin front that thins out as it spreads, so it reads as a wave, not a flash.
            float f = a / 0.15 - rn;
            sweep += exp(-70.0 * f * f) * smoothstep(0.0, 0.02, a) * (1.0 - smoothstep(0.08, 0.18, a)) * (1.0 - a / 0.2);
            float g = (a - 0.15) / 0.05;
            ping += exp(-g * g);
            // Uneven brightness, like light on water: sin(2 theta + phase) without atan.
            float wav = 0.7 + 0.3 * harm(h2, 5.0 * a + 1.7 * float(k));
            rings4 += shock((a - 0.12) / 0.88, r, rr0, 0.95, rw, rsh, rwk) * wav;
        }
    }
    float onsetGate = motion * voiced;
    sweep *= onsetGate;
    ping *= onsetGate;

    // ---- Interior: a dark glass bead filled with glowing plasma.
    vec3 inner = cDeep * 0.3;
    vec2 q = p / edgeR;
    if (rn < 1.0 + 2.0 * px / edgeR) {                  // inside, plus the anti-aliased edge
        float z = sqrt(max(1.0 - rn * rn, 0.0));
        // Lens: content crowds toward the limb as on a sphere. Thinking twists it into a vortex.
        vec2 sq = q / (0.42 + 0.58 * z);
        sq = rot(sq, wT * 1.8 * (1.0 - rn) * (1.0 - rn));
        // Bounded drift paths; rest shrinks them, which slows the flow without a phase jump.
        float flowAmp = 1.0 - 0.45 * calm;
        vec2 cw = vec2(cos(t * W * 24.0), sin(t * W * 19.0)) * 1.6 * flowAmp;
        vec2 cm = vec2(sin(t * W * 16.0), cos(t * W * 13.0)) * 2.2 * flowAmp;
        cw += vec2(cos(t * W * 158.0), sin(t * W * 158.0)) * (0.25 + 0.5 * swirl) * (wT + 0.4 * voiced) * motion;
        // Domain-warped flow: a low-frequency warp folds a two-octave fbm into liquid swirls.
        // At rest the folds are broader and softer, so idle reads as one coherent ember.
        vec2 warp = snoise2(sq * 0.7 + cw);
        vec2 fp = sq * (1.05 - 0.3 * calm) + warp * (0.6 + 0.35 * swirl + 0.3 * en) + cm;
        float n1 = snoise(fp);
        float n2 = snoise(fp * 2.03 + vec2(3.1, 1.7));
        float dens = clamp(0.5 + 0.6 * (0.72 * n1 + 0.28 * n2), 0.0, 1.0);

        // Emissive volume: more glowing matter along the view ray at the center (sqrt z), soft
        // clouds, a broad glow and a tight hot core that flares with the level. The light sits a
        // little above center when lit and centres at rest.
        float calmFx = 1.0 - 0.6 * err;                  // errors read as one clean tint, not texture
        vec2 lc = q - vec2(-0.05, -0.14) * (1.0 - calm);
        float lc2 = dot(lc, lc);
        float glowF = exp(-lc2 * mix(4.2, 2.6, lv) * (1.0 - 0.45 * err));
        // Listening keeps the hot core ~40% lower: the orb is an open aperture, not a lamp.
        float hot = exp(-lc2 * mix(30.0, 15.0, lv)) * (0.3 + 0.6 * lv + 0.35 * en) * (1.0 - 0.4 * wL);
        float vol = mix(sqrt(z), sqrt(sqrt(z)), small);
        float contrast = 0.27 * calmFx * (1.0 - 0.4 * calm) * (1.0 - 0.3 * wL);   // listening: a cleaner lens
        float cloud = 1.0 - contrast + contrast * dens;
        float aperture = mix(1.0, 0.45 + 0.55 * smoothstep(0.15, 0.75, rn), wL);
        float emit = drive * (vol * cloud * (glowF + mix(0.11, 0.12, calm)) * aperture + hot);
        emit += drive * 0.5 * sweep * cloud * (0.3 + 0.7 * vol);   // the front heats the plasma it crosses
        float e = 1.0 - exp(-1.7 * emit);                // filmic shoulder: the core never clips flat
        // Smoked glass at the limb, the skin's deep tone inside; then deep, a saturated midtone
        // (core squared), core, and spark only at the very hottest.
        inner = mix(GLASS, cDeep * (0.32 + 0.2 * dens), vol);
        inner = mix(inner, mix(cCore, cCore * cCore * 1.15, 0.5), smoothstep(0.04, 0.36, e));
        inner = mix(inner, cCore, smoothstep(0.3, 0.6, e));
        inner = mix(inner, mix(cCore, cSpark, 0.5), smoothstep(0.58, 0.86, e));
        inner = mix(inner, cSpark, smoothstep(0.84, 0.98, e));

        // Luminous flow lines along the folds, in the skin's glow color. Only in the mid-tones and
        // toward the limb, never as a shape inside the highlight; broader and fainter when small.
        float ridge = 1.0 - abs(0.9 * n1 + 0.1 * n2);
        float fil = ridge * ridge;
        fil *= fil;
        fil = mix(fil * fil, fil * 0.55, smoothstep(0.005, 0.014, px));
        fil *= smoothstep(0.3, 0.7, dens);               // break closed loops into wisps
        fil *= (1.0 - smoothstep(0.45, 0.75, e)) * (1.0 - clamp(hot * 1.5, 0.0, 1.0));
        inner += cGlow * fil * calmFx * vol * drive * 0.25;

        // Glass. Key light from the top left: a crisp rim and a Fresnel sheen; the refracted key
        // gathers as a soft caustic inside the opposite limb. Listening lights the glass itself.
        float key = max(dot(dir, vec2(-0.55, -0.835)), 0.0);
        float bounce = max(dot(dir, vec2(0.55, 0.835)), 0.0);
        float attentive = 1.0 + 1.2 * wL;
        float fres = (1.0 - z) * (1.0 - z);
        fres *= fres;
        inner += cGlow * fres * (0.05 + 0.4 * key * key + 0.1 * bounce + 0.35 * err) * (0.5 + 0.6 * drive) * attentive;
        float caustic = smoothstep(0.55, 0.92, rn) * (1.0 - smoothstep(0.9, 1.0, rn)) * bounce * bounce;
        inner += mix(cCore, cGlow, 0.5) * caustic * 0.22 * (0.4 + drive);
        float rimW = max(0.028, 1.3 * px / edgeR);
        float rimLine = exp(-max(1.0 - rn, 0.0) / rimW);
        float rimI = (0.12 + 0.9 * key * key * key + 0.3 * bounce * bounce) * (0.55 + 0.45 * lv + 0.5 * en);
        rimI *= (1.0 + 0.9 * small + 1.5 * max(portrait, 0.0)) * (1.0 + 0.45 * wL);
        rimI += 0.8 * ping + err * (0.45 + 0.8 * lubdub);   // onset arrival flash; a lit danger rim
        // The passing comet lights the glass on its side.
        float lit = max(dot(dir, headDir), 0.0);
        lit *= lit;
        lit *= lit * wT;
        rimI += 0.7 * lit;
        inner += cGlow * fres * 0.5 * lit;
        inner = mix(inner, mix(cGlow, cSpark, key), clamp(rimLine * rimI, 0.0, 1.0));
        // A soft reflected crescent just inside the key-lit limb sells the glass.
        float cres = smoothstep(0.72, 0.88, rn) * (1.0 - smoothstep(0.9, 0.985, rn)) * key * key * key * key;
        inner += cSpark * cres * 0.16 * (0.7 + 0.3 * drive);
    }

    // ---- Additive light outside the body: bloom, dial, rings, comet.
    float od = max(d, 0.0);
    float bloomI = gain * (0.14 + 0.08 * wS + 0.5 * lv + 0.3 * en) + 0.35 * lubdub + 0.1 * err;
    bloomI *= 1.0 - 0.7 * wL * small;                   // small and listening: the crisp ring, not a glow
    float bloom = bloomI * (0.6 * exp(-od / (0.025 + 0.03 * lv)) + 0.4 * exp(-od / (0.09 + 0.08 * lv + 0.05 * wS)));
    vec3 add = mix(cCore, cGlow, 0.45) * bloom;

    // Listening: the "open mic" dial on the comet's orbit. Quiet, it is a dotted bezel; as you
    // talk each tick stretches inward like a spectrum bar. Below ~105 px ticks would blur into a
    // soft band that reads like the speaking bloom, so small orbs get one crisp ring instead,
    // brightening and thickening a little with your voice.
    float dial = 0.0;
    if (wL > 0.001) {
        float drv = clamp(0.4 * lv + 0.6 * en, 0.0, 1.0);
        float detail = 1.0 - smoothstep(0.0135, 0.019, px);   // ticks above ~150 px, the ring below ~105 px
        float ring = hairline(abs(r - orbit), (0.5 + 0.3 * drv) * px, px) * (0.55 + 0.3 * drv);
        float ticks = 0.0;
        if (detail > 0.001) {
            float u = atan(dir.y, dir.x) / TAU + 0.5;
            float tt = t * 11.0;                              // 9900 flicker steps per time wrap
            float N = px < 0.0134 ? 72.0 : 48.0;
            float uN = u * N;
            float id = floor(uN);
            float ft = floor(tt);
            float flick = mix(hash12(vec2(id, ft)), hash12(vec2(id, mod(ft + 1.0, 9900.0))), smoothstep(0.0, 1.0, fract(tt)));
            float sv = 0.6 * wnoise(vec2((id + 0.5) * 0.25, tt * 0.7), vec2(N * 0.25, 6930.0)) + 0.4 * flick;
            float len = 0.075 * drv * motion * (0.25 + 0.75 * sv * sv);
            float arc = abs(fract(uN) - 0.5) * TAU / N * r;
            float dr = max(max(r - orbit, orbit - len - r), 0.0);
            float tick = hairline(length(vec2(arc, dr)), 0.55 * px, px);
            float along = clamp((orbit - r) / max(len, 1e-3), 0.0, 1.0);
            ticks = tick * (0.46 + 0.5 * drv) * (1.0 - 0.7 * along * along);
        }
        dial = mix(ring, ticks, detail) * wL * (1.0 - pause) * mix(0.6, 1.0, motion);
    }

    // Sonar rings (inactive under reduced motion), and the error beat: each lub-dub sends a ring.
    float rs = rings4 * onsetGate * mix(0.62, 0.85, crisp) * (0.55 + 0.45 * en);
    float beatRings = shock((eph - 0.08) / 0.45, r, rr0, 0.95, rw, rsh, rwk)
                    + 0.7 * shock((eph - 0.29) / 0.45, r, rr0, 0.95, rw, rsh, rwk);
    rs += beatRings * err * motion * 0.55;
    add += mix(cGlow, cSpark, 0.3) * rs;
    // Reduced motion keeps a still danger ring, so an error never relies on hue alone.
    add += cGlow * hairline(abs(r - orbit), 0.004, px) * 0.4 * err * rm;

    // Thinking: a comet orbits the tightened body; its tail tapers and cools from spark to the
    // skin's light along its length. The faint track is the listening dial's orbit.
    if (wT > 0.001) {
        float speed = 1.0 + 0.32 * cos(th);
        float behind = mod(head - atan(dir.y, dir.x), TAU);   // radians behind the head
        float tl = clamp(1.0 - behind / (2.0 + 0.9 * speed), 0.0, 1.0);
        float aw = mix(0.004, 0.016, tl * tl) + 0.5 * px;
        float ax = (r - orbit) / aw;
        float tail = exp(-ax * ax) * tl * tl * smoothstep(0.0, 0.05, behind);
        vec3 tailCol = mix(cSpark, mix(cCore, cGlow, 0.5), smoothstep(0.0, 1.8, behind));
        vec2 hv = p - orbit * headDir;
        float hd2 = dot(hv, hv);
        float headGlow = exp(-hd2 / (0.0009 + px * px)) + 0.35 * exp(-hd2 / 0.01);
        float track = hairline(abs(r - orbit), 0.0025, px) * 0.12 + exp(-ax * ax * 0.25) * 0.03;
        add += (tailCol * tail * 0.85 + cGlow * track + cSpark * headGlow) * wT;
    }

    // Keep everything inside the quad's inscribed circle (small orbs keep their wider orbit whole).
    add *= 1.0 - smoothstep(mix(0.86, 0.95, small), 1.0, r);
    add += mix(cGlow, cSpark, 0.35) * dial;

    // ---- Composite: opaque body over additive light, then paused desaturation.
    vec3 rgb = inner * body + shoulder(add) * (1.0 - body);
    float luma = dot(rgb, vec3(0.299, 0.587, 0.114));
    rgb = mix(rgb, vec3(luma) * 0.85, pause * 0.9);
    rgb = shoulder(rgb);
    // Valid premultiplied output: light keeps alpha >= rgb, so grabs and layers never blow it out.
    float alpha = max(body, max(rgb.r, max(rgb.g, rgb.b)));
    // One 8-bit step of dither hides banding in the long glow falloff and the dark limb.
    rgb += (hash12(gl_FragCoord.xy) - 0.5) / 255.0 * step(0.002, alpha);
    rgb = clamp(rgb, 0.0, alpha);
    fragColor = vec4(rgb, alpha) * qt_Opacity;
}
