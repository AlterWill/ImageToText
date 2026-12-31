#!/usr/bin/env python3
"""Python prototype renderer for the experimental all/unicode modes.

This module is deliberately separate from the Odin renderer. It evaluates
coverage-aware glyph selection and the experimental error-diffusion/two-pass
options so we can decide whether they are worth porting.
"""

from __future__ import annotations

import functools
import math
import sys
import time
from dataclasses import dataclass, replace
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parent))
import ansi_image
import glyph_model as gm
import render_harness as h


PROTOTYPE_MODES = ("all", "unicode")

DEFAULT_QUALITY = "decent"
DEFAULT_COLOR = "truecolor"
DEFAULT_RERANK_K = 16
DEFAULT_OKLAB_WEIGHT = 0.25
DIFFUSION_WEIGHTS = ((1, 0, 7.0 / 16.0), (-1, 1, 3.0 / 16.0), (0, 1, 5.0 / 16.0), (1, 1, 1.0 / 16.0))


@dataclass(frozen=True)
class PrototypeConfig:
    quality: str = DEFAULT_QUALITY
    color: str = DEFAULT_COLOR
    cols: int = 80
    rows: int = 24
    cell_aspect: float = h.DEFAULT_CELL_ASPECT
    cell_px_w: int = h.DEFAULT_CELL_PX_W
    grayscale: bool = False
    error_diffusion: bool = False
    two_pass: bool = False
    manifest_path: str = str(gm.DEFAULT_MANIFEST)
    rerank_k: int = DEFAULT_RERANK_K
    oklab_weight: float = DEFAULT_OKLAB_WEIGHT

    @property
    def cell_w(self) -> int:
        return max(1, int(round(self.cell_px_w)))

    @property
    def cell_h(self) -> int:
        return max(1, int(round(self.cell_w * self.cell_aspect)))


@dataclass(frozen=True)
class GlyphCell:
    char: str
    fg: tuple[int, int, int]
    bg: tuple[int, int, int]


@dataclass
class PrototypeRenderResult:
    stdout: bytes
    cells: list[list[GlyphCell]]
    elapsed_ms: float
    grid_cols: int
    grid_rows: int
    native_w: int
    native_h: int
    common_w: int
    common_h: int


@functools.lru_cache(maxsize=32)
def _tier_masks(
    manifest_path: str,
    cell_w: int,
    cell_h: int,
    mode: str,
    quality: str,
) -> tuple[gm.GlyphAtlas, np.ndarray, dict[str, np.ndarray], np.ndarray]:
    atlas = gm.load_atlas(manifest_path, cell_w, cell_h)
    indices = atlas.candidates(mode, quality)
    masks = atlas.masks[indices].astype(np.float64)
    inv = 1.0 - masks
    g00 = np.sum(inv * inv, axis=1)
    g01 = np.sum(inv * masks, axis=1)
    g11 = np.sum(masks * masks, axis=1)
    det = g00 * g11 - g01 * g01
    stats = {
        "g00": g00,
        "g01": g01,
        "g11": g11,
        "det": det,
        "sum_a": np.sum(masks, axis=1),
    }
    return atlas, masks, stats, indices


def _palette_entries(color: str, grayscale: bool) -> list[tuple[int, tuple[int, int, int]]] | None:
    if color == "truecolor":
        return None
    if color == "16":
        base = h.PAL16
    elif color == "256":
        base = h.PAL256
    else:
        raise ValueError(f"unknown color mode: {color}")
    if grayscale:
        return [
            (index, tuple(rgb))
            for index, rgb in enumerate(base)
            if rgb[0] == rgb[1] == rgb[2]
        ]
    return [(index, tuple(rgb)) for index, rgb in enumerate(base)]


def _linear_to_srgb_rgb(linear: np.ndarray) -> np.ndarray:
    srgb = h.linear_to_srgb_np(np.clip(linear, 0.0, 1.0))
    return np.clip(np.round(srgb * 255.0), 0, 255).astype(np.uint8)


def _linear_to_oklab_np(linear: np.ndarray) -> np.ndarray:
    lin = np.clip(linear, 0.0, 1.0).astype(np.float32)
    r, g, b = lin[..., 0], lin[..., 1], lin[..., 2]
    l = np.cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
    m = np.cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
    s = np.cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
    return np.stack(
        [
            0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
            1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
            0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s,
        ],
        axis=-1,
    )


