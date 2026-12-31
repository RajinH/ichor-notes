#!/usr/bin/env python3
"""Make the README's screenshots and GIFs from made-up notes. Needs Pillow and Blood.

    demo/make.py [scene ...]

It builds the debug app, then plays each scene in it. The window comes to the front, so leave the
keyboard alone until it's done. Your own notes aren't touched.
"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

from PIL import Image, ImageDraw, ImageFont

import seed

ROOT = Path(__file__).resolve().parent.parent
WORK = ROOT / "build" / "demo"
IMAGES = ROOT / "docs" / "images"
APP = ROOT / "build" / "debug" / "Ichor.app" / "Contents" / "MacOS" / "Ichor"
SCENES = ["stills", "capture", "arrange", "paste", "search", "goals"]
ZOOM = "140"
MARGIN, CAPTION = 24, 52
DESK, AMBER = "#2b2417", "#ffb347"


def play(scene: Path, data: Path, frames: Path) -> None:
    env = os.environ | {"DYLD_INSERT_LIBRARIES": str(WORK / "driver.dylib"), "ICHOR_SCENE": str(scene),
                        "ICHOR_FRAMES": str(frames), "ICHOR_DATA_DIR": str(data)}
    subprocess.run([str(APP), "-Zoom", ZOOM], env=env, check=True, timeout=90)


def prepare(name: str) -> tuple[Path, Path]:
    """Fresh notes for a scene, and a folder for what it records."""
    here = WORK / name
    shutil.rmtree(here, ignore_errors=True)
    data, frames = here / "data", here / "frames"
    frames.mkdir(parents=True)
    seed.write_notes(data, today=name != "capture")
    blank = here / "open-and-quit.txt"
    blank.write_text("wait 0.1\n")
    play(blank, data, frames)
    seed.add_goals(data)
    return data, frames


def make_gif(name: str, frames: Path) -> None:
    listed = json.loads((frames / "frames.json").read_text())
    font = ImageFont.truetype("/System/Library/Fonts/SFNSMono.ttf", 19)
    images, times = [], []
    for (start, file, caption), (end, _, _) in zip(listed, listed[1:]):
        window = Image.open(frames / file).convert("RGB")
        page = Image.new("RGB", (window.width + 2 * MARGIN, window.height + MARGIN + CAPTION), DESK)
        page.paste(window, (MARGIN, MARGIN))
        ImageDraw.Draw(page).text((page.width / 2, page.height - CAPTION / 2), caption, font=font, fill=AMBER, anchor="mm")
        images.append(page)
        times.append(max(20, round((end - start) * 100) * 10))
    times[-1] += 1200
    # One palette for the whole recording keeps the colors steady and the file small.
    sample = Image.new("RGB", (images[0].width, images[0].height * 4))
    for i in range(4):
        sample.paste(images[(len(images) - 1) * i // 3], (0, images[0].height * i))
    palette = sample.quantize(48, dither=Image.Dither.NONE)
    small = [image.quantize(palette=palette, dither=Image.Dither.NONE) for image in images]
    small[0].save(IMAGES / f"{name}.gif", save_all=True, append_images=small[1:], duration=times, loop=0, optimize=False)


def main() -> None:
    wanted = sys.argv[1:] or SCENES
    WORK.mkdir(parents=True, exist_ok=True)
    IMAGES.mkdir(parents=True, exist_ok=True)
    subprocess.run([str(ROOT / "scripts" / "build-app.sh"), "--debug"], check=True, stdout=subprocess.DEVNULL)
    subprocess.run(["xcrun", "clang", "-fobjc-arc", "-dynamiclib", "-Wall", "-framework", "AppKit",
                    str(ROOT / "demo" / "driver.m"), "-o", str(WORK / "driver.dylib")], check=True)
    for name in wanted:
        data, frames = prepare(name)
        play(ROOT / "demo" / "scenes" / f"{name}.txt", data, frames)
        if name == "stills":
            for shot in frames.glob("*.png"):
                Image.open(shot).convert("RGB").quantize(64, dither=Image.Dither.NONE).save(IMAGES / shot.name, optimize=True)
        else:
            make_gif(name, frames)
        print(name, "done", flush=True)


if __name__ == "__main__":
    main()
