#!/usr/bin/env python3
"""Regenerate the web favicon + PWA icons from the goFoodBase logo's bowl mark.

The logo (`go-foodbase-logo.png`) is a wide lockup: a bowl-with-steam mark on the
left, then the "go·foodbase" wordmark. Favicons/PWA icons need a square image, so
we isolate the bowl mark (left region), tight-crop it, center it on a white square
with padding, and export the required sizes.

Run from the project root:  python3 tool/gen_icons.py
"""

import os
from PIL import Image, ImageChops

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "go-foodbase-logo.png")

# Where the icons live.
FAVICON = os.path.join(ROOT, "web", "favicon.png")
ICONS_DIR = os.path.join(ROOT, "web", "icons")

PAD_RATIO = 0.12          # padding around the mark inside the square
LEFT_SLICE_RATIO = 0.27   # the bowl mark sits in roughly the left ~27% of the lockup


def tight_bbox_on_white(img: Image.Image) -> tuple:
    """Bounding box of non-white content."""
    rgb = img.convert("RGB")
    bg = Image.new("RGB", rgb.size, (255, 255, 255))
    diff = ImageChops.difference(rgb, bg)
    return diff.getbbox()


def build_mark() -> Image.Image:
    """Return the bowl mark centered on a white square canvas."""
    logo = Image.open(SRC).convert("RGBA")
    # Flatten onto white so transparent PNGs crop cleanly.
    flat = Image.new("RGBA", logo.size, (255, 255, 255, 255))
    flat.alpha_composite(logo)

    w, h = flat.size
    # Crop to the left slice (the bowl mark), then tight-crop to its content.
    left = flat.crop((0, 0, int(w * LEFT_SLICE_RATIO), h))
    bbox = tight_bbox_on_white(left)
    mark = left.crop(bbox) if bbox else left

    mw, mh = mark.size
    side = int(max(mw, mh) * (1 + PAD_RATIO * 2))
    canvas = Image.new("RGBA", (side, side), (255, 255, 255, 255))
    canvas.alpha_composite(mark, ((side - mw) // 2, (side - mh) // 2))
    return canvas


def main() -> None:
    os.makedirs(ICONS_DIR, exist_ok=True)
    mark = build_mark()

    def export(path: str, size: int) -> None:
        mark.resize((size, size), Image.LANCZOS).save(path)
        print(f"wrote {path} ({size}x{size})")

    export(FAVICON, 64)
    export(os.path.join(ICONS_DIR, "Icon-192.png"), 192)
    export(os.path.join(ICONS_DIR, "Icon-512.png"), 512)
    export(os.path.join(ICONS_DIR, "Icon-maskable-192.png"), 192)
    export(os.path.join(ICONS_DIR, "Icon-maskable-512.png"), 512)


if __name__ == "__main__":
    main()