def _k_for(config: "PrototypeConfig", n: int) -> int:
    per_quality = {
        "fastest": 4,
        "fast": 4,
        "decent": 6,
        "quality": 8,
        "highquality": config.rerank_k,
    }
    return min(max(1, per_quality.get(config.quality, config.rerank_k)), n)


def _nearest_palette(
    rgb: np.ndarray,
    entries: list[tuple[int, tuple[int, int, int]]],
) -> tuple[np.ndarray, np.ndarray]:
    palette = np.asarray([item[1] for item in entries], dtype=np.float64)
    indices = np.asarray([item[0] for item in entries], dtype=np.int32)
    delta = rgb.astype(np.float64)[:, None, :] - palette[None, :, :]
    dist = np.sum(delta * delta, axis=-1)
    best = np.argmin(dist, axis=1)
    return indices[best], palette[best].astype(np.uint8)


def _quantize_color(rgb: np.ndarray, entries) -> tuple[tuple[int, int, int], int | None]:
    flat = np.asarray(rgb, dtype=np.float64).reshape(3)
    if entries is None:
        return tuple(int(v) for v in flat), None
    idx, pal_rgb = _nearest_palette(flat.reshape(1, 3), entries)
    return tuple(int(v) for v in pal_rgb[0]), int(idx[0])


def _cell_target_linear(target_u8: np.ndarray, config: PrototypeConfig) -> np.ndarray:
    if target_u8.ndim != 3 or target_u8.shape[2] != 3:
        raise ValueError(f"target must be RGB image, got shape {target_u8.shape}")
    cell_w, cell_h = config.cell_w, config.cell_h
    height, width = target_u8.shape[:2]
    if width % cell_w or height % cell_h:
        raise ValueError(
            f"target size {width}x{height} is not divisible by cell {cell_w}x{cell_h}"
        )
    rows, cols = height // cell_h, width // cell_w
    linear = h.srgb_to_linear_np(target_u8.astype(np.float32) / 255.0)
    return (
        linear.reshape(rows, cell_h, cols, cell_w, 3)
        .transpose(0, 2, 1, 3, 4)
        .reshape(rows, cols, cell_h * cell_w, 3)
        .astype(np.float64)
    )


