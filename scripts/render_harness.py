#!/usr/bin/env python3
"""Shared PTY renderer, ANSI parser, and image comparison helpers."""

from __future__ import annotations

import ast
import fcntl
import functools
import os
import pty
import re
import select
import struct
import subprocess
import tempfile
import termios
import threading
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Iterable

import numpy as np
from PIL import Image, ImageDraw, ImageFont


REPO_ROOT = Path(__file__).resolve().parent.parent

MODES = ("ascii", "full", "half", "quadrant", "braille", "sextant", "octant")
COLORS = ("truecolor", "256", "16")
QUALITIES = ("fastest", "fast", "decent", "quality", "highquality")

# Terminal cell height / width used when the PTY does not report pixel sizes.
DEFAULT_CELL_ASPECT = 2.0
# Physical pixels per terminal cell used to reconstruct a common comparison grid.
# Width must be large enough to retain subpixel structure; height is derived from
# the cell aspect. Both are independent of the render mode.
DEFAULT_CELL_PX_W = 6

SUB_PIXELS = {
    "ascii": (1, 1),
    "full": (1, 1),
    "half": (1, 2),
    "quadrant": (2, 2),
    "braille": (2, 4),
    "sextant": (2, 3),
    "octant": (2, 4),
}

PAL16 = [
    (0, 0, 0),
    (128, 0, 0),
    (0, 128, 0),
    (128, 128, 0),
    (0, 0, 128),
    (128, 0, 128),
    (0, 128, 128),
    (192, 192, 192),
    (128, 128, 128),
    (255, 0, 0),
    (0, 255, 0),
    (255, 255, 0),
    (0, 0, 255),
    (255, 0, 255),
    (0, 255, 255),
    (255, 255, 255),
]

CUBE = [0, 95, 135, 175, 215, 255]
PAL256: list[tuple[int, int, int]] = list(PAL16)
for _r in range(6):
    for _g in range(6):
        for _b in range(6):
            PAL256.append((CUBE[_r], CUBE[_g], CUBE[_b]))
for _i in range(24):
    _v = 8 + _i * 10
    PAL256.append((_v, _v, _v))

assert len(PAL256) == 256


def _parse_odin_rune_table(src: str, name: str) -> list[int]:
    match = re.search(rf"{name}\s*:=\s*\[\d+\]rune\s*\{{(.*?)\}}", src, re.S)
    if not match:
        raise RuntimeError(f"Could not find {name} in render/glyphs.odin")
    tokens = re.findall(r"0x[0-9A-Fa-f]+|'(?:\\.|[^'\\])'", match.group(1))
    values: list[int] = []
    for token in tokens:
        if token.startswith("0x"):
            values.append(int(token, 16))
        else:
            values.append(ord(ast.literal_eval(token)))
    return values


def _load_glyph_data() -> tuple[dict[str, dict[str, int]], str, dict[str, float]]:
    src = (REPO_ROOT / "render" / "glyphs.odin").read_text(encoding="utf-8")

    octant = _parse_odin_rune_table(src, "OCTANT_CODEPOINTS")
    quadrant = _parse_odin_rune_table(src, "QUADRANT_CODEPOINTS")

    glyph_maps: dict[str, dict[str, int]] = {}
    glyph_maps["quadrant"] = {chr(cp): idx for idx, cp in enumerate(quadrant)}
    glyph_maps["octant"] = {chr(cp): idx for idx, cp in enumerate(octant)}

    braille_bits = ((0x01, 0x08), (0x02, 0x10), (0x04, 0x20), (0x40, 0x80))
    braille: dict[str, int] = {}
    for mask in range(256):
        if mask == 0:
            ch = " "
        elif mask == 0xFF:
            ch = "\u2588"
        else:
            bmask = 0
            for dy in range(4):
                for dx in range(2):
                    if mask & (1 << (dy * 2 + dx)):
                        bmask |= braille_bits[dy][dx]
            ch = chr(0x2800 + bmask)
        braille[ch] = mask
    glyph_maps["braille"] = braille

    sextant: dict[str, int] = {}
    for mask in range(64):
        if mask == 0:
            ch = " "
        elif mask == 21:
            ch = "\u258C"
        elif mask == 42:
            ch = "\u2590"
        elif mask == 63:
            ch = "\u2588"
        else:
            offset = mask - 1
            if mask > 21:
                offset -= 1
            if mask > 42:
                offset -= 1
            ch = chr(0x1FB00 + offset)
        sextant[ch] = mask
    glyph_maps["sextant"] = sextant

    ramp_match = re.search(r'ASCII_RAMP\s*(?::=|::)\s*"((?:\\.|[^"])*)"', src)
    density_match = re.search(
        r"ASCII_RAMP_DENSITY\s*:=\s*\[\d+\]f32\s*\{(.*?)\}", src, re.S
    )
    if not ramp_match or not density_match:
        raise RuntimeError("Could not parse ASCII ramp from render/glyphs.odin")
    ramp = ast.literal_eval('"' + ramp_match.group(1) + '"')
    densities = [float(x) for x in re.findall(r"[-+]?\d*\.\d+|\d+", density_match.group(1))]
    ascii_density = dict(zip(ramp, densities))

    return glyph_maps, ramp, ascii_density


