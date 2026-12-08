#!/usr/bin/env python3
"""Regenerate the web favicon + PWA icons from the Sheez logo.

The logo (`sheez-logo.png`) is a near-square lockup with a transparent
background. Favicons/PWA icons need a square image, so we center it on a white
square with padding and export the required sizes.

`web/` is gitignored (machine-local), so the tracked copies live in
`scripts/web_icons/`; `scripts/build-web.sh` installs them into `web/` before
every build.

Run from the repo root:  python3 tool/gen_icons.py
"""

import os
from PIL import Image

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "sheez-logo.png")
OUT = os.path.join(ROOT, "scripts", "web_icons")

PAD_RATIO = 0.10           # padding around the logo for ordinary icons
MASKABLE_PAD_RATIO = 0.22  # maskable icons are cropped to a circle: keep clear


def square(pad_ratio: float) -> Image.Image:
    """The logo centered on a white square canvas."""
    logo = Image.open(SRC).convert("RGBA")
    w, h = logo.size
    side = int(max(w, h) * (1 + pad_ratio * 2))
    canvas = Image.new("RGBA", (side, side), (255, 255, 255, 255))
    canvas.alpha_composite(logo, ((side - w) // 2, (side - h) // 2))
    return canvas


def main() -> None:
    os.makedirs(os.path.join(OUT, "icons"), exist_ok=True)
    plain, maskable = square(PAD_RATIO), square(MASKABLE_PAD_RATIO)

    def export(img: Image.Image, rel: str, size: int) -> None:
        path = os.path.join(OUT, rel)
        img.resize((size, size), Image.LANCZOS).save(path)
        print(f"wrote {path} ({size}x{size})")

    export(plain, "favicon.png", 64)
    export(plain, os.path.join("icons", "Icon-192.png"), 192)
    export(plain, os.path.join("icons", "Icon-512.png"), 512)
    export(maskable, os.path.join("icons", "Icon-maskable-192.png"), 192)
    export(maskable, os.path.join("icons", "Icon-maskable-512.png"), 512)
    # A square, white-backed copy for places that need an opaque logo
    # (e.g. uploading as the store logo).
    export(plain, "logo-square.png", 512)


if __name__ == "__main__":
    main()
