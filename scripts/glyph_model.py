#!/usr/bin/env python3
"""Procedural glyph coverage model for the Unicode/all renderer prototype.

The model is intentionally independent from the Odin renderer so this
experimental area can be rewritten without touching the main pipeline.
Coverage masks are float arrays in [0, 1] with shape (cell_h, cell_w), where a
value of 1 means the glyph paints that physical pixel completely with the
foreground color.
"""

from __future__ import annotations

import functools
import json
import math
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image, ImageDraw, ImageFont


DEFAULT_MANIFEST = Path(__file__).with_name("glyph_manifest.json")

TIERS = ("fastest", "fast", "decent", "quality", "highquality")
TIER_INDEX = {name: index for index, name in enumerate(TIERS)}

# Fixed ordered-dither matrix used by the shade blocks (25/50/75%).
_BAYER4 = np.array(
    [
        [0, 8, 2, 10],
        [12, 4, 14, 6],
        [3, 11, 1, 9],
        [15, 7, 13, 5],
    ],
    dtype=np.float32,
)

_BRAILLE_DOT_BITS = ((0x01, 0x08), (0x02, 0x10), (0x04, 0x20), (0x40, 0x80))
_BRAILLE_DOT_RADIUS_RATIO = 0.30
_BRAILLE_SUPERSAMPLE = 4


@dataclass(frozen=True)
class GlyphSpec:
    char: str
    codepoint: int
    name: str
    category: str
    min_tier: int
    coverage: dict[str, Any]
    font: dict[str, Any] | None = None

    @property
    def min_tier_name(self) -> str:
        return TIERS[self.min_tier]


@dataclass
class GlyphAtlas:
    specs: tuple[GlyphSpec, ...]
    masks: np.ndarray  # shape (N, P), float32 flattened coverage
    char_to_index: dict[str, int]
    cell_w: int
    cell_h: int

    @property
    def size(self) -> int:
        return len(self.specs)

    @property
    def flat_size(self) -> int:
        return self.cell_w * self.cell_h

    def spec(self, char: str) -> GlyphSpec | None:
        index = self.char_to_index.get(char)
        return None if index is None else self.specs[index]

    def mask(self, char: str) -> np.ndarray | None:
        index = self.char_to_index.get(char)
        if index is None:
            return None
        return self.masks[index].reshape(self.cell_h, self.cell_w)

    def candidates(self, mode: str, quality: str) -> np.ndarray:
        if mode not in ("all", "unicode"):
            raise ValueError(f"unsupported prototype mode: {mode}")
        if quality not in TIER_INDEX:
            raise ValueError(f"unknown quality tier: {quality}")
        max_tier = TIER_INDEX[quality]
        indices = []
        for index, spec in enumerate(self.specs):
            if spec.min_tier > max_tier:
                continue
            if mode == "unicode" and spec.category == "ascii":
                continue
            indices.append(index)
        return np.asarray(indices, dtype=np.int32)


def _center_grid(cell_w: int, cell_h: int, supersample: int = 1) -> tuple[np.ndarray, np.ndarray]:
    offs = (np.arange(supersample, dtype=np.float64) + 0.5) / supersample
    ys = (np.arange(cell_h, dtype=np.float64)[:, None] + offs[None, :]).reshape(-1) / cell_h
    xs = (np.arange(cell_w, dtype=np.float64)[:, None] + offs[None, :]).reshape(-1) / cell_w
    gy, gx = np.meshgrid(ys, xs, indexing="ij")
    return gx, gy


def _grid_mask(mask: int, cols: int, rows: int, cell_w: int, cell_h: int) -> np.ndarray:
    xs = np.clip(((np.arange(cell_w) + 0.5) * cols / cell_w).astype(np.intp), 0, cols - 1)
    ys = np.clip(((np.arange(cell_h) + 0.5) * rows / cell_h).astype(np.intp), 0, rows - 1)
    bits = np.zeros((rows, cols), dtype=np.float32)
    for dy in range(rows):
        for dx in range(cols):
            if mask & (1 << (dy * cols + dx)):
                bits[dy, dx] = 1.0
    return bits[np.ix_(ys, xs)]


def _triangle_mask(corner: str, cell_w: int, cell_h: int, supersample: int = 4) -> np.ndarray:
    x, y = _center_grid(cell_w, cell_h, supersample)
    if corner == "lr":
        inside = (x + y) >= 1.0
    elif corner == "ul":
        inside = (x + y) <= 1.0
    elif corner == "ll":
        inside = y >= x
    elif corner == "ur":
        inside = y <= x
    else:
        raise ValueError(f"unknown triangle corner: {corner}")
    return inside.reshape(cell_h, supersample, cell_w, supersample).mean(axis=(1, 3)).astype(np.float32)