GLYPH_MAPS, ASCII_RAMP, ASCII_DENSITY = _load_glyph_data()

DEFAULT_FG = (255, 255, 255)
DEFAULT_BG = (0, 0, 0)


def build_binary(
    out_path: Path | str = REPO_ROOT / "build" / "imagetext",
    force: bool = False,
) -> Path:
    out_path = Path(out_path)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    if force:
        out_path.unlink(missing_ok=True)
    if not out_path.exists() or out_path.stat().st_mtime < max(
        (REPO_ROOT / "main.odin").stat().st_mtime,
        max((p.stat().st_mtime for p in REPO_ROOT.glob("**/*.odin")), default=0),
        max((p.stat().st_mtime for p in (REPO_ROOT / "build").glob("*.a")), default=0),
    ):
        subprocess.run(
            ["odin", "build", ".", "-o:speed", f"-out:{out_path}"],
            cwd=REPO_ROOT,
            check=True,
        )
    return out_path


@dataclass
class RenderResult:
    stdout: bytes
    stderr: str
    returncode: int
    elapsed_ms: float
    cols: int
    rows: int


def terminal_pixels_for_aspect(
    cols: int,
    rows: int,
    cell_aspect: float,
    xpixel: int = 0,
    ypixel: int = 0,
) -> tuple[int, int]:
    """Returns PTY pixel dimensions that make ImageText detect cell_aspect."""
    if xpixel > 0 and ypixel > 0:
        return xpixel, ypixel
    width = max(1, cols) * 10
    height = max(1, round(max(1, rows) * 10 * cell_aspect))
    return width, height


def run_render(
    binary: Path | str,
    image_path: Path | str,
    args: Iterable[str],
    cols: int = 80,
    rows: int = 24,
    xpixel: int = 0,
    ypixel: int = 0,
    timeout: float = 120.0,
    cell_aspect: float | None = None,
) -> RenderResult:
    if cell_aspect is not None and xpixel == 0 and ypixel == 0:
        xpixel, ypixel = terminal_pixels_for_aspect(cols, rows, cell_aspect)
    cmd = [str(binary), str(image_path), *[str(a) for a in args]]
    master, slave = pty.openpty()
    try:
        fcntl.ioctl(
            slave,
            termios.TIOCSWINSZ,
            struct.pack("HHHH", rows, cols, xpixel, ypixel),
        )
        with tempfile.TemporaryFile() as err_file:
            start = time.perf_counter()
            proc = subprocess.Popen(
                cmd,
                cwd=REPO_ROOT,
                stdin=slave,
                stdout=slave,
                stderr=err_file,
                close_fds=True,
            )
            os.close(slave)
            slave = -1
            out = bytearray()
            deadline = time.monotonic() + timeout
            while True:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    proc.kill()
                    proc.wait()
                    raise TimeoutError(f"Render timed out: {' '.join(cmd)}")
                ready, _, _ = select.select([master], [], [], remaining)
                if not ready:
                    continue
                try:
                    data = os.read(master, 65536)
                except OSError:
                    break
                if not data:
                    break
                out.extend(data)
            rc = proc.wait(timeout=max(1.0, deadline - time.monotonic()))
            elapsed_ms = (time.perf_counter() - start) * 1000.0
            err_file.seek(0)
            stderr = err_file.read().decode("utf-8", "replace")
            return RenderResult(bytes(out), stderr, rc, elapsed_ms, cols, rows)
    finally:
        if slave >= 0:
            os.close(slave)
        os.close(master)


