#!/usr/bin/env python3
# mailfilter-installer-panes-v1.py | Render combined Welcome/ReadMe/Conclusion Installer pane preview PNG for Kurt's approval | v1 | 2026-11-30
# Usage: python3 mailfilter-installer-panes-v1.py <pages_dir> <bg_light.png> <out_combined.png>

import atexit
import base64
import os
import struct
import subprocess
import sys
import tempfile
import time

START = time.time()
print(f"started {time.strftime('%H:%M:%S')} mailfilter-installer-panes-v1.py")


def finish():
    elapsed_min = int((time.time() - START) / 60)
    print(f"finished {time.strftime('%H:%M:%S')} (total {elapsed_min} min)")


atexit.register(finish)

PAGES_DIR, BG_LIGHT, OUT_PNG = sys.argv[1:4]

STEPS = ["Introduction", "Read Me", "Destination Select", "Installation Type", "Installation", "Summary"]
PANES = [
    ("welcome", "Introduction", "Welcome to the MailFilter Installer"),
    ("readme", "Read Me", "Important Information"),
    ("conclusion", "Summary", "The installation was completed successfully."),
]


def b64(path):
    with open(path, "rb") as f:
        return base64.b64encode(f.read()).decode()


def png_size(path):
    with open(path, "rb") as f:
        d = f.read(24)
    return struct.unpack(">II", d[16:24])


def draw_pane(x0, y0, key, step, head, bg_b64):
    page = os.path.join(PAGES_DIR, f"{key}.png")
    pw, ph = png_size(page)
    scale = 420.0 / pw
    full_h = ph * scale
    W, H = 660, 480
    BX, BY, BW, BH = 214, 66, 422, 330
    bg, fg, sec, box, bord = "#ececec", "#1d1d1f", "#6e6e73", "#ffffff", "#c8c8cc"

    s = [
        f'<g transform="translate({x0},{y0})">',
        f'<rect width="{W}" height="{H}" rx="10" fill="{bg}" stroke="{bord}"/>',
        f'<circle cx="18" cy="15" r="6" fill="#ff5f57"/><circle cx="38" cy="15" r="6" fill="#febc2e"/><circle cx="58" cy="15" r="6" fill="#c7c7cc"/>',
        f'<text x="{W/2}" y="20" text-anchor="middle" font-size="13" font-weight="600" fill="{fg}">Install MailFilter</text>',
        f'<image x="0" y="{H-170}" width="170" height="170" xlink:href="data:image/png;base64,{bg_b64}"/>',
        f'<text x="{BX}" y="52" font-size="15" font-weight="700" fill="{fg}">{head}</text>',
    ]
    for i, t in enumerate(STEPS):
        cur = t == step
        y = 76 + i * 26
        s.append(
            f'<circle cx="30" cy="{y-4}" r="4" fill="{"#0a84ff" if cur else sec}"/>'
            f'<text x="44" y="{y}" font-size="13" font-weight="{"700" if cur else "400"}" fill="{fg if cur else sec}">{t}</text>'
        )
    cid = f"clip_{key}"
    s.append(f'<clipPath id="{cid}"><rect x="{BX}" y="{BY}" width="{BW}" height="{BH}" rx="4"/></clipPath>')
    s.append(f'<rect x="{BX}" y="{BY}" width="{BW}" height="{BH}" rx="4" fill="{box}" stroke="{bord}"/>')
    s.append(f'<g clip-path="url(#{cid})"><image x="{BX+1}" y="{BY+8}" width="420" height="{full_h:.0f}" xlink:href="data:image/png;base64,{b64(page)}"/></g>')
    if full_h > BH - 8:
        th = BH * (BH / full_h)
        s.append(f'<rect x="{BX+BW-8}" y="{BY+4}" width="5" height="{th:.0f}" rx="2.5" fill="{sec}" opacity="0.6"/>')
    for x, t, prim in ((W - 216, "Go Back", False), (W - 112, "Continue" if key != "conclusion" else "Close", True)):
        s.append(
            f'<rect x="{x}" y="{H-50}" width="96" height="28" rx="6" fill="{"#0a84ff" if prim else box}" stroke="{bord}"/>'
            f'<text x="{x+48}" y="{H-31}" text-anchor="middle" font-size="13" fill="{"#fff" if prim else fg}">{t}</text>'
        )
    s.append("</g>")
    return "\n".join(s)


def main():
    bg_b64 = b64(BG_LIGHT)
    total_w = 24 + 660 * 3 + 24 * 2 + 24
    total_h = 540
    parts = [
        f'<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="{total_w}" height="{total_h}" font-family="Helvetica Neue">',
        f'<rect width="{total_w}" height="{total_h}" fill="#d6dae2"/>',
        f'<text x="{total_w/2}" y="26" text-anchor="middle" font-size="14" font-weight="700" fill="#1d1d1f">MailFilter Installer Panes (Welcome · Read Me · Summary)</text>',
    ]
    x = 24
    for key, step, head in PANES:
        parts.append(draw_pane(x, 40, key, step, head, bg_b64))
        x += 660 + 24
    parts.append("</svg>")

    tmp = tempfile.mkdtemp(prefix="mfpanes-")
    svg_path = os.path.join(tmp, "panes.svg")
    with open(svg_path, "w", encoding="utf-8") as f:
        f.write("\n".join(parts))
    subprocess.run(["/opt/homebrew/bin/rsvg-convert", "-z", "1.5", "-o", OUT_PNG, svg_path], check=True)
    os.remove(svg_path)
    print(f"wrote {OUT_PNG}")


if __name__ == "__main__":
    main()
