#!/usr/bin/env python3
"""Frame a raw simulator screenshot in the device bezel over the marketing background.

The bezel must have a transparent screen surrounded by a continuous frame.
Apple rejects screenshots carrying an alpha channel, so the result is flattened.
"""
import argparse, os, sys
from PIL import Image, ImageDraw, ImageOps


def compose(shot_path, bezel_path, background_path, out_path, phone_width_frac, top_frac, *, output_size=None):
    shot = ImageOps.exif_transpose(Image.open(shot_path)).convert("RGB")
    bezel = Image.open(bezel_path).convert("RGBA")
    bg = Image.open(background_path).convert("RGB")
    if output_size:
        bg = ImageOps.fit(bg, output_size, method=Image.Resampling.LANCZOS)

    # Only the transparent region connected to the screen centre belongs to the display.
    region = bezel.getchannel("A").point(lambda v: 0 if v < 8 else 255)
    centre = (bezel.width // 2, bezel.height // 2)
    if region.getpixel(centre):
        raise ValueError("The bezel must have a transparent screen")
    ImageDraw.floodfill(region, centre, 128)
    screen_mask = region.point(lambda v: 255 if v == 128 else 0)
    ax, ay, right, bottom = screen_mask.getbbox()
    aw, ah = right - ax, bottom - ay
    if not ax or not ay or right == bezel.width or bottom == bezel.height:
        raise ValueError("The screen opening reaches the image edge")
    if abs((aw / ah) / (shot.width / shot.height) - 1) > .03:
        raise ValueError(f"Screen opening {aw}x{ah} doesn't match screenshot {shot.size}")
    if shot.size != (aw, ah):
        # Cover the aperture and centre-crop rather than stretch, so nothing skews.
        s = max(aw / shot.width, ah / shot.height)
        shot = shot.resize((round(shot.width * s), round(shot.height * s)), Image.LANCZOS)
        left, top = (shot.width - aw) // 2, (shot.height - ah) // 2
        shot = shot.crop((left, top, left + aw, top + ah))

    framed = Image.new("RGBA", bezel.size, (0, 0, 0, 0))
    framed.paste(shot, (ax, ay), screen_mask.crop((ax, ay, ax + aw, ay + ah)))
    framed.alpha_composite(bezel)

    target_w = round(bg.width * phone_width_frac)
    target_h = round(framed.height * target_w / framed.width)
    framed = framed.resize((target_w, target_h), Image.LANCZOS)

    x = (bg.width - target_w) // 2
    y = (bg.height - target_h) // 2 if top_frac < 0 else round(bg.height * top_frac)
    canvas = bg.copy()
    canvas.paste(framed, (x, y), framed)          # alpha as the mask
    canvas.save(out_path, "PNG", optimize=True)
    return canvas.size, (x, y, target_w, target_h)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--shot", required=True)
    ap.add_argument("--bezel", required=True)
    ap.add_argument("--background", required=True)
    ap.add_argument("--out", required=True)
    # Defaults leave a margin either side and a little more headroom at the top than the bottom,
    # which is where a caption would go if one is ever added.
    ap.add_argument("--phone-width", type=float, default=0.82)
    ap.add_argument("--top", type=float, default=-1.0, help="fraction from top; <0 centres")
    a = ap.parse_args()
    for f in (a.shot, a.bezel, a.background):
        if not os.path.isfile(f):
            sys.exit(f"missing input: {f}")
    size, placed = compose(a.shot, a.bezel, a.background, a.out, a.phone_width, a.top)
    print(f"  {os.path.basename(a.out)}  {size[0]}x{size[1]}  phone {placed[2]}x{placed[3]} at {placed[0]},{placed[1]}")


if __name__ == "__main__":
    main()