@dataclass
class Cell:
    char: str
    fg: tuple[int, int, int]
    bg: tuple[int, int, int]


@dataclass
class ParsedOutput:
    rows: list[list[Cell]]
    reset_count: int
    sgr_count: int

    @property
    def cols(self) -> int:
        return max((len(r) for r in self.rows), default=0)


def _apply_sgr(
    params: str,
    fg: tuple[int, int, int],
    bg: tuple[int, int, int],
) -> tuple[tuple[int, int, int], tuple[int, int, int], int]:
    if not params:
        vals = [0]
    else:
        vals = []
        for part in params.split(";"):
            vals.append(int(part) if part else 0)
    i = 0
    resets = 0
    while i < len(vals):
        v = vals[i]
        if v == 0:
            fg, bg = DEFAULT_FG, DEFAULT_BG
            resets += 1
        elif v == 39:
            fg = DEFAULT_FG
        elif v == 49:
            bg = DEFAULT_BG
        elif 30 <= v <= 37:
            fg = PAL16[v - 30]
        elif 90 <= v <= 97:
            fg = PAL16[v - 90 + 8]
        elif 40 <= v <= 47:
            bg = PAL16[v - 40]
        elif 100 <= v <= 107:
            bg = PAL16[v - 100 + 8]
        elif v in (38, 48):
            target_is_fg = v == 38
            if i + 1 < len(vals):
                mode = vals[i + 1]
                if mode == 5 and i + 2 < len(vals):
                    idx = vals[i + 2]
                    color = PAL256[idx & 0xFF]
                    if target_is_fg:
                        fg = color
                    else:
                        bg = color
                    i += 2
                elif mode == 2 and i + 4 < len(vals):
                    color = (vals[i + 2], vals[i + 3], vals[i + 4])
                    if target_is_fg:
                        fg = color
                    else:
                        bg = color
                    i += 4
        i += 1
    return fg, bg, resets


def parse_ansi(data: bytes) -> ParsedOutput:
    text = data.decode("utf-8", "replace")
    rows: list[list[Cell]] = []
    row: list[Cell] = []
    fg, bg = DEFAULT_FG, DEFAULT_BG
    resets = 0
    sgr_count = 0
    i = 0
    n = len(text)
    while i < n:
        ch = text[i]
        if ch == "\x1b":
            if i + 1 < n and text[i + 1] == "[":
                j = i + 2
                while j < n and not ("@" <= text[j] <= "~"):
                    j += 1
                if j < n:
                    params = text[i + 2 : j]
                    final = text[j]
                    i = j + 1
                    if final == "m":
                        fg, bg, count = _apply_sgr(params, fg, bg)
                        resets += count
                        sgr_count += 1
                    continue
            i += 1
            continue
        if ch == "\n":
            if row:
                rows.append(row)
                row = []
            i += 1
            continue
        if ch == "\r":
            i += 1
            continue
        if ord(ch) < 32:
            i += 1
            continue
        row.append(Cell(ch, fg, bg))
        i += 1
    if row:
        rows.append(row)
    return ParsedOutput(rows, resets, sgr_count)


def srgb_to_linear_np(values: np.ndarray) -> np.ndarray:
    return np.where(
        values <= 0.04045,
        values / 12.92,
        ((values + 0.055) / 1.055) ** 2.4,
    )


def linear_to_srgb_np(values: np.ndarray) -> np.ndarray:
    values = np.clip(values, 0.0, 1.0)
    return np.where(
        values <= 0.0031308,
        values * 12.92,
        1.055 * (values ** (1.0 / 2.4)) - 0.055,
    )


def _linear_blend(fg: tuple[int, int, int], bg: tuple[int, int, int], t: float) -> tuple[int, int, int]:
    fg_lin = srgb_to_linear_np(np.asarray(fg, dtype=np.float32) / 255.0)
    bg_lin = srgb_to_linear_np(np.asarray(bg, dtype=np.float32) / 255.0)
    out = linear_to_srgb_np(bg_lin * (1.0 - t) + fg_lin * t)
    return tuple(int(round(float(v) * 255.0)) for v in out)