def _shade_mask(level: int, cell_w: int, cell_h: int) -> np.ndarray:
    density = level / 100.0
    y, x = np.mgrid[0:cell_h, 0:cell_w]
    threshold = (_BAYER4[y % 4, x % 4] + 0.5) / 16.0
    return (threshold < density).astype(np.float32)


def _distance_to_segment(
    px: np.ndarray,
    py: np.ndarray,
    ax: float,
    ay: float,
    bx: float,
    by: float,
) -> tuple[np.ndarray, np.ndarray]:
    dx, dy = bx - ax, by - ay
    denom = dx * dx + dy * dy
    if denom <= 1e-12:
        return np.hypot(px - ax, py - ay), np.zeros_like(px)
    t = ((px - ax) * dx + (py - ay) * dy) / denom
    t_clamped = np.clip(t, 0.0, 1.0)
    qx = ax + t_clamped * dx
    qy = ay + t_clamped * dy
    return np.hypot(px - qx, py - qy), t


def _box_mask(
    dirs: str,
    style: str,
    cell_w: int,
    cell_h: int,
    supersample: int = 4,
) -> np.ndarray:
    x, y = _center_grid(cell_w, cell_h, supersample)
    px, py = x * cell_w, y * cell_h
    cx, cy = cell_w / 2.0, cell_h / 2.0
    unit = max(1.0, min(cell_w, cell_h) * 0.085)
    thickness = unit if style != "heavy" else unit * 1.9
    double_offset = max(1.0, unit * 1.15)
    segments: list[tuple[float, float, float, float]] = []
    for direction in dirs:
        if direction == "l":
            a, b = (cx, cy), (0.0, cy)
            perp = (0.0, double_offset)
        elif direction == "r":
            a, b = (cx, cy), (float(cell_w), cy)
            perp = (0.0, double_offset)
        elif direction == "u":
            a, b = (cx, cy), (cx, 0.0)
            perp = (double_offset, 0.0)
        elif direction == "d":
            a, b = (cx, cy), (cx, float(cell_h))
            perp = (double_offset, 0.0)
        else:
            raise ValueError(f"unknown box direction: {direction}")
        if style == "double":
            for sign in (-1.0, 1.0):
                ox, oy = perp[0] * sign, perp[1] * sign
                segments.append((a[0] + ox, a[1] + oy, b[0] + ox, b[1] + oy))
        else:
            segments.append((a[0], a[1], b[0], b[1]))
    if not segments:
        return np.zeros((cell_h, cell_w), dtype=np.float32)
    best = np.full(px.shape, np.inf, dtype=np.float64)
    for ax, ay, bx, by in segments:
        dist, _ = _distance_to_segment(px, py, ax, ay, bx, by)
        best = np.minimum(best, dist)
    inside = best <= thickness / 2.0
    return inside.reshape(cell_h, supersample, cell_w, supersample).mean(axis=(1, 3)).astype(np.float32)


def _braille_mask(mask: int, cell_w: int, cell_h: int) -> np.ndarray:
    ss = _BRAILLE_SUPERSAMPLE
    offs = (np.arange(ss, dtype=np.float64) + 0.5) / ss
    ys = (np.arange(cell_h, dtype=np.float64)[:, None] + offs[None, :]).reshape(-1)
    xs = (np.arange(cell_w, dtype=np.float64)[:, None] + offs[None, :]).reshape(-1)
    gy, gx = np.meshgrid(ys, xs, indexing="ij")
    sub_w = cell_w / 2.0
    sub_h = cell_h / 4.0
    radius = _BRAILLE_DOT_RADIUS_RATIO * min(sub_w, sub_h)
    coverage = np.zeros_like(gx, dtype=np.float64)
    for dy in range(4):
        for dx in range(2):
            if not (mask & (1 << (dy * 2 + dx))):
                continue
            cx = (dx + 0.5) * sub_w
            cy = (dy + 0.5) * sub_h
            inside = (gx - cx) ** 2 + (gy - cy) ** 2 <= radius * radius
            coverage = np.maximum(coverage, inside.astype(np.float64))
    return coverage.reshape(cell_h, ss, cell_w, ss).mean(axis=(1, 3)).astype(np.float32)


def _bitmap_mask(rows: list[str], cell_w: int, cell_h: int) -> np.ndarray:
    if not rows:
        return np.zeros((cell_h, cell_w), dtype=np.float32)
    bitmap = np.asarray(
        [[1.0 if ch in "#1*Xx" else 0.0 for ch in row] for row in rows],
        dtype=np.float32,
    )
    bh, bw = bitmap.shape
    ss = 4
    x, y = _center_grid(cell_w, cell_h, ss)
    bx = np.clip((x * bw).astype(np.intp), 0, bw - 1)
    by = np.clip((y * bh).astype(np.intp), 0, bh - 1)
    sampled = bitmap[by, bx]
    return sampled.reshape(cell_h, ss, cell_w, ss).mean(axis=(1, 3)).astype(np.float32)


