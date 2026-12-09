#!/usr/bin/env python3
"""Assemble the README demo GIF from the PNG frames written by record.gd.

    godot --path demo --resolution 1280x720 --script res://test/record.gd
    python scripts/make_demo_gif.py

The GIF is played slower than real time (30 fps) so the motion reads at
showcase size. Override with --fps or --colors if the file gets too large.
"""

from __future__ import annotations

import argparse
from pathlib import Path

from PIL import Image

REPO_ROOT = Path(__file__).resolve().parent.parent


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--frames", type=Path, default=REPO_ROOT / "demo/screenshots/frames")
    parser.add_argument("--out", type=Path, default=REPO_ROOT / "demo/screenshots/demo.gif")
    parser.add_argument("--fps", type=int, default=30)
    parser.add_argument("--colors", type=int, default=128)
    args = parser.parse_args()

    paths = sorted(args.frames.glob("frame_*.png"))
    if not paths:
        raise SystemExit(f"no frames in {args.frames}; run record.gd first")

    images = [Image.open(path).convert("RGB") for path in paths]
    palette_frames = [
        image.quantize(colors=args.colors, method=Image.Quantize.FASTOCTREE)
        for image in images
    ]

    args.out.parent.mkdir(parents=True, exist_ok=True)
    palette_frames[0].save(
        args.out,
        save_all=True,
        append_images=palette_frames[1:],
        duration=max(1, round(1000 / args.fps)),
        loop=0,
        optimize=True,
        disposal=2,
    )
    size_mb = args.out.stat().st_size / (1024 * 1024)
    print(f"wrote {args.out} ({len(palette_frames)} frames, {size_mb:.2f} MiB)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