def render_raster(cells: list[list[Cell]], mode: str) -> np.ndarray:
    """Returns the logical subpixel raster as uint8 RGB, shape (H, W, 3)."""
    if mode not in SUB_PIXELS:
        raise ValueError(f"Unsupported mode for rasterization: {mode}")
    if not cells:
        return np.zeros((0, 0, 3), dtype=np.uint8)
    width = max(len(r) for r in cells)
    sw, sh = SUB_PIXELS[mode]
    out = np.zeros((len(cells) * sh, width * sw, 3), dtype=np.uint8)
    glyph_map = GLYPH_MAPS.get(mode, {})

    for cy, row in enumerate(cells):
        for cx, cell in enumerate(row):
            oy = cy * sh
            ox = cx * sw
            if mode == "full":
                out[oy : oy + sh, ox : ox + sw] = cell.bg
            elif mode == "half":
                out[oy, ox : ox + sw] = cell.bg
                out[oy + 1, ox : ox + sw] = cell.fg
            elif mode == "ascii":
                color = _linear_blend(cell.fg, cell.bg, ASCII_DENSITY.get(cell.char, 0.0))
                out[oy, ox] = color
            else:
                mask = glyph_map.get(cell.char, 0)
                for dy in range(sh):
                    for dx in range(sw):
                        color = cell.fg if (mask & (1 << (dy * sw + dx))) else cell.bg
                        out[oy + dy, ox + dx] = color
    return out


def physical_cell_size(
    cell_aspect: float = DEFAULT_CELL_ASPECT,
    cell_px_w: int = DEFAULT_CELL_PX_W,
) -> tuple[int, int]:
    """Physical (width, height) in common-grid pixels for one terminal cell."""
    if cell_aspect <= 0:
        raise ValueError(f"cell_aspect must be positive, got {cell_aspect}")
    width = max(1, int(round(cell_px_w)))
    height = max(1, int(round(width * cell_aspect)))
    return width, height


def common_grid_size(
    image_size: tuple[int, int],
    cols: int,
    rows: int,
    cell_aspect: float = DEFAULT_CELL_ASPECT,
    cell_px_w: int = DEFAULT_CELL_PX_W,
) -> tuple[int, int]:
    """Physical pixel grid of an image aspect-fitted into a terminal area.

    The returned (width, height) depends only on the source image aspect, the
    terminal cell area, and the cell aspect, not on the render mode. Every mode
    is resampled onto this same physical grid so metrics compare identical
    target dimensions and the same physical image footprint.
    """
    img_w, img_h = image_size
    cell_w, cell_h = physical_cell_size(cell_aspect, cell_px_w)
    max_w = max(1, cols * cell_w)
    max_h = max(1, rows * cell_h)
    scale = min(max_w / img_w, max_h / img_h)
    dst_w = max(1, int(round(img_w * scale)))
    dst_h = max(1, int(round(img_h * scale)))
    return dst_w, dst_h


BRAILLE_DOT_RADIUS_RATIO = 0.30
BRAILLE_SUPERSAMPLE = 4


@functools.lru_cache(maxsize=32)
def _braille_dot_alpha(
    cell_w: int,
    cell_h: int,
    radius_ratio: float = BRAILLE_DOT_RADIUS_RATIO,
    supersample: int = BRAILLE_SUPERSAMPLE,
) -> np.ndarray:
    """Coverage alpha of each of the 8 braille dots inside a physical cell.

    Real terminal braille glyphs are round, spaced dots rather than solid
    rectangular subpixels. Each dot is modelled as a circle centered in its
    2x4 subcell with diameter 2*radius_ratio of the dot spacing; the returned
    array has shape (8, cell_h, cell_w) with values in [0, 1].
    """
    sw, sh = 2, 4
    sub_w = cell_w / sw
    sub_h = cell_h / sh
    radius = radius_ratio * min(sub_w, sub_h)
    offs = (np.arange(supersample, dtype=np.float64) + 0.5) / supersample
    ys = (np.arange(cell_h, dtype=np.float64)[:, None] + offs[None, :]).reshape(-1)
    xs = (np.arange(cell_w, dtype=np.float64)[:, None] + offs[None, :]).reshape(-1)
    gy, gx = np.meshgrid(ys, xs, indexing="ij")
    dots = np.zeros((sh * sw, cell_h, cell_w), dtype=np.float32)
    for dy in range(sh):
        for dx in range(sw):
            cx = (dx + 0.5) * sub_w
            cy = (dy + 0.5) * sub_h
            inside = (gx - cx) ** 2 + (gy - cy) ** 2 <= radius * radius
            cov = inside.reshape(cell_h, supersample, cell_w, supersample).mean(axis=(1, 3))
            dots[dy * sw + dx] = cov.astype(np.float32)
    return dots


