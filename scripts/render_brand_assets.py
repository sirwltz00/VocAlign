#!/usr/bin/env python3
"""Render VocAlign's SVG brand artwork into production PNG sizes.

Install the optional renderer dependency with: python -m pip install cairosvg pillow
Then run: python scripts/render_brand_assets.py
The APK and Linux builds consume the committed PNG outputs; they do not need CairoSVG.
"""
from __future__ import annotations

import io
import pathlib
import xml.etree.ElementTree as ET

import cairosvg
from PIL import Image, ImageDraw

ROOT = pathlib.Path(__file__).resolve().parents[1]
MARK = ROOT / "assets/brand/vocalign-mark.svg"
WORDMARK = ROOT / "assets/brand/vocalign-wordmark.svg"
RENDERS = ROOT / "assets/brand/renders"

MARK_SIZES = (16, 20, 24, 28, 32, 36, 40, 48, 56, 64, 72, 80, 96, 108, 128, 144, 160, 192, 216, 256, 288, 320, 384, 432, 512, 640, 768, 1024, 1536, 2048)
ANDROID_SIZES = {
    "mipmap-ldpi": 36,
    "mipmap-mdpi": 48,
    "mipmap-hdpi": 72,
    "mipmap-xhdpi": 96,
    "mipmap-xxhdpi": 144,
    "mipmap-xxxhdpi": 192,
}


def render(svg: pathlib.Path, width: int, height: int) -> bytes:
    return cairosvg.svg2png(url=str(svg), output_width=width, output_height=height)


def main() -> None:
    RENDERS.mkdir(parents=True, exist_ok=True)
    for size in MARK_SIZES:
        (RENDERS / f"vocalign-mark-{size}.png").write_bytes(render(MARK, size, size))

    variants = {1: 128, 2: 256, 3: 384, 4: 512}
    (ROOT / "assets/brand/vocalign-mark.png").write_bytes(render(MARK, variants[1], variants[1]))
    for scale, size in variants.items():
        if scale == 1:
            continue
        folder = ROOT / "assets/brand" / f"{scale}.0x"
        folder.mkdir(parents=True, exist_ok=True)
        (folder / "vocalign-mark.png").write_bytes(render(MARK, size, size))

    word_dir = RENDERS / "wordmark"
    word_dir.mkdir(parents=True, exist_ok=True)
    for width, height in ((520, 144), (1040, 288), (1560, 432), (2080, 576), (2600, 720)):
        (word_dir / f"vocalign-wordmark-{width}x{height}.png").write_bytes(render(WORDMARK, width, height))

    for folder, size in ANDROID_SIZES.items():
        target = ROOT / "platform/android/res" / folder
        target.mkdir(parents=True, exist_ok=True)
        image = Image.open(io.BytesIO(render(MARK, size, size))).convert("RGBA")
        image.save(target / "ic_launcher.png", optimize=True)
        mask = Image.new("L", (size, size), 0)
        ImageDraw.Draw(mask).ellipse((0, 0, size - 1, size - 1), fill=255)
        rounded = image.copy()
        rounded.putalpha(mask)
        rounded.save(target / "ic_launcher_round.png", optimize=True)

    # Android 8+ adaptive icons use a transparent foreground PNG rendered from
    # the same SVG mark. Remove only the two background/border rectangles; keep
    # the waveform, mint timing line, and mint timing points intact.
    ET.register_namespace("", "http://www.w3.org/2000/svg")
    root = ET.parse(MARK).getroot()
    for element in list(root):
        if element.tag.endswith("}rect") or element.tag == "rect":
            root.remove(element)
    foreground_svg = ET.tostring(root, encoding="utf-8", xml_declaration=True)
    adaptive_sizes = {
        "drawable-ldpi": 81,
        "drawable-mdpi": 108,
        "drawable-hdpi": 162,
        "drawable-xhdpi": 216,
        "drawable-xxhdpi": 324,
        "drawable-xxxhdpi": 432,
    }
    for folder, size in adaptive_sizes.items():
        target = ROOT / "platform/android/res" / folder
        target.mkdir(parents=True, exist_ok=True)
        png = cairosvg.svg2png(bytestring=foreground_svg, output_width=size, output_height=size)
        (target / "vocalign_launcher_foreground.png").write_bytes(png)

    print(f"Rendered {len(MARK_SIZES)} mark sizes, 5 wordmark sizes, and 18 Android density-specific icon images.")


if __name__ == "__main__":
    main()
