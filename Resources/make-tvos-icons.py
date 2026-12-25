#!/usr/bin/env python3
"""Draws the Apple TV app icon and Top Shelf images into tvOS/Assets.xcassets.

Same mark as make-icon.swift, split into the layers tvOS needs for its parallax effect:
gradient at the back, broadcast arcs in the middle, play triangle in front.
Needs Pillow:  python3 -m pip install pillow && python3 Resources/make-tvos-icons.py
"""
import json
import math
import shutil
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parent.parent / "tvOS" / "Assets.xcassets"
STOPS = [(0.0, (37, 60, 214)), (0.55, (126, 34, 206)), (1.0, (190, 24, 160))]
INFO = {"author": "xcode", "version": 1}


def background(w, h):
    """Diagonal gradient, top left to bottom right. Drawn small: it has no detail to lose."""
    sw, sh = max(w // 8, 2), max(h // 8, 2)
    img = Image.new("RGB", (sw, sh))
    px = img.load()
    for y in range(sh):
        for x in range(sw):
            t = (x / (sw - 1) * w * w + y / (sh - 1) * h * h) / (w * w + h * h)
            (t0, a), (t1, b) = (STOPS[0], STOPS[1]) if t <= STOPS[1][0] else (STOPS[1], STOPS[2])
            k = (t - t0) / (t1 - t0)
            px[x, y] = tuple(round(p + (q - p) * k) for p, q in zip(a, b))
    return img.resize((w, h), Image.BICUBIC)


def triangle(cx, cy, r):
    return [(cx + r, cy), (cx - r * 0.55, cy - r * 0.9), (cx - r * 0.55, cy + r * 0.9)]


def mark(w, h, layer):
    """The arcs or the play triangle, sized from the height and centred. 2x supersampled."""
    W, H = w * 2, h * 2
    unit = H / 824  # the Mac icon's artwork is 824 units tall
    cx, cy = W / 2 + 20 * unit, H / 2
    alpha = Image.new("L", (W, H), 0)
    d = ImageDraw.Draw(alpha)
    if layer == "front":
        d.polygon(triangle(cx, cy, 205 * unit), fill=255)
        shadow = Image.new("L", (W, H), 0)
        ImageDraw.Draw(shadow).polygon(triangle(cx, cy + 14 * unit, 205 * unit), fill=90)
        shadow = shadow.resize((w // 2, h // 2)).filter(ImageFilter.GaussianBlur(5 * unit)).resize((w, h))
        out = Image.merge("RGBA", [Image.new("L", (w, h), 0)] * 3 + [shadow])
        white = Image.new("RGBA", (w, h), (255, 255, 255, 0))
        white.putalpha(alpha.resize((w, h), Image.LANCZOS))
        return Image.alpha_composite(out, white)
    ox, oy = cx - 347 * unit, cy + 312 * unit
    for radius in (230, 350, 470):
        r, half = radius * unit, 17 * unit
        d.arc([ox - r - half, oy - r - half, ox + r + half, oy + r + half],
              -math.degrees(math.pi * 0.55), -math.degrees(math.pi * 0.17), fill=77, width=round(half * 2))
        for angle in (0.17, 0.55):
            ex, ey = ox + r * math.cos(math.pi * angle), oy - r * math.sin(math.pi * angle)
            d.ellipse([ex - half, ey - half, ex + half, ey + half], fill=77)
    d.ellipse([ox - 40 * unit, oy - 40 * unit, ox + 40 * unit, oy + 40 * unit], fill=235)
    d.polygon(triangle(cx, cy, 255 * unit), fill=0)
    white = Image.new("RGBA", (w, h), (255, 255, 255, 0))
    white.putalpha(alpha.resize((w, h), Image.LANCZOS))
    return white


def write_json(folder, body):
    folder.mkdir(parents=True, exist_ok=True)
    (folder / "Contents.json").write_text(json.dumps({**body, "info": INFO}, indent=2) + "\n")


def image_set(folder, sizes, draw):
    images = []
    folder.mkdir(parents=True, exist_ok=True)
    for scale, (w, h) in sizes.items():
        name = f"image@{scale}.png"
        draw(w, h).save(folder / name)
        images.append({"filename": name, "idiom": "tv", "scale": scale})
    write_json(folder, {"images": images})


def icon_stack(folder, sizes):
    layers = {"Front": lambda w, h: mark(w, h, "front"),
              "Middle": lambda w, h: mark(w, h, "middle"),
              "Back": background}
    write_json(folder, {"layers": [{"filename": f"{n}.imagestacklayer"} for n in layers]})
    for name, draw in layers.items():
        layer = folder / f"{name}.imagestacklayer"
        write_json(layer, {})
        image_set(layer / "Content.imageset", sizes, draw)


def shelf(w, h):
    img = background(w, h).convert("RGBA")
    img.alpha_composite(mark(w, h, "middle"))
    img.alpha_composite(mark(w, h, "front"))
    return img.convert("RGB")


brand = ROOT / "App Icon & Top Shelf Image.brandassets"
shutil.rmtree(brand, ignore_errors=True)
write_json(ROOT, {})
icon_stack(brand / "App Icon.imagestack", {"1x": (400, 240), "2x": (800, 480)})
icon_stack(brand / "App Icon - App Store.imagestack", {"1x": (1280, 768)})
image_set(brand / "Top Shelf Image.imageset", {"1x": (1920, 720), "2x": (3840, 1440)}, shelf)
image_set(brand / "Top Shelf Image Wide.imageset", {"1x": (2320, 720), "2x": (4640, 1440)}, shelf)
write_json(brand, {"assets": [
    {"filename": "App Icon - App Store.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "1280x768"},
    {"filename": "App Icon.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "400x240"},
    {"filename": "Top Shelf Image Wide.imageset", "idiom": "tv", "role": "top-shelf-image-wide", "size": "2320x720"},
    {"filename": "Top Shelf Image.imageset", "idiom": "tv", "role": "top-shelf-image", "size": "1920x720"},
]})
print(f"wrote {brand}")