def _reconstruct_braille_physical(
    cells: list[list[Cell]],
    cell_w: int,
    cell_h: int,
) -> np.ndarray:
    cell_rows = len(cells)
    cell_cols = max(len(r) for r in cells)
    fg = np.zeros((cell_rows, cell_cols, 3), dtype=np.float32)
    bg = np.zeros((cell_rows, cell_cols, 3), dtype=np.float32)
    masks = np.zeros((cell_rows, cell_cols), dtype=np.int64)
    glyph_map = GLYPH_MAPS["braille"]
    for cy, row in enumerate(cells):
        for cx, cell in enumerate(row):
            masks[cy, cx] = glyph_map.get(cell.char, 0)
            fg[cy, cx] = cell.fg
            bg[cy, cx] = cell.bg
    dots = _braille_dot_alpha(cell_w, cell_h).reshape(8, cell_h * cell_w)
    present = ((masks[..., None] >> np.arange(8)) & 1).astype(np.float32)
    coverage = np.tensordot(present, dots, axes=([2], [0])).reshape(
        cell_rows, cell_cols, cell_h, cell_w
    )
    coverage = np.clip(coverage, 0.0, 1.0)
    fg_lin = srgb_to_linear_np(fg / 255.0)
    bg_lin = srgb_to_linear_np(bg / 255.0)
    blend = bg_lin[:, :, :, None, None] * (1.0 - coverage[:, :, None, :, :]) + \
        fg_lin[:, :, :, None, None] * coverage[:, :, None, :, :]
    blend = blend.transpose(0, 3, 1, 4, 2).reshape(
        cell_rows * cell_h, cell_cols * cell_w, 3
    )
    srgb = linear_to_srgb_np(np.clip(blend, 0.0, 1.0))
    return (srgb * 255.0 + 0.5).astype(np.uint8)


def reconstruct_physical(
    cells: list[list[Cell]],
    mode: str,
    cell_aspect: float = DEFAULT_CELL_ASPECT,
    cell_px_w: int = DEFAULT_CELL_PX_W,
) -> np.ndarray:
    """Reconstructs a mode render on a physical pixel grid.

    Each terminal cell is expanded to (cell_px_w, cell_px_h) physical pixels;
    each logical subpixel in the mode's cell grid is mapped to the physical
    pixels whose centers fall inside it. This makes all modes occupy the same
    physical cell size regardless of their logical subpixel resolution.
    Braille is handled specially to model its round, spaced dot glyphs instead
    of treating them as solid rectangular octant subpixels.
    """
    if not cells:
        return np.zeros((0, 0, 3), dtype=np.uint8)
    cell_w, cell_h = physical_cell_size(cell_aspect, cell_px_w)
    if mode == "braille":
        return _reconstruct_braille_physical(cells, cell_w, cell_h)
    logical = render_raster(cells, mode)
    if logical.size == 0:
        return logical
    sw, sh = SUB_PIXELS[mode]
    cell_rows = len(cells)
    cell_cols = max(len(r) for r in cells)
    py = np.floor((np.arange(cell_h) + 0.5) * sh / cell_h).astype(np.intp)
    px = np.floor((np.arange(cell_w) + 0.5) * sw / cell_w).astype(np.intp)
    py = np.clip(py, 0, sh - 1)
    px = np.clip(px, 0, sw - 1)
    row_idx = (np.arange(cell_rows)[:, None] * sh + py[None, :]).ravel()
    col_idx = (np.arange(cell_cols)[:, None] * sw + px[None, :]).ravel()
    return logical[np.ix_(row_idx, col_idx)]


def resize_raster(raster: np.ndarray, width: int, height: int, nearest: bool = True) -> np.ndarray:
    if raster.shape[1] == width and raster.shape[0] == height:
        return raster
    resample = Image.Resampling.NEAREST if nearest else Image.Resampling.BILINEAR
    return np.asarray(
        Image.fromarray(raster, mode="RGB").resize((width, height), resample),
        dtype=np.uint8,
    )


def reconstruct_common(
    cells: list[list[Cell]],
    mode: str,
    common_w: int,
    common_h: int,
    cell_aspect: float = DEFAULT_CELL_ASPECT,
    cell_px_w: int = DEFAULT_CELL_PX_W,
) -> np.ndarray:
    """Reconstructs a render onto the shared physical common grid."""
    physical = reconstruct_physical(cells, mode, cell_aspect, cell_px_w)
    if physical.size == 0:
        return physical
    return resize_raster(physical, common_w, common_h, nearest=True)


