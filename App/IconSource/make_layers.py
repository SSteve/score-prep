#!/usr/bin/env python3
"""Generates the app icon's layers for Icon Composer, plus a flattened preview.

Layers go to Layers/<group>/<layer>.svg on a 1024 x 1024 canvas with no background,
shadows, highlights or transparency: Icon Composer adds those (see README.md).
Run from anywhere: python3 App/IconSource/make_layers.py
"""
import colorsys
import os

HERE = os.path.dirname(os.path.abspath(__file__))
LAYERS = os.path.join(HERE, "Layers")


def hsl(h, s, l):
    r, g, b = colorsys.hls_to_rgb((h % 360) / 360, l / 100, s / 100)
    return "#{:02X}{:02X}{:02X}".format(round(r * 255), round(g * 255), round(b * 255))


# Colours (chosen in the design rounds: "Violet Rich" background, accent 7 "Light").
BG_TOP = hsl(262, 44, 42)
BG_BOTTOM = hsl(272, 44 * 0.98, 18)
ACCENT = hsl(262, 88, 70)  # brackets and line-end dots
INK = "#111111"
CARD = "#FFFFFF"
GRID = "#BCE5F6"  # the mock-ups' #8FD3F0 at 60% on white, made opaque
VIAL = "#A6DB5C"
VIAL_EDGE = "#4D7A1F"
BUBBLE = "#FFFFFF"

# Geometry (1024 canvas).
CARD_X, CARD_Y, CARD_W, CARD_H, CARD_R = 112, 200, 800, 624, 36
STAFF_YS = [372, 442, 512, 582, 652]
STAFF_X1, STAFF_X2 = 182, 842
STAFF_W = 14  # line thickness; thick enough to survive at small sizes
VIAL_CX, VIAL_CY, VIAL_W, VIAL_H = 512, 512, 400, 130  # sits between the 2nd and 4th lines


def svg(body, defs=""):
    d = f"<defs>{defs}</defs>\n" if defs else ""
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">\n{d}{body}\n</svg>\n'


def card():
    return f'<rect x="{CARD_X}" y="{CARD_Y}" width="{CARD_W}" height="{CARD_H}" rx="{CARD_R}" fill="{CARD}"/>'


def grid():
    lines = []
    for k in range(31):
        v = 22 + 35 * k
        if CARD_X < v < CARD_X + CARD_W:
            lines.append(f'<rect x="{v - 1}" y="{CARD_Y}" width="2" height="{CARD_H}"/>')
        if CARD_Y < v < CARD_Y + CARD_H:
            lines.append(f'<rect x="{CARD_X}" y="{v - 1}" width="{CARD_W}" height="2"/>')
    clip = f'<clipPath id="card"><rect x="{CARD_X}" y="{CARD_Y}" width="{CARD_W}" height="{CARD_H}" rx="{CARD_R}"/></clipPath>'
    return f'<g clip-path="url(#card)" fill="{GRID}">{"".join(lines)}</g>', clip


def note(cx, cy, stem):
    rx, ry = 38, 28
    sw = rx * 0.22
    x = cx + rx * 0.88
    return (f'<ellipse cx="{cx}" cy="{cy}" rx="{rx}" ry="{ry}" transform="rotate(-20 {cx} {cy})"/>'
            f'<rect x="{x - sw:.2f}" y="{cy - stem}" width="{sw:.2f}" height="{stem}"/>')


def staff():
    lines = "".join(f'<rect x="{STAFF_X1}" y="{y - STAFF_W / 2}" width="{STAFF_X2 - STAFF_X1}" height="{STAFF_W}" rx="{STAFF_W / 2}"/>' for y in STAFF_YS)
    return f'<g fill="{INK}">{lines}{note(246, 477, 220)}{note(772, 617, 220)}</g>'


def marks():
    x1, y1, x2, y2, length, w = 152, 267, 872, 757, 80, 12
    corners = "".join(
        f'<path d="M {x} {y + dy} L {x} {y} L {x + dx} {y}"/>'
        for x, y, dx, dy in [(x1, y1, length, length), (x2, y1, -length, length),
                             (x1, y2, length, -length), (x2, y2, -length, -length)])
    dots = "".join(f'<circle cx="{x}" cy="{y}" r="11"/>' for y in STAFF_YS for x in (STAFF_X1, STAFF_X2))
    return (f'<g fill="none" stroke="{ACCENT}" stroke-width="{w}" stroke-linecap="round" stroke-linejoin="round">{corners}</g>'
            f'<g fill="{ACCENT}">{dots}</g>')


def vial_body():
    x, y = VIAL_CX - VIAL_W / 2, VIAL_CY - VIAL_H / 2
    return (f'<rect x="{x}" y="{y}" width="{VIAL_W}" height="{VIAL_H}" rx="{VIAL_H / 2}" '
            f'fill="{VIAL}" stroke="{VIAL_EDGE}" stroke-width="7"/>')


def vial_ticks():
    tick = VIAL_H * 0.36 * 1.25
    y = VIAL_CY - VIAL_H / 2
    return "".join(f'<rect x="{VIAL_CX + dx - 2.5:.2f}" y="{y + 4}" width="5" height="{VIAL_H - 8}" fill="{VIAL_EDGE}"/>'
                   for dx in (-tick, tick))


def bubble():
    return (f'<ellipse cx="{VIAL_CX}" cy="{VIAL_CY - VIAL_H * 0.13:.2f}" rx="{VIAL_H * 0.36:.2f}" '
            f'ry="{VIAL_H * 0.22:.2f}" fill="{BUBBLE}"/>')


grid_body, grid_clip = grid()
groups = {
    "1-Card": [("1-Card", card(), ""), ("2-Grid", grid_body, grid_clip)],
    "2-Staff": [("1-Staff", staff(), ""), ("2-Marks", marks(), "")],
    "3-Vial": [("1-Body", vial_body(), ""), ("2-Ticks", vial_ticks(), ""), ("3-Bubble", bubble(), "")],
}

for group, layers in groups.items():
    folder = os.path.join(LAYERS, group)
    os.makedirs(folder, exist_ok=True)
    for name, body, defs in layers:
        with open(os.path.join(folder, name + ".svg"), "w") as f:
            f.write(svg(body, defs))

# Flattened preview (not for import): background gradient, mask and all layers, no glass effects.
all_defs = (f'<linearGradient id="bg" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{BG_TOP}"/>'
            f'<stop offset="1" stop-color="{BG_BOTTOM}"/></linearGradient>'
            '<clipPath id="mask"><rect width="1024" height="1024" rx="230"/></clipPath>' + grid_clip)
all_body = '<g clip-path="url(#mask)"><rect width="1024" height="1024" fill="url(#bg)"/>' + "".join(
    body for layers in groups.values() for _, body, _ in layers) + "</g>"
with open(os.path.join(HERE, "preview.svg"), "w") as f:
    f.write(svg(all_body, all_defs))

print(f"background gradient {BG_TOP} -> {BG_BOTTOM}; accent {ACCENT}")
