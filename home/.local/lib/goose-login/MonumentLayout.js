.pragma library
// GoOSe "Monument": the one layout of the lock screen. Every number is px at interface scale 1, measured from the screen centre
// (cx, cy) = (floor(width / 2), floor(height / 2)); multiply by the interface scale
// (GooseMetrics.px in QML). All positions are whole pixels. A row or a line of text is centred
// with x = cx - floor(w / 2), w its whole-pixel width (Math.floor), so any renderer that follows
// these numbers lands on the same pixels.
//
// The block between the LAYOUT markers is plain JSON so tools can read it (Python json.loads):
// double quotes, no comments, no trailing commas.
//
//   mark      the 240 px goose (warm white, Ember bill, stroke 1.5 units); the box spans
//             markTop .. markTop + 240 and the feet end on the centre line
//   line      the account name, or what the machine is doing ("Shutting down"), 24 px high
//   field     the password field 320 x 40; inside it the dots (10 px, pitch 16, from x 12, y 15,
//             at most 16 shown), the caret (1 x 17 at x 12 + 16 n, y 12) and the submit button
//             (28 px at 286, 6; its spinner is 16 px)
//   message   a fixed 20 px slot, 12 px under the field, one line: a 16 px icon, an 8 px gap and
//             fontBody text; it fades and never moves anything else
//   spinner   a 28 px activity in the field slot (38 frames per 760 ms turn)
//   giant     screens without the pointer: one faint mark, box 0.8 x the screen height, opacity
//             0.045, offset (giantShiftX, giantShiftY) units x box / 24 so the visible goose is centred
//   corner    login and lock only: clock and date bottom left, power (and battery) bottom right.
//             The clock's ink and the power glyph's ink are cornerInk (32) from their side edge;
//             the power glyph's ink is cornerInk from the bottom too (its 40 px button sits
//             powerRight / powerBottom from the edges: the 20 px glyph's ink ends 11.8 px inside
//             the button's right edge and 10.9 px above its bottom), and the clock block (the
//             time's figure top to the date's baseline) is centred on the button.
//   motion    ms at "subtle"; "reduced" halves durations (Theme.motionScale), "off" makes
//             everything instant. Frames are 20 ms (50 Hz). The
//             pointer hand-off: dwell 120, then the condense (240) with the card fading in over
//             cardInMs (110, durFast) from cardInDelayMs (150), when the shrinking legs are clear
//             of the name: 380 ms in all.
//   shake     the wrong-password shake, one integer offset (px) per 20 ms frame, 300 ms:
//             keyframes -8, +7, -4, +2, 0 at frames 3, 6, 9, 12, 15, linear between.
//             "reduced" is the same at half amplitude (rounded toward zero); "off" has none.
var layout = /* LAYOUT-BEGIN */ {
    "version": 1,
    "markSize": 240,
    "markStroke": 1.5,
    "markTop": -228,
    "lineTop": 30,
    "lineHeight": 24,
    "fieldWidth": 320,
    "fieldHeight": 40,
    "fieldTop": 70,
    "textLeft": 12,
    "dotSize": 10,
    "dotPitch": 16,
    "dotTop": 15,
    "maxDots": 16,
    "caretWidth": 1,
    "caretHeight": 17,
    "caretTop": 12,
    "submitSize": 28,
    "submitLeft": 286,
    "submitTop": 6,
    "submitSpinnerSize": 16,
    "messageTop": 122,
    "messageHeight": 20,
    "messageIcon": 16,
    "messageGap": 8,
    "messageMaxWidth": 640,
    "cueIcon": 16,
    "cueGap": 8,
    "spinnerSize": 28,
    "spinnerTop": 76,
    "spinnerFrames": 38,
    "spinnerTurnMs": 760,
    "giantFraction": 0.8,
    "giantOpacity": 0.045,
    "giantShiftX": -0.075,
    "giantShiftY": -0.25,
    "backdropWidth": 2560,
    "backdropHeight": 1440,
    "glowCentreY": -108,
    "cornerInk": 32,
    "powerSize": 40,
    "powerRight": 20,
    "powerBottom": 21,
    "batteryGap": 12,
    "batteryIconGap": 6,
    "clockGap": 2,
    "riseLength": 6,
    "motion": {
        "dwellMs": 120,
        "condenseMs": 240,
        "cardInDelayMs": 150,
        "cardInMs": 110,
        "cardOutMs": 110,
        "growDelayMs": 50,
        "growMs": 240,
        "introMs": 240,
        "messageFadeMs": 110,
        "caretBlinkMs": 530,
        "frameMs": 20,
        "spinnerDelayMs": 600,
        "spinnerFadeMs": 240,
        "groupFadeMs": 160,
        "stalledMs": 30000,
        "markIntroMs": 320
    },
    "shake": {
        "subtle": [-3, -5, -8, -3, 2, 7, 3, 0, -4, -2, 0, 2, 1, 1, 0],
        "reduced": [-1, -2, -4, -1, 1, 3, 1, 0, -2, -1, 0, 1, 0, 0, 0],
        "off": []
    }
} /* LAYOUT-END */;

// ---- Shorthands (scale 1).
var markSize = layout.markSize
var markStroke = layout.markStroke
var markTop = layout.markTop
var lineTop = layout.lineTop
var lineHeight = layout.lineHeight
var fieldWidth = layout.fieldWidth
var fieldHeight = layout.fieldHeight
var fieldTop = layout.fieldTop
var messageTop = layout.messageTop
var messageHeight = layout.messageHeight
var motion = layout.motion

// A row of whole-pixel width w, centred on cx.
function centre(cx, w) {
    return cx - Math.floor(w / 2)
}

// Interpolation that lands exactly on its ends (no 0.9999999 scale at rest).
function mix(a, b, t) {
    return t <= 0 ? a : t >= 1 ? b : a + (b - a) * t
}

// The faint giant on a screen without the pointer: {size, x, y} for a screen of this size.
function giant(width, height) {
    const size = Math.round(height * layout.giantFraction)
    const cx = Math.floor(width / 2)
    const cy = Math.floor(height / 2)
    return {
        size: size,
        x: Math.round(cx - size / 2 + size * layout.giantShiftX / 24),
        y: Math.round(cy - size / 2 + size * layout.giantShiftY / 24)
    }
}

// The shake for a motion mode ("subtle" | "reduced" | "off"): offsets per 20 ms frame.
function shakeFrames(mode) {
    return (layout.shake[mode] || layout.shake.subtle).slice()
}
