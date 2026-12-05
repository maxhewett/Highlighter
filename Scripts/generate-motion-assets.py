#!/usr/bin/env python3
"""Generate Highlighter's original, locally rendered motion graphics textures."""
import math
import pathlib
import struct
import zlib

ROOT = pathlib.Path(__file__).resolve().parents[1] / 'WebUI/public/reel-theme'
WIDTH, HEIGHT = 960, 540


def chunk(name, data):
    return (struct.pack('>I', len(data)) + name + data
            + struct.pack('>I', zlib.crc32(name + data)))


def write_texture(name, colors, pattern):
    pixels = bytearray()
    dark, accent = colors
    for y in range(HEIGHT):
        pixels.append(0)
        for x in range(WIDTH):
            u, v = x / WIDTH, y / HEIGHT
            grain = ((x * 109 + y * 173 + x * y * 7) % 23) / 22
            strength, highlight = pattern(x, y, u, v)
            for channel, ink in enumerate(dark):
                tint = ink + strength * (accent[channel] - ink)
                pixels.append(round(max(0, min(255, tint + grain * 7 + highlight))))
    png = (b'\x89PNG\r\n\x1a\n'
           + chunk(b'IHDR', struct.pack('>IIBBBBB', WIDTH, HEIGHT, 8, 2, 0, 0, 0))
           + chunk(b'IDAT', zlib.compress(pixels, level=9)) + chunk(b'IEND', b''))
    (ROOT / f'{name}.png').write_bytes(png)


def opening(x, y, u, v):
    beam = ((u + v * 0.41) * 7) % 1 < 0.34
    grid = x % 48 < 1 or y % 48 < 1
    light = max(0, 1 - math.hypot(u - 0.71, v - 0.32) * 1.9)
    return (0.07 + 0.36 * light + (0.21 if beam and u > 0.58 else 0), 9 if grid else 0)


def impact(x, y, u, v):
    bands = ((x + 3 * y // 4) % 112) < 18
    dot = (x % 11 - 5) ** 2 + (y % 11 - 5) ** 2 < 5
    return (0.48 + 0.27 * u - 0.23 * v + (0.20 if bands else 0), 21 if dot else 0)


def archive(x, y, u, v):
    x_offset, y_offset = u - 0.77, v - 0.56
    radius = math.hypot(x_offset, y_offset * 0.55)
    rings = abs((radius * 12) % 1 - 0.5) < 0.021
    crosshair = abs(x_offset) < 0.002 or abs(y_offset) < 0.002
    return (max(0.02, 0.35 - radius) + 0.08 * u, 19 if rings or crosshair else 0)


def objective(x, y, u, v):
    edge = (x + y // 2) % 36
    hatch = edge < 2 and ((y // 26 + x // 61) % 3 != 0)
    return (0.10 + 0.29 * u + 0.12 * max(0, 1 - abs(v - 0.38) * 4), 12 if hatch else 0)


if __name__ == '__main__':
    ROOT.mkdir(parents=True, exist_ok=True)
    write_texture('opening-grid', ((16, 17, 23), (112, 20, 48)), opening)
    write_texture('impact-halftone', ((50, 7, 22), (215, 27, 62)), impact)
    write_texture('closing-reticle', ((14, 18, 26), (79, 27, 59)), archive)
    write_texture('objective-hatch', ((20, 19, 24), (123, 65, 32)), objective)
