#!/usr/bin/env python3
"""Regenerate the placeholder app icons and splash screens of the native projects from public/icon-512.png
(the GDXora logo, dark background). Run from the repository root: python3 mobile/scripts/gen-assets.py
Needs Pillow. Replace public/icon-512.png (or this script) when a final store icon exists."""
import glob
import os
from PIL import Image, ImageDraw

BG = (17, 17, 17, 255)
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
logo = Image.open(os.path.join(ROOT, "public", "icon-512.png")).convert("RGBA")
RES = os.path.join(ROOT, "mobile", "android", "app", "src", "main", "res")


def square(size, scale=1.0):
    img = Image.new("RGBA", (size, size), BG)
    s = max(1, int(size * scale))
    img.alpha_composite(logo.resize((s, s), Image.LANCZOS), ((size - s) // 2, (size - s) // 2))
    return img


def splash(w, h):
    img = Image.new("RGBA", (w, h), BG)
    s = int(min(w, h) * 0.32)
    img.alpha_composite(logo.resize((s, s), Image.LANCZOS), ((w - s) // 2, (h - s) // 2))
    return img


# Android launcher icons (legacy square + round) and adaptive foreground (logo inside the 66 % safe zone)
for dpi, px in {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}.items():
    d = os.path.join(RES, f"mipmap-{dpi}")
    square(px).convert("RGB").save(os.path.join(d, "ic_launcher.png"))
    rnd = square(px)
    mask = Image.new("L", (px, px), 0)
    ImageDraw.Draw(mask).ellipse((0, 0, px - 1, px - 1), fill=255)
    rnd.putalpha(mask)
    rnd.save(os.path.join(d, "ic_launcher_round.png"))
    fg = int(px * 108 / 48)
    square(fg, 0.62).save(os.path.join(d, "ic_launcher_foreground.png"))

# Android splash images (keep each file's size)
for f in glob.glob(os.path.join(RES, "drawable*", "splash.png")):
    w, h = Image.open(f).size
    splash(w, h).convert("RGB").save(f)

# iOS app icon (1024, no alpha) and splash
IOS = os.path.join(ROOT, "mobile", "ios", "App", "App", "Assets.xcassets")
square(1024).convert("RGB").save(os.path.join(IOS, "AppIcon.appiconset", "AppIcon-512@2x.png"))
for f in glob.glob(os.path.join(IOS, "Splash.imageset", "*.png")):
    w, h = Image.open(f).size
    splash(w, h).convert("RGB").save(f)
print("icons and splash screens regenerated")
