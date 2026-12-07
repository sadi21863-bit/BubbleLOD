"""Generate the BubbleLOD store thumbnail and square icon.

Run from the repository root:
    python scripts/generate_brand_assets.py
"""

from __future__ import annotations

import math
import random
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parents[1]
ASSETS = ROOT / "assets"
ASSETS.mkdir(exist_ok=True)

BG_TOP = (8, 15, 28)
BG_BOTTOM = (17, 34, 56)
GREEN = (61, 220, 132)
GREEN_DIM = (36, 140, 92)
TEAL = (71, 209, 204)
WHITE = (238, 246, 255)
MUTED = (156, 176, 198)


def font(name: str, size: int) -> ImageFont.FreeTypeFont:
    for candidate in (
        Path("C:/Windows/Fonts") / name,
        Path("/usr/share/fonts/truetype/dejavu") / name,
    ):
        if candidate.exists():
            return ImageFont.truetype(str(candidate), size)
    return ImageFont.load_default()


def gradient(width: int, height: int) -> Image.Image:
    image = Image.new("RGB", (width, height), BG_TOP)
    draw = ImageDraw.Draw(image)
    for y in range(height):
        t = y / max(1, height - 1)
        color = tuple(round(a + (b - a) * t) for a, b in zip(BG_TOP, BG_BOTTOM))
        draw.line([(0, y), (width, y)], fill=color)
    return image


def bubble(draw: ImageDraw.ImageDraw, cx: float, cy: float, radius: float) -> None:
    ring = max(2, round(radius * 0.018))
    draw.ellipse(
        [cx - radius, cy - radius, cx + radius, cy + radius],
        outline=GREEN,
        width=ring,
    )
    draw.ellipse(
        [cx - radius * 0.70, cy - radius * 0.70, cx + radius * 0.70, cy + radius * 0.70],
        outline=GREEN_DIM,
        width=max(1, round(radius * 0.006)),
    )

    rng = random.Random(7)
    for i in range(42):
        angle = rng.uniform(0, math.tau)
        distance = radius * rng.uniform(0.12, 0.62)
        x = cx + math.cos(angle) * distance
        y = cy + math.sin(angle) * distance
        dot = radius * rng.uniform(0.010, 0.022)
        color = GREEN if i % 5 else TEAL
        draw.ellipse([x - dot, y - dot, x + dot, y + dot], fill=color)

    # A few "active" nodes with a short link to suggest the handoff.
    nodes = [
        (cx - radius * 0.28, cy + radius * 0.10),
        (cx + radius * 0.18, cy - radius * 0.20),
        (cx + radius * 0.30, cy + radius * 0.24),
    ]
    for index, (x, y) in enumerate(nodes):
        dot = radius * 0.035
        draw.ellipse([x - dot, y - dot, x + dot, y + dot], fill=WHITE)
        if index:
            px, py = nodes[index - 1]
            draw.line([(px, py), (x, y)], fill=TEAL, width=max(1, round(radius * 0.006)))


def make_thumbnail() -> None:
    scale = 2
    width, height = 1280 * scale, 720 * scale
    image = gradient(width, height)
    draw = ImageDraw.Draw(image)

    bubble(draw, width * 0.72, height * 0.50, height * 0.32)

    title_font = font("segoeuib.ttf", 118 * scale)
    subtitle_font = font("segoeui.ttf", 34 * scale)
    feature_font = font("consola.ttf", 22 * scale)

    x = 96 * scale
    draw.text((x, 205 * scale), "BubbleLOD", font=title_font, fill=WHITE)
    draw.text(
        (x, 340 * scale),
        "Simulation LOD for Godot 4.7",
        font=subtitle_font,
        fill=GREEN,
    )
    draw.text(
        (x, 408 * scale),
        "pooled nodes inside the bubble",
        font=feature_font,
        fill=MUTED,
    )
    draw.text(
        (x, 446 * scale),
        "flat arrays outside  ·  MultiMesh far band",
        font=feature_font,
        fill=MUTED,
    )

    image = image.resize((1280, 720), Image.Resampling.LANCZOS)
    image.save(ASSETS / "thumbnail.png", optimize=True)

    # Square icon for the legacy Asset Library / social cards.
    icon_scale = 2
    size = 512 * icon_scale
    icon = gradient(size, size)
    idraw = ImageDraw.Draw(icon)
    bubble(idraw, size * 0.5, size * 0.5, size * 0.36)
    letter_font = font("segoeuib.ttf", 170 * icon_scale)
    letter = "B"
    box = idraw.textbbox((0, 0), letter, font=letter_font)
    idraw.text(
        ((size - (box[2] - box[0])) / 2, (size - (box[3] - box[1])) / 2 - 30 * icon_scale),
        letter,
        font=letter_font,
        fill=WHITE,
    )
    icon = icon.resize((512, 512), Image.Resampling.LANCZOS)
    icon.save(ASSETS / "icon.png", optimize=True)


if __name__ == "__main__":
    make_thumbnail()
    print("wrote", ASSETS / "thumbnail.png")
    print("wrote", ASSETS / "icon.png")
