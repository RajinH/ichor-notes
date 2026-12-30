#!/usr/bin/env python3
"""Draw resources/Ichor.icns from 16x16 pixel art. Needs Pillow and macOS's iconutil.

Pass a path to save a PNG as well.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

from PIL import Image, ImageDraw

# The colors match view.blood and notes_host.m.
COLORS = {"o": "#8a5a1f", "d": "#d08a2e", "a": "#ffb347", "l": "#ffd08a", "h": "#fff3d6"}
BACK = "#14110b"
ART = """
................
.......ad.......
.......ad.......
......laad......
......laad......
.....laaadd.....
.....laaaad.....
....laaaaadd....
...laaaaaaadd...
...lhaaaaaadd...
...lhaaaaaado...
...lhhaaaaddo...
...olaaaaaddo...
....oaaaaddo....
.....oddddo.....
......oooo......
""".split()


def draw(size: int) -> Image.Image:
    # Whole multiples keep the pixels sharp.
    tile = size * 13 // 16
    scale = 4
    big = Image.new("RGBA", (size * scale, size * scale))
    edge = (size - tile) // 2 * scale
    box = (edge, edge, size * scale - edge - 1, size * scale - edge - 1)
    ImageDraw.Draw(big).rounded_rectangle(box, radius=tile * scale * 0.225, fill=BACK)
    icon = big.resize((size, size), Image.LANCZOS)
    dot = tile * 13 // 256
    start = (size - 16 * dot) // 2
    pen = ImageDraw.Draw(icon)
    for y, row in enumerate(ART):
        for x, key in enumerate(row):
            if key in COLORS:
                left, top = start + x * dot, start + y * dot
                pen.rectangle((left, top, left + dot - 1, top + dot - 1), fill=COLORS[key])
    return icon


def main() -> None:
    assert len(ART) == 16 and all(len(row) == 16 for row in ART)
    out = Path(__file__).resolve().parent.parent / "resources" / "Ichor.icns"
    with tempfile.TemporaryDirectory(suffix=".iconset") as folder:
        # macOS shrinks these for smaller sizes. It puts a gray plate behind small ones of our own.
        for points in (128, 256, 512):
            draw(points).save(f"{folder}/icon_{points}x{points}.png")
            draw(points * 2).save(f"{folder}/icon_{points}x{points}@2x.png")
        subprocess.run(["iconutil", "-c", "icns", folder, "-o", str(out)], check=True)
        if len(sys.argv) > 1:
            draw(1024).save(sys.argv[1])


if __name__ == "__main__":
    main()