def _fit_colors_for_masks(
    target: np.ndarray,
    masks: np.ndarray,
    stats: dict[str, np.ndarray],
) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Closed-form least-squares fg/bg for every candidate coverage mask."""
    t_f = masks @ target  # (N, 3)
    sum_t = np.sum(target, axis=0)  # (3,)
    t_b = sum_t[None, :] - t_f
    g00 = stats["g00"]
    g01 = stats["g01"]
    g11 = stats["g11"]
    det = stats["det"]
    safe_det = np.where(det > 1e-9, det, 1.0)
    fg = (g00[:, None] * t_f - g01[:, None] * t_b) / safe_det[:, None]
    bg = (g11[:, None] * t_b - g01[:, None] * t_f) / safe_det[:, None]
    mean_t = sum_t / target.shape[0]
    zero_mask = g11 <= 1e-9
    full_mask = g00 <= 1e-9
    if np.any(zero_mask):
        bg[zero_mask] = mean_t
        fg[zero_mask] = mean_t
    if np.any(full_mask):
        fg[full_mask] = mean_t
        bg[full_mask] = mean_t
    fg = np.clip(fg, 0.0, 1.0)
    bg = np.clip(bg, 0.0, 1.0)

    p = target.shape[0]
    sum_t2 = float(np.sum(target * target))
    term1 = p * np.einsum("ij,ij->i", bg, bg) - 2.0 * (bg @ sum_t) + sum_t2
    diff = fg - bg
    term2 = 2.0 * np.einsum("ij,ij->i", diff, bg * stats["sum_a"][:, None] - t_f)
    term3 = np.einsum("ij,ij->i", diff, diff) * stats["g11"]
    sse = term1 + term2 + term3
    return fg, bg, np.maximum(sse, 0.0) / (p * 3.0)


def _fixed_color_mse(
    target: np.ndarray,
    masks: np.ndarray,
    stats: dict[str, np.ndarray],
    fg: np.ndarray,
    bg: np.ndarray,
) -> np.ndarray:
    t_f = masks @ target
    sum_t = np.sum(target, axis=0)
    p = target.shape[0]
    sum_t2 = float(np.sum(target * target))
    term1 = p * np.dot(bg, bg) - 2.0 * np.dot(bg, sum_t) + sum_t2
    diff = fg - bg
    term2 = 2.0 * np.einsum("ij,j->i", bg[None, :] * stats["sum_a"][:, None] - t_f, diff)
    term3 = float(np.dot(diff, diff)) * stats["g11"]
    return np.maximum(term1 + term2 + term3, 0.0) / (p * 3.0)


def _score_oklab(
    predicted_linear: np.ndarray,
    target_lab: np.ndarray,
    oklab_weight: float,
    base_mse: np.ndarray,
) -> np.ndarray:
    if oklab_weight <= 0.0:
        return base_mse
    pred_lab = _linear_to_oklab_np(predicted_linear)
    de2 = np.mean(np.sum((pred_lab - target_lab[None, :, :]) ** 2, axis=-1), axis=1)
    return base_mse + oklab_weight * de2


def _target_lab_for_cell(target: np.ndarray, cell_h: int, cell_w: int) -> np.ndarray:
    return _linear_to_oklab_np(target.reshape(cell_h, cell_w, 3)).reshape(cell_h * cell_w, 3)


def _select_single(
    target: np.ndarray,
    masks: np.ndarray,
    stats: dict[str, np.ndarray],
    atlas: gm.GlyphAtlas,
    indices: np.ndarray,
    config: PrototypeConfig,
    entries,
    target_lab: np.ndarray,
    cell_h: int,
    cell_w: int,
) -> tuple[GlyphCell, np.ndarray]:
    fg, bg, mse = _fit_colors_for_masks(target, masks, stats)
    k = _k_for(config, len(indices))
    short = np.argpartition(mse, k - 1)[:k]
    short = short[np.lexsort((short, mse[short]))]
    fg_lin = fg[short]
    bg_lin = bg[short]
    fg_srgb = _linear_to_srgb_rgb(fg_lin)
    bg_srgb = _linear_to_srgb_rgb(bg_lin)
    if entries is not None:
        _, fg_srgb = _nearest_palette(fg_srgb, entries)
        _, bg_srgb = _nearest_palette(bg_srgb, entries)
    fg_used = h.srgb_to_linear_np(fg_srgb.astype(np.float32) / 255.0).astype(np.float64)
    bg_used = h.srgb_to_linear_np(bg_srgb.astype(np.float32) / 255.0).astype(np.float64)
    masks_short = masks[short]
    preds = bg_used[:, None, :] + masks_short[:, :, None] * (fg_used - bg_used)[:, None, :]
    actual_mse = np.mean((preds - target[None, :, :]) ** 2, axis=(1, 2))
    scores = _score_oklab(preds, target_lab, config.oklab_weight, actual_mse)
    order = np.lexsort((indices[short], scores))
    best_pos = int(order[0])
    best_local = int(short[best_pos])
    cell = GlyphCell(
        atlas.specs[int(indices[best_local])].char,
        tuple(int(v) for v in fg_srgb[best_pos]),
        tuple(int(v) for v in bg_srgb[best_pos]),
    )
    return cell, preds[best_pos].reshape(cell_h, cell_w, 3)


def _fixed_colors_for_target(target: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
    luminance = target @ np.asarray([0.2126, 0.7152, 0.0722], dtype=np.float64)
    order = np.argsort(luminance, kind="stable")
    half = max(1, len(order) // 2)
    dark = target[order[:half]]
    bright = target[order[half:]] if half < len(order) else target[order[-1:]]
    return np.mean(bright, axis=0), np.mean(dark, axis=0)


def _select_fixed_colors(
    target: np.ndarray,
    masks: np.ndarray,
    stats: dict[str, np.ndarray],
    atlas: gm.GlyphAtlas,
    indices: np.ndarray,
    config: PrototypeConfig,
    fg_lin: np.ndarray,
    bg_lin: np.ndarray,
    target_lab: np.ndarray,
    cell_h: int,
    cell_w: int,
) -> tuple[GlyphCell, np.ndarray]:
    mse = _fixed_color_mse(target, masks, stats, fg_lin, bg_lin)
    k = _k_for(config, len(indices))
    short = np.argpartition(mse, k - 1)[:k]
    short = short[np.lexsort((short, mse[short]))]
    masks_sel = masks[short]
    preds = bg_lin[None, None, :] + masks_sel[:, :, None] * (fg_lin - bg_lin)[None, None, :]
    scores = _score_oklab(preds, target_lab, config.oklab_weight, mse[short])
    order = np.lexsort((indices[short], scores))
    best_local = int(short[int(order[0])])
    spec = atlas.specs[int(indices[best_local])]
    fg_rgb = tuple(int(v) for v in _linear_to_srgb_rgb(fg_lin.reshape(1, 3))[0])
    bg_rgb = tuple(int(v) for v in _linear_to_srgb_rgb(bg_lin.reshape(1, 3))[0])
    pred = preds[int(order[0])]
    return GlyphCell(spec.char, fg_rgb, bg_rgb), pred.reshape(cell_h, cell_w, 3)


def _quantize_fixed_colors(
    target: np.ndarray,
    entries,
    config: PrototypeConfig,
) -> tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray]:
    fg_lin, bg_lin = _fixed_colors_for_target(target)
    fg_rgb_arr = _linear_to_srgb_rgb(fg_lin.reshape(1, 3))
    bg_rgb_arr = _linear_to_srgb_rgb(bg_lin.reshape(1, 3))
    fg_rgb, fg_index = _quantize_color(fg_rgb_arr, entries)
    bg_rgb, bg_index = _quantize_color(bg_rgb_arr, entries)
    fg_used = h.srgb_to_linear_np(np.asarray(fg_rgb, dtype=np.float32) / 255.0).astype(np.float64)
    bg_used = h.srgb_to_linear_np(np.asarray(bg_rgb, dtype=np.float32) / 255.0).astype(np.float64)
    return fg_used, bg_used, fg_rgb, bg_rgb


def _diffuse(
    work: np.ndarray,
    cy: int,
    cx: int,
    residual: np.ndarray,
) -> None:
    rows, cols = work.shape[:2]
    for dx, dy, weight in DIFFUSION_WEIGHTS:
        ny, nx = cy + dy, cx + dx
        if 0 <= ny < rows and 0 <= nx < cols:
            work[ny, nx] += residual * weight


def select_cells(
    target_u8: np.ndarray,
    mode: str,
    config: PrototypeConfig,
) -> tuple[list[list[GlyphCell]], gm.GlyphAtlas]:
    if mode not in PROTOTYPE_MODES:
        raise ValueError(f"prototype mode must be one of {PROTOTYPE_MODES}, got {mode!r}")
    atlas, masks, stats, indices = _tier_masks(
        str(Path(config.manifest_path).resolve()),
        config.cell_w,
        config.cell_h,
        mode,
        config.quality,
    )
    work = _cell_target_linear(target_u8, config)
    rows, cols = work.shape[:2]
    entries = _palette_entries(config.color, config.grayscale)
    result: list[list[GlyphCell]] = [[None] * cols for _ in range(rows)]  # type: ignore[list-item]
    fixed_labs = None if config.error_diffusion else _linear_to_oklab_np(work)

    if config.two_pass:
        fixed_colors: list[list[tuple[np.ndarray, np.ndarray, tuple[int, int, int], tuple[int, int, int]]]] = []
        for cy in range(rows):
            row_colors = []
            for cx in range(cols):
                fg_lin, bg_lin, fg_rgb, bg_rgb = _quantize_fixed_colors(work[cy, cx], entries, config)
                row_colors.append((fg_lin, bg_lin, fg_rgb, bg_rgb))
            fixed_colors.append(row_colors)
        for cy in range(rows):
            for cx in range(cols):
                target = work[cy, cx]
                fg_lin, bg_lin, fg_rgb, bg_rgb = fixed_colors[cy][cx]
                target_lab = (
                    fixed_labs[cy, cx]
                    if fixed_labs is not None
                    else _target_lab_for_cell(target, config.cell_h, config.cell_w)
                )
                cell, pred = _select_fixed_colors(
                    target, masks, stats, atlas, indices, config,
                    fg_lin, bg_lin, target_lab, config.cell_h, config.cell_w,
                )
                if entries is not None:
                    cell = GlyphCell(cell.char, fg_rgb, bg_rgb)
                result[cy][cx] = cell
                if config.error_diffusion:
                    _diffuse(work, cy, cx, target - pred.reshape(-1, 3))
        return result, atlas

    for cy in range(rows):
        for cx in range(cols):
            target = work[cy, cx]
            target_lab = (
                fixed_labs[cy, cx]
                if fixed_labs is not None
                else _target_lab_for_cell(target, config.cell_h, config.cell_w)
            )
            cell, pred = _select_single(
                target, masks, stats, atlas, indices, config, entries,
                target_lab, config.cell_h, config.cell_w,
            )
            result[cy][cx] = cell
            if config.error_diffusion:
                _diffuse(work, cy, cx, target - pred.reshape(-1, 3))
    return result, atlas


def _palette_index_map(color: str, grayscale: bool) -> dict[tuple[int, int, int], int]:
    entries = _palette_entries(color, grayscale)
    if entries is None:
        return {}
    out: dict[tuple[int, int, int], int] = {}
    for index, rgb in entries:
        out.setdefault(tuple(rgb), index)
    return out


def _sgr_set_fg(color_mode: str, rgb: tuple[int, int, int], index: int | None) -> str:
    r, g, b = rgb
    if color_mode == "truecolor":
        return f"\x1b[38;2;{r};{g};{b}m"
    if color_mode == "256":
        return f"\x1b[38;5;{int(index or 0)}m"
    idx = int(index or 0)
    code = 30 + idx if idx < 8 else 90 + (idx - 8)
    return f"\x1b[{code}m"


def _sgr_set_bg(color_mode: str, rgb: tuple[int, int, int], index: int | None) -> str:
    r, g, b = rgb
    if color_mode == "truecolor":
        return f"\x1b[48;2;{r};{g};{b}m"
    if color_mode == "256":
        return f"\x1b[48;5;{int(index or 0)}m"
    idx = int(index or 0)
    code = 40 + idx if idx < 8 else 100 + (idx - 8)
    return f"\x1b[{code}m"


def cells_to_ansi(cells: list[list[GlyphCell]], config: PrototypeConfig) -> bytes:
    index_map = _palette_index_map(config.color, config.grayscale)
    out: list[str] = []
    cur_fg: tuple[int, int, int] | None = None
    cur_bg: tuple[int, int, int] | None = None
    for row in cells:
        for cell in row:
            if cell.fg != cur_fg:
                idx = None if config.color == "truecolor" else index_map.get(tuple(cell.fg))
                out.append(_sgr_set_fg(config.color, cell.fg, idx))
                cur_fg = cell.fg
            if cell.bg != cur_bg:
                idx = None if config.color == "truecolor" else index_map.get(tuple(cell.bg))
                out.append(_sgr_set_bg(config.color, cell.bg, idx))
                cur_bg = cell.bg
            out.append(cell.char)
        out.append("\n")
    out.append("\x1b[0m")
    return "".join(out).encode("utf-8")


def _grid_geometry(image_path: Path, config: PrototypeConfig) -> tuple[int, int, int, int, int, int]:
    with Image.open(image_path) as image:
        image_size = image.size
    cell_w, cell_h = config.cell_w, config.cell_h
    common_w, common_h = h.common_grid_size(
        image_size,
        config.cols,
        config.rows,
        config.cell_aspect,
        cell_w,
    )
    grid_cols = min(config.cols, max(1, math.ceil(common_w / cell_w)))
    grid_rows = min(config.rows, max(1, math.ceil(common_h / cell_h)))
    return grid_cols, grid_rows, grid_cols * cell_w, grid_rows * cell_h, common_w, common_h


def render_image(image_path: str | Path, mode: str, config: PrototypeConfig) -> PrototypeRenderResult:
    if mode not in PROTOTYPE_MODES:
        raise ValueError(f"prototype mode must be one of {PROTOTYPE_MODES}, got {mode!r}")
    path = Path(image_path)
    grid_cols, grid_rows, native_w, native_h, common_w, common_h = _grid_geometry(path, config)
    target = h.prepare_target(str(path), native_w, native_h, config.grayscale)
    start = time.perf_counter()
    cells, _atlas = select_cells(target, mode, config)
    stdout = cells_to_ansi(cells, config)
    elapsed_ms = (time.perf_counter() - start) * 1000.0
    return PrototypeRenderResult(
        stdout=stdout,
        cells=cells,
        elapsed_ms=elapsed_ms,
        grid_cols=grid_cols,
        grid_rows=grid_rows,
        native_w=native_w,
        native_h=native_h,
        common_w=common_w,
        common_h=common_h,
    )


def render_to_image(
    image_path: str | Path,
    mode: str,
    config: PrototypeConfig,
) -> tuple[np.ndarray, PrototypeRenderResult]:
    result = render_image(image_path, mode, config)
    atlas = gm.load_atlas(config.manifest_path, config.cell_w, config.cell_h)
    raster = ansi_image.ansi_to_image(result.stdout, atlas)
    common = h.resize_raster(raster, result.common_w, result.common_h, nearest=True)
    return common, result