def _font_candidates() -> list[str]:
    return [
        "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
        "/usr/share/fonts/truetype/liberation/LiberationMono-Regular.ttf",
        "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
    ]


def _get_font(size: int) -> ImageFont.FreeTypeFont | ImageFont.ImageFont:
    for path in _font_candidates():
        if Path(path).exists():
            try:
                return ImageFont.truetype(path, size)
            except OSError:
                pass
    return ImageFont.load_default()


def render_thumbnail(
    cells: list[list[Cell]],
    mode: str,
    cell_w: int = 6,
    cell_h: int = 12,
) -> Image.Image:
    """Renders cells as a physically-proportioned thumbnail (cell aspect 2:1)."""
    if not cells:
        return Image.new("RGB", (cell_w, cell_h), (0, 0, 0))
    width = max(len(r) for r in cells)
    if mode == "ascii":
        img = Image.new("RGB", (width * cell_w, len(cells) * cell_h), (0, 0, 0))
        draw = ImageDraw.Draw(img)
        font = _get_font(max(8, cell_h - 2))
        for cy, row in enumerate(cells):
            for cx, cell in enumerate(row):
                x0 = cx * cell_w
                y0 = cy * cell_h
                if cell.bg != (0, 0, 0):
                    draw.rectangle([x0, y0, x0 + cell_w - 1, y0 + cell_h - 1], fill=cell.bg)
                draw.text((x0, y0), cell.char, fill=cell.fg, font=font)
        return img

    raster = render_raster(cells, mode)
    img = Image.fromarray(raster, "RGB")
    return img.resize((width * cell_w, len(cells) * cell_h), Image.Resampling.NEAREST)


def srgb_to_oklab_np(rgb: np.ndarray) -> np.ndarray:
    lin = srgb_to_linear_np(rgb.astype(np.float32) / 255.0)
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


@dataclass
class Metrics:
    oklab_de: float
    oklab_de_p95: float
    rmse: float
    mae: float
    mse: float
    psnr: float
    ssim: float
    ssim_p05: float
    ssim_p95: float


SSIM_WINDOW_SIZE = 7
SSIM_SIGMA = 1.5
SSIM_DATA_RANGE = 255.0


def _gaussian_kernel_1d(size: int = SSIM_WINDOW_SIZE, sigma: float = SSIM_SIGMA) -> np.ndarray:
    coords = np.arange(size, dtype=np.float64) - (size - 1) / 2.0
    kernel = np.exp(-(coords * coords) / (2.0 * sigma * sigma))
    return kernel / kernel.sum()


def _gaussian_filter_2d(image: np.ndarray, kernel: np.ndarray) -> np.ndarray:
    radius = len(kernel) // 2
    mode = "reflect" if min(image.shape) > radius else "edge"
    h, w = image.shape
    padded = np.pad(image, radius, mode=mode)
    tmp = np.zeros_like(image, dtype=np.float64)
    for i, weight in enumerate(kernel):
        tmp += weight * padded[radius : radius + h, i : i + w]
    padded = np.pad(tmp, radius, mode=mode)
    out = np.zeros_like(image, dtype=np.float64)
    for i, weight in enumerate(kernel):
        out += weight * padded[i : i + h, radius : radius + w]
    return out


