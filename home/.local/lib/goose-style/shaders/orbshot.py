#!/usr/bin/env python3
"""Render a Qt ShaderEffect fragment shader headlessly on the GPU (EGL), no window.

Needs moderngl, numpy and Pillow, e.g. in a private venv:
    python3 -m venv ~/.cache/goose-orbshot
    ~/.cache/goose-orbshot/bin/pip install moderngl numpy pillow
    ~/.cache/goose-orbshot/bin/python orbshot.py voice_orb.frag --out orb.png ...

The shader is the same GLSL 440 file you compile with
`/usr/lib/qt6/bin/qsb --glsl "100 es,120,150" --hlsl 50 --msl 12 -o X.frag.qsb X.frag`.
It must declare `layout(location = 0) in vec2 qt_TexCoord0;`,
`layout(location = 0) out vec4 fragColor;` and one
`layout(std140, binding = 0) uniform buf { mat4 qt_Matrix; float qt_Opacity; ... };`
with float / int / vec2 / vec3 / vec4 members (Qt's convention). Output is
premultiplied alpha composited over --bg, like Qt Quick.

    orbshot.py SHADER.frag --out sheet.png --size 220 \
        --frame '{"time":0.5,"level":0.8,"phase":1}' --frame '{"time":1.0,"level":0.2}' \
        [--cols 4] [--bg "#0b0c0d"] [--label]
    orbshot.py SHADER.frag --out strip.png --size 160 --sweep time 0 2 12 --base '{"level":0.6}'
    orbshot.py SHADER.frag --out anim.gif --size 200 --sweep time 0 3 45 --gif

Colors in uniforms can be given as "#rrggbb" strings for vec3/vec4 members.
Uniforms left out of a frame are zero (qt_Opacity is 1); a number given for a
vector member fills every component.
"""
import argparse
import json
import re
import struct
import sys
from pathlib import Path

import moderngl
import numpy as np
from PIL import Image, ImageDraw

VERT = """#version 430
layout(location = 0) in vec2 pos;
layout(location = 0) out vec2 qt_TexCoord0;
void main() {
    // Qt's texture coordinates run top-left (0,0) to bottom-right (1,1).
    qt_TexCoord0 = vec2(pos.x * 0.5 + 0.5, 0.5 - pos.y * 0.5);
    gl_Position = vec4(pos, 0.0, 1.0);
}
"""
SIZES = {"float": (4, 4, 1), "int": (4, 4, 1), "vec2": (8, 8, 2), "vec3": (16, 12, 3), "vec4": (16, 16, 4), "mat4": (16, 64, 16)}


def parse_block(src):
    m = re.search(r"uniform\s+\w+\s*\{(.*?)\}\s*;", src, re.S)
    if not m:
        raise SystemExit("no uniform block")
    members = []
    # Strip comments first: a ';' inside a comment must not split a member.
    body = re.sub(r"//[^\n]*", "", m.group(1))
    for line in body.split(";"):
        line = line.strip()
        if not line:
            continue
        parts = line.split()
        typ, names = parts[0], " ".join(parts[1:])
        for name in names.split(","):
            members.append((typ, name.strip()))
    return members


def hexcolor(v, n):
    if isinstance(v, str) and v.startswith("#"):
        h = v[1:]
        rgb = [int(h[i:i + 2], 16) / 255 for i in (0, 2, 4)]
        a = int(h[6:8], 16) / 255 if len(h) == 8 else 1.0
        return (rgb + [a])[:n]
    return v


