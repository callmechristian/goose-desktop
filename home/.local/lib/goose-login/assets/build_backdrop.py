#!/usr/bin/env python3
"""The Monument backdrop: Theme.bg with one faint, warm (Ember) glow behind the mark.

One picture, 2560 x 1440, shown centred and unscaled on every screen: the lock screen places it at
(cx - 1280, cy - 720) over a Theme.bg fill. A 1920 x 1080 panel
therefore sees exactly the middle of it, and a larger screen meets its edges without a seam: the glow
fades to exactly Theme.bg well inside the picture, so all four edges are exactly #0B0C0D.

- Glow: Theme.accent (#D98B5F) mixed into Theme.bg, peak 5% at the mark box's centre
  (cx, cy + glowCentreY; MonumentLayout.js), falloff exp(-2.4 d^2) with
  d = sqrt(dx^2 + (1.08 dy)^2) / 620, times a smoothstep taper from 0.55 to 1.0 of an ellipse
  with radii 1150 x 600, so it is exactly Theme.bg outside that ellipse.
- Triangular +-1 LSB dither (a fixed seed, so a rebuild gives the same picture) keeps the shallow
  gradient from banding.

    python3 build_backdrop.py [--out FILE] [--strength 0.05]
"""
import argparse
import json
from pathlib import Path
import re

import numpy as np
from PIL import Image

HERE = Path(__file__).resolve().parent
LAYOUT = HERE.parent / 'MonumentLayout.js'
BG = np.array([0x0B, 0x0C, 0x0D], float)        # Theme.bg
ACCENT = np.array([0xD9, 0x8B, 0x5F], float)    # Theme.accent
GLOW_R = 620                                    # gaussian radius (px)
TAPER_RX, TAPER_RY = 1150, 600                  # the glow is exactly 0 outside this ellipse


def layout():
    text = LAYOUT.read_text()
    match = re.search(r'/\* LAYOUT-BEGIN \*/(.*?)/\* LAYOUT-END \*/', text, re.S)
    if not match:
        raise SystemExit('MonumentLayout.js has no LAYOUT block')
    return json.loads(match.group(1))


def render(strength=0.05, seed=7):
    spec = layout()
    w, h = spec['backdropWidth'], spec['backdropHeight']
    y, x = np.mgrid[0:h, 0:w].astype(float)
    cx, cy = w // 2, h // 2 + spec['glowCentreY']
    d2 = ((x - cx) ** 2 + ((y - cy) * 1.08) ** 2) / GLOW_R ** 2   # a touch wider than tall
    f = np.exp(-2.4 * d2)
    # Compact support: exactly zero outside an ellipse that fits inside the picture, so every edge
    # pixel is Theme.bg and a bigger screen's fill colour meets it.
    dt = np.sqrt(((x - cx) / TAPER_RX) ** 2 + ((y - cy) / TAPER_RY) ** 2)
    u = np.clip((dt - 0.55) / 0.45, 0, 1)
    f = f * (1 - u * u * (3 - 2 * u))
    img = BG + (ACCENT - BG) * (strength * f)[..., None]
    rng = np.random.default_rng(seed)
    tri = rng.random((h, w, 1)) - rng.random((h, w, 1))          # triangular, -1..1
    frac = np.abs(img - np.round(img)) > 1e-6
    img = np.where(frac, img + tri * 0.5, img)
    return np.clip(np.round(img), 0, 255).astype(np.uint8)


def edges_are_bg(pixels):
    bg = BG.astype(np.uint8)
    return bool((pixels[0] == bg).all() and (pixels[-1] == bg).all()
                and (pixels[:, 0] == bg).all() and (pixels[:, -1] == bg).all())


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--out', type=Path, default=HERE / 'backdrop-2560x1440.png')
    parser.add_argument('--strength', type=float, default=0.05)
    args = parser.parse_args()
    pixels = render(args.strength)
    if not edges_are_bg(pixels):
        raise SystemExit('the edges are not Theme.bg')
    Image.fromarray(pixels, 'RGB').save(args.out, optimize=True)
    spec = layout()
    print(args.out, pixels.shape[1], 'x', pixels.shape[0], 'edges = #0B0C0D, glow peak',
          '#%02X%02X%02X' % tuple(pixels[pixels.shape[0] // 2 + spec['glowCentreY'], pixels.shape[1] // 2]))


if __name__ == '__main__':
    main()