def ssim_map(
    rendered: np.ndarray,
    target: np.ndarray,
    data_range: float = SSIM_DATA_RANGE,
    window_size: int = SSIM_WINDOW_SIZE,
    sigma: float = SSIM_SIGMA,
) -> np.ndarray:
    """Gaussian-windowed SSIM map averaged over RGB channels.

    SSIM is computed per sRGB channel (gamma-encoded values, data_range=255)
    using a 7x7 Gaussian window with sigma=1.5, then averaged across R, G, B.
    No implicit luminance conversion is performed.
    """
    if rendered.shape != target.shape:
        raise ValueError(f"Shape mismatch: rendered {rendered.shape} vs target {target.shape}")
    if rendered.ndim == 2:
        rendered = rendered[..., None]
        target = target[..., None]
    c1 = (0.01 * data_range) ** 2
    c2 = (0.03 * data_range) ** 2
    kernel = _gaussian_kernel_1d(window_size, sigma)
    maps = []
    for channel in range(rendered.shape[2]):
        x = rendered[..., channel].astype(np.float64)
        y = target[..., channel].astype(np.float64)
        mu_x = _gaussian_filter_2d(x, kernel)
        mu_y = _gaussian_filter_2d(y, kernel)
        mu_xx = _gaussian_filter_2d(x * x, kernel)
        mu_yy = _gaussian_filter_2d(y * y, kernel)
        mu_xy = _gaussian_filter_2d(x * y, kernel)
        var_x = mu_xx - mu_x * mu_x
        var_y = mu_yy - mu_y * mu_y
        cov_xy = mu_xy - mu_x * mu_y
        num = (2.0 * mu_x * mu_y + c1) * (2.0 * cov_xy + c2)
        den = (mu_x * mu_x + mu_y * mu_y + c1) * (var_x + var_y + c2)
        maps.append(num / den)
    out = np.mean(maps, axis=0)
    return np.clip(out, -1.0, 1.0)


def compare_images(rendered: np.ndarray, target: np.ndarray) -> Metrics:
    """Compares two uint8 RGB rasters of identical shape.

    MSE/RMSE/MAE use 8-bit gamma-encoded channel values (0..255). PSNR is
    20*log10(255/RMSE), or +inf when MSE is zero. OKLab dE is scaled by 100.
    SSIM is the mean of the per-channel Gaussian SSIM map (see ssim_map); p05
    and p95 are percentiles of the RGB-averaged SSIM map. For target-vs-target
    comparisons SSIM=1, MSE=0, RMSE=MAE=0, PSNR=+inf, and OKLab dE=0.
    """
    if rendered.shape != target.shape:
        raise ValueError(f"Shape mismatch: rendered {rendered.shape} vs target {target.shape}")
    a = srgb_to_oklab_np(rendered)
    b = srgb_to_oklab_np(target)
    de = np.sqrt(np.sum((a - b) ** 2, axis=-1)) * 100.0
    diff = rendered.astype(np.float32) - target.astype(np.float32)
    mse = float(np.mean(diff * diff))
    rmse = float(np.sqrt(mse))
    if mse == 0.0:
        psnr = float("inf")
    else:
        psnr = float(20.0 * np.log10(SSIM_DATA_RANGE / np.sqrt(mse)))
    s_map = ssim_map(rendered, target)
    return Metrics(
        oklab_de=float(np.mean(de)),
        oklab_de_p95=float(np.percentile(de, 95)),
        rmse=rmse,
        mae=float(np.mean(np.abs(diff))),
        mse=mse,
        psnr=psnr,
        ssim=float(np.mean(s_map)),
        ssim_p05=float(np.percentile(s_map, 5)),
        ssim_p95=float(np.percentile(s_map, 95)),
    )


_TARGET_LOCK = threading.Lock()


@functools.lru_cache(maxsize=128)
def _prepare_target_cached(
    image_path: str,
    dst_w: int,
    dst_h: int,
    grayscale: bool = False,
) -> np.ndarray:
    """Approximates ImageText's linear-light area/bilinear downscale."""
    with Image.open(image_path) as img:
        rgb = np.asarray(img.convert("RGB"), dtype=np.float32) / 255.0
    lin = srgb_to_linear_np(rgb)
    src_h, src_w = lin.shape[:2]
    if dst_w != src_w or dst_h != src_h:
        resample = (
            Image.Resampling.BOX
            if dst_w <= src_w and dst_h <= src_h
            else Image.Resampling.BILINEAR
        )
        channels = []
        for c in range(3):
            channel = Image.fromarray(lin[..., c], mode="F")
            channels.append(
                np.asarray(channel.resize((dst_w, dst_h), resample), dtype=np.float32)
            )
        lin = np.stack(channels, axis=-1)
    if grayscale:
        y = 0.2126 * lin[..., 0] + 0.7152 * lin[..., 1] + 0.0722 * lin[..., 2]
        lin = np.stack([y, y, y], axis=-1)
    out = linear_to_srgb_np(np.clip(lin, 0.0, 1.0))
    return (out * 255.0 + 0.5).astype(np.uint8)


def prepare_target(
    image_path: str,
    dst_w: int,
    dst_h: int,
    grayscale: bool = False,
) -> np.ndarray:
    with _TARGET_LOCK:
        return _prepare_target_cached(image_path, dst_w, dst_h, grayscale)