def pack(members, values):
    buf = bytearray()
    for typ, name in members:
        align, size, count = SIZES[typ]
        while len(buf) % align:
            buf += b"\0"
        if typ == "mat4":
            buf += struct.pack("16f", *np.eye(4, dtype="f4").flatten())
            continue
        v = values.get(name, 1.0 if name == "qt_Opacity" else 0)
        v = hexcolor(v, count)
        if typ == "int":
            buf += struct.pack("i", int(v))
        elif count == 1:
            buf += struct.pack("f", float(v))
        else:
            v = [v] * count if isinstance(v, (int, float)) else list(v) + [0.0] * (count - len(v))
            buf += struct.pack(f"{count}f", *[float(x) for x in v[:count]])
    while len(buf) % 16:
        buf += b"\0"
    return bytes(buf)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("shader")
    p.add_argument("--out", required=True)
    p.add_argument("--size", default="200", help="N or WxH")
    p.add_argument("--frame", action="append", default=[], help="JSON uniform values")
    p.add_argument("--base", default="{}", help="JSON values shared by all frames")
    p.add_argument("--sweep", nargs=4, metavar=("NAME", "FROM", "TO", "N"))
    p.add_argument("--cols", type=int)
    p.add_argument("--bg", default="#0b0c0d")
    p.add_argument("--label", action="store_true")
    p.add_argument("--gif", action="store_true")
    p.add_argument("--fps", type=int, default=30)
    a = p.parse_args()

    src = Path(a.shader).read_text()
    members = parse_block(src)
    gl_src = re.sub(r"#version[ \t]+\d+([ \t]+es)?", "#version 430", src, count=1)
    w, h = (int(x) for x in (a.size.split("x") if "x" in a.size else (a.size, a.size)))

    ctx = moderngl.create_standalone_context(backend="egl", require=430)
    prog = ctx.program(vertex_shader=VERT, fragment_shader=gl_src)
    vbo = ctx.buffer(np.array([-1, -1, 1, -1, -1, 1, 1, 1], dtype="f4").tobytes())
    vao = ctx.vertex_array(prog, [(vbo, "2f", "pos")])
    ubo = ctx.buffer(reserve=4096)
    fbo = ctx.simple_framebuffer((w, h), components=4)
    bg = np.array([int(a.bg[i:i + 2], 16) / 255 for i in (1, 3, 5)], dtype="f4")

    base = json.loads(a.base)
    frames = [dict(base, **json.loads(f)) for f in a.frame]
    if a.sweep:
        name, lo, hi, n = a.sweep[0], float(a.sweep[1]), float(a.sweep[2]), int(a.sweep[3])
        frames += [dict(base, **{name: lo + (hi - lo) * i / max(1, n - 1)}) for i in range(n)]
    if not frames:
        frames = [base]

    images = []
    for values in frames:
        data = pack(members, values)
        ubo.write(data.ljust(4096, b"\0"))
        ubo.bind_to_uniform_block(0)
        fbo.use()
        fbo.clear(0, 0, 0, 0)
        vao.render(moderngl.TRIANGLE_STRIP)
        rgba = np.frombuffer(fbo.read(components=4, dtype="f4"), dtype="f4").reshape(h, w, 4)
        rgba = np.flipud(rgba)
        color = rgba[..., :3] + bg * (1 - np.clip(rgba[..., 3:4], 0, 1))  # premultiplied over
        img = Image.fromarray((np.clip(color, 0, 1) * 255 + 0.5).astype("u1"), "RGB")
        if a.label:
            d = ImageDraw.Draw(img)
            d.text((6, 4), " ".join(f"{k}={v}" for k, v in values.items() if k not in ("qt_Opacity",))[:60], fill=(150, 156, 152))
        images.append(img)

    out = Path(a.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    if a.gif:
        images[0].save(out, save_all=True, append_images=images[1:], duration=int(1000 / a.fps), loop=0)
    else:
        cols = a.cols or len(images)
        rows = (len(images) + cols - 1) // cols
        sheet = Image.new("RGB", (cols * w + (cols - 1) * 6, rows * h + (rows - 1) * 6), (40, 43, 46))
        for i, im in enumerate(images):
            sheet.paste(im, ((i % cols) * (w + 6), (i // cols) * (h + 6)))
        sheet.save(out)
    print("ok", out, len(images), "frame(s)")


if __name__ == "__main__":
    main()