@functools.lru_cache(maxsize=256)
def _ascii_mask(char: str, cell_w: int, cell_h: int) -> np.ndarray:
    if char == " ":
        return np.zeros((cell_h, cell_w), dtype=np.float32)
    font_size = max(6, int(round(cell_h * 0.92)))
    font = ImageFont.load_default(size=font_size)
    img = Image.new("L", (cell_w, cell_h), 0)
    draw = ImageDraw.Draw(img)
    bbox = draw.textbbox((0, 0), char, font=font)
    tw, th = bbox[2] - bbox[0], bbox[3] - bbox[1]
    x = (cell_w - tw) / 2.0 - bbox[0]
    y = (cell_h - th) / 2.0 - bbox[1]
    draw.text((x, y), char, fill=255, font=font)
    return (np.asarray(img, dtype=np.float32) / 255.0).copy()


def build_coverage(
    descriptor: dict[str, Any],
    cell_w: int,
    cell_h: int,
    char: str = "",
) -> np.ndarray:
    kind = descriptor.get("kind")
    if kind == "grid":
        return _grid_mask(
            int(descriptor["mask"]),
            int(descriptor["cols"]),
            int(descriptor["rows"]),
            cell_w,
            cell_h,
        )
    if kind == "tri":
        return _triangle_mask(str(descriptor["corner"]), cell_w, cell_h)
    if kind == "shade":
        return _shade_mask(int(descriptor["level"]), cell_w, cell_h)
    if kind == "box":
        return _box_mask(
            str(descriptor.get("dirs", "")),
            str(descriptor.get("style", "light")),
            cell_w,
            cell_h,
        )
    if kind == "braille":
        return _braille_mask(int(descriptor["mask"]), cell_w, cell_h)
    if kind == "bitmap":
        return _bitmap_mask(list(descriptor.get("rows", [])), cell_w, cell_h)
    if kind == "ascii":
        return _ascii_mask(char, cell_w, cell_h)
    raise ValueError(f"unknown coverage descriptor kind: {kind!r}")


def load_manifest(path: Path | str = DEFAULT_MANIFEST) -> dict[str, Any]:
    return json.loads(Path(path).read_text(encoding="utf-8"))


@functools.lru_cache(maxsize=16)
def _load_atlas_cached(path_str: str, cell_w: int, cell_h: int) -> GlyphAtlas:
    manifest = load_manifest(path_str)
    specs: list[GlyphSpec] = []
    masks: list[np.ndarray] = []
    char_to_index: dict[str, int] = {}
    for entry in manifest.get("glyphs", []):
        char = entry["char"]
        if len(char) != 1:
            raise ValueError(f"glyph entry char must be one character: {entry!r}")
        if char in char_to_index:
            continue
        min_tier_name = entry.get("min_tier", "fastest")
        if min_tier_name not in TIER_INDEX:
            raise ValueError(f"unknown min_tier {min_tier_name!r} for {char!r}")
        spec = GlyphSpec(
            char=char,
            codepoint=int(entry.get("codepoint", ord(char))),
            name=str(entry.get("name", "")),
            category=str(entry.get("category", "other")),
            min_tier=TIER_INDEX[min_tier_name],
            coverage=dict(entry.get("coverage", {})),
            font=entry.get("font"),
        )
        mask = build_coverage(spec.coverage, cell_w, cell_h, spec.char)
        char_to_index[char] = len(specs)
        specs.append(spec)
        masks.append(np.clip(mask.ravel(), 0.0, 1.0).astype(np.float32))
    if not masks:
        return GlyphAtlas((), np.zeros((0, cell_w * cell_h), dtype=np.float32), {}, cell_w, cell_h)
    return GlyphAtlas(
        tuple(specs),
        np.stack(masks, axis=0),
        char_to_index,
        cell_w,
        cell_h,
    )


def load_atlas(
    path: Path | str = DEFAULT_MANIFEST,
    cell_w: int = 6,
    cell_h: int = 12,
) -> GlyphAtlas:
    return _load_atlas_cached(str(Path(path).resolve()), int(cell_w), int(cell_h))


def manifest_entry(
    char: str,
    name: str,
    category: str,
    min_tier: str,
    coverage: dict[str, Any],
    font: dict[str, Any] | None = None,
) -> dict[str, Any]:
    entry: dict[str, Any] = {
        "char": char,
        "codepoint": ord(char),
        "name": name,
        "category": category,
        "min_tier": min_tier,
        "coverage": coverage,
    }
    if font is not None:
        entry["font"] = font
    return entry
