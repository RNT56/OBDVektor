#!/usr/bin/env python3
"""Render reviewed vehicle cutouts and solid registration masks from local source files."""
import argparse
import hashlib
import json
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parents[1]
RECIPE = ROOT / "scripts/data/vehicle-studio.json"


def render(source, matte, settings):
    foreground = source.convert("RGB")
    alpha = matte.convert("L")
    if alpha.size != foreground.size:
        raise ValueError("Foreground mask and source dimensions differ")
    draw = ImageDraw.Draw(foreground)
    for region in settings["plates"]:
        points = [tuple(point) for point in region]
        # An opaque neutral insert retains the holder's overall tone. No source pixels
        # or characters are composited back into the covered region.
        x0, y0 = np.min(points, axis=0)
        x1, y1 = np.max(points, axis=0)
        if x1 <= x0 or y1 <= y0:
            continue
        local = foreground.crop((x0, y0, x1+1, y1+1)).convert("L")
        coverage = Image.new("L", local.size)
        ImageDraw.Draw(coverage).polygon([(x-x0, y-y0) for x, y in points], fill=255)
        values = np.asarray(local)[np.asarray(coverage) > 0]
        tone = int(np.clip(np.percentile(values, 65) * .78 + 10, 28, 180))
        draw.polygon(points, fill=(tone, tone+1, tone+2))
    # Preserve the aspect ratio and allow a consistent margin around the silhouette.
    bounds = alpha.point(lambda value: 255 if value > 96 else 0).getbbox()
    if not bounds:
        raise ValueError("Empty foreground")
    x, y, right, bottom = bounds
    bounds = (max(0, x-2), max(0, y-2), min(source.width, right+2), min(source.height, bottom+2))
    cutout = foreground.convert("RGBA")
    cutout.putalpha(alpha)
    cutout = cutout.crop(bounds)
    width = 800 if settings["kind"] == "photograph" else 1200
    height = width * 9 // 16
    scale = min(width * 0.9 / cutout.width, height * 0.82 / cutout.height)
    cutout = cutout.resize((round(cutout.width * scale), round(cutout.height * scale)), Image.Resampling.LANCZOS)
    x = (width-cutout.width)//2
    floor = round((height + cutout.height)/2 + height*.018)
    # Soft studio backdrop without a hard horizon. Keep this neutral for every finish.
    yy, xx = np.ogrid[0:height, 0:width]
    glow = np.exp(-2.2 * (((xx-width*.48)/width)**2 + ((yy-height*.48)/height)**2))
    backdrop = np.array([21, 26, 29]) + glow[:, :, None] * np.array([43, 46, 46])
    studio = Image.fromarray(np.uint8(backdrop), "RGB")
    shadow = Image.new("L", studio.size)
    ImageDraw.Draw(shadow).ellipse((x+cutout.width*.05, floor-height*.033, x+cutout.width*.95, floor+height*.023), fill=130)
    shadow = shadow.filter(ImageFilter.GaussianBlur(radius=width*.014))
    studio.paste((12, 16, 18), (0, 0, width, height), shadow)
    studio.paste(cutout, (x, floor-cutout.height), cutout)
    return studio


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("originals", type=Path)
    parser.add_argument("masks", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--recipe", type=Path, default=RECIPE)
    args = parser.parse_args()
    if args.originals.resolve() == args.output.resolve():
        parser.error("Use a separate output directory to retain the source files.")
    args.output.mkdir(parents=True, exist_ok=True)
    records = json.loads(args.recipe.read_text())["images"]
    for name, settings in records.items():
        path = args.originals / name
        if hashlib.sha256(path.read_bytes()).hexdigest() != settings["originalSHA256"]:
            raise ValueError(f"Source differs from reviewed input: {name}")
        matte_path = args.masks / (path.stem + ".png")
        if hashlib.sha256(matte_path.read_bytes()).hexdigest() != settings["matteSHA256"]:
            raise ValueError(f"Matte differs from the reviewed cutout: {name}")
        with Image.open(path) as source, Image.open(matte_path) as matte:
            studio = render(source, matte, settings)
            studio.save(args.output / name, quality=90, optimize=True, subsampling=0)
    print(f"Rendered {len(records)} studio images.")


if __name__ == "__main__":
    main()
