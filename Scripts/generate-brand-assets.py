#!/usr/bin/env python3
"""Render the Highlighter wordmark and icons using the bundled Barlow font and Pillow."""
import json
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parents[1]
PUBLIC = ROOT / "WebUI/public"
BRAND = PUBLIC / "brand"
COLORS = json.loads((ROOT / "DesignSystem/tokens.json").read_text())["colors"]
FACE = PUBLIC / "fonts/BarlowCondensed-ExtraBoldItalic.ttf"


def lettering(value, pixels):
    font = ImageFont.truetype(str(FACE), pixels)
    left, top, right, bottom = font.getbbox(value)
    ink = Image.new("RGBA", (right - left, bottom - top))
    ImageDraw.Draw(ink).text((-left, -top), value, font=font, fill=COLORS["text"])
    return ink.crop(ink.getbbox())


def wordmark():
    ink = lettering("HIGHLIGHTER", 300)
    width, height = ink.size
    image = Image.new("RGBA", (width + 16, height + 43))
    image.alpha_composite(ink, (8, 0))
    y = height + 16
    ImageDraw.Draw(image).polygon(
        [(10, y), (width + 12, y), (width + 2, y + 16), (0, y + 16)], fill=COLORS["accent"]
    )
    return image.crop(image.getbbox())


def icon(glyph):
    edge = 1024
    image = Image.new("RGBA", (edge, edge))
    pen = ImageDraw.Draw(image)
    for y in range(edge):
        blend = y / (edge - 1)
        pen.line((0, y, edge, y), fill=(round(227 - 82 * blend), round(34 - 20 * blend), round(67 - 23 * blend)))
    glyph = glyph.copy()
    glyph.thumbnail((470, 470), Image.Resampling.LANCZOS)
    image.alpha_composite(glyph, ((edge - glyph.width) // 2 + 8, (edge - glyph.height) // 2))
    return image


def main():
    BRAND.mkdir(exist_ok=True)
    wordmark().save(BRAND / "wordmark.png", optimize=True)
    glyph = lettering("H", 740)
    glyph.save(BRAND / "glyph.png", optimize=True)
    plate = icon(glyph)
    plate.resize((180, 180), Image.Resampling.LANCZOS).save(BRAND / "icon.png", optimize=True)


if __name__ == "__main__":
    main()
