#!/usr/bin/env python3
"""Pure ANSI/cell-buffer -> RGB image conversion for the prototype renderer."""

from __future__ import annotations

from pathlib import Path
import sys
from typing import Any, Sequence

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import render_harness as h
from glyph_model import GlyphAtlas


def cells_to_image(
    cells: Sequence[Sequence[Any]],
    atlas: GlyphAtlas,
) -> np.ndarray:
    """Rasterize parsed terminal cells using the atlas coverage model.

    Any object with `.char`, `.fg`, and `.bg` attributes is accepted.
    Returns uint8 RGB with shape (rows * cell_h, cols * cell_w, 3).
    """
    if not cells:
        return np.zeros((0, 0, 3), dtype=np.uint8)
    rows = len(cells)
    cols = max((len(row) for row in cells), default=0)
    if cols == 0:
        return np.zeros((0, 0, 3), dtype=np.uint8)
    cell_w, cell_h = atlas.cell_w, atlas.cell_h
    flat = cell_w * cell_h
    masks = np.zeros((rows, cols, flat), dtype=np.float32)
    fg = np.zeros((rows, cols, 3), dtype=np.uint8)
    bg = np.zeros((rows, cols, 3), dtype=np.uint8)
    fg[..., :] = (255, 255, 255)
    for cy, row in enumerate(cells):
        for cx, cell in enumerate(row):
            char = str(cell.char)
            index = atlas.char_to_index.get(char)
            if index is not None:
                masks[cy, cx] = atlas.masks[index]
            fg[cy, cx] = cell.fg
            bg[cy, cx] = cell.bg
    coverage = masks.reshape(rows, cols, cell_h, cell_w)
    fg_lin = h.srgb_to_linear_np(fg.astype(np.float32) / 255.0)
    bg_lin = h.srgb_to_linear_np(bg.astype(np.float32) / 255.0)
    blend = (
        bg_lin[:, :, :, None, None] * (1.0 - coverage[:, :, None, :, :])
        + fg_lin[:, :, :, None, None] * coverage[:, :, None, :, :]
    )
    blend = blend.transpose(0, 3, 1, 4, 2).reshape(rows * cell_h, cols * cell_w, 3)
    srgb = h.linear_to_srgb_np(np.clip(blend, 0.0, 1.0))
    return (srgb * 255.0 + 0.5).astype(np.uint8)


def ansi_to_image(buffer: bytes | str, atlas: GlyphAtlas) -> np.ndarray:
    """Convert an ANSI string/byte buffer into an RGB image."""
    raw = buffer.encode("utf-8") if isinstance(buffer, str) else buffer
    parsed = h.parse_ansi(raw)
    return cells_to_image(parsed.rows, atlas)


def cells_to_common_image(
    cells: Sequence[Sequence[Any]],
    atlas: GlyphAtlas,
    common_w: int,
    common_h: int,
) -> np.ndarray:
    """Rasterize cells and resample onto the shared benchmark grid."""
    image = cells_to_image(cells, atlas)
    return h.resize_raster(image, common_w, common_h, nearest=True)
