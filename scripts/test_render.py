#!/usr/bin/env python3
"""Correctness tests for ImageText's rendered output via the PTY harness."""

from __future__ import annotations

import argparse
import math
import sys
import tempfile
import traceback
from pathlib import Path

import numpy as np
from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parent))
import ansi_image
import glyph_model as gm
import render_harness as h
import unicode_render as proto


def save_rgb(path: Path, array: np.ndarray) -> Path:
    array = np.asarray(array, dtype=np.uint8)
    if array.ndim == 2:
        img = Image.fromarray(array, mode="L").convert("RGB")
    else:
        img = Image.fromarray(array, mode="RGB")
    img.save(path)
    return path


def parse_ok(result: h.RenderResult) -> h.ParsedOutput:
    if result.returncode != 0:
        raise AssertionError(
            f"render failed rc={result.returncode}\nstderr={result.stderr}"
        )
    parsed = h.parse_ansi(result.stdout)
    if not parsed.rows:
        raise AssertionError(f"no parsed output; stderr={result.stderr!r}")
    return parsed


class TestContext:
    def __init__(self, binary: Path, tmp: Path):
        self.binary = binary
        self.tmp = tmp
        self.counter = 0

    def image(self, array: np.ndarray) -> Path:
        self.counter += 1
        return save_rgb(self.tmp / f"fixture_{self.counter}.png", array)

    def render(
        self,
        image: Path,
        args: list[str],
        cols: int,
        rows: int,
        xpixel: int = 0,
        ypixel: int = 0,
    ) -> h.RenderResult:
        return h.run_render(
            self.binary, image, args, cols=cols, rows=rows, xpixel=xpixel, ypixel=ypixel
        )


def test_full_block_exact(ctx: TestContext) -> None:
    arr = np.array([[[170, 85, 30]]], dtype=np.uint8)
    image = ctx.image(arr)
    result = ctx.render(image, ["--fullscreen", "-m", "full", "-c", "truecolor"], 1, 1)
    parsed = parse_ok(result)
    raster = h.render_raster(parsed.rows, "full")
    assert np.array_equal(raster, arr), f"full raster {raster} != {arr}"
    assert parsed.reset_count == 1, parsed.reset_count
    assert parsed.sgr_count <= 3, parsed.sgr_count


def test_half_block_exact(ctx: TestContext) -> None:
    arr = np.zeros((2, 1, 3), dtype=np.uint8)
    arr[0, 0] = (10, 20, 30)
    arr[1, 0] = (200, 150, 100)
    image = ctx.image(arr)
    result = ctx.render(image, ["--fullscreen", "-m", "half", "-c", "truecolor"], 1, 1)
    parsed = parse_ok(result)
    assert parsed.rows[0][0].char == "\u2584", parsed.rows[0][0]
    raster = h.render_raster(parsed.rows, "half")
    assert np.array_equal(raster, arr), f"half raster {raster} != {arr}"


def test_all_masks_for_glyph_modes(ctx: TestContext) -> None:
    for mode in ("quadrant", "braille", "sextant", "octant"):
        sw, sh = h.SUB_PIXELS[mode]
        count = 1 << (sw * sh)
        cols = count
        arr = np.zeros((sh, cols * sw, 3), dtype=np.uint8)
        for mask in range(count):
            for dy in range(sh):
                for dx in range(sw):
                    bit = dy * sw + dx
                    if mask & (1 << bit):
                        arr[dy, mask * sw + dx] = (255, 255, 255)
        image = ctx.image(arr)
        result = ctx.render(
            image,
            ["--fullscreen", "-m", mode, "-c", "truecolor", "-q", "highquality"],
            cols,
            1,
        )
        parsed = parse_ok(result)
        raster = h.render_raster(parsed.rows, mode)
        assert raster.shape == arr.shape, (mode, raster.shape, arr.shape)
        if not np.array_equal(raster, arr):
            bad = np.argwhere(np.any(raster != arr, axis=-1))
            cell = int(bad[0][1] // sw)
            raise AssertionError(
                f"{mode}: {len(bad)} mismatched subpixels; first cell mask={cell}, "
                f"char={parsed.rows[0][cell].char!r}, fg={parsed.rows[0][cell].fg}, "
                f"bg={parsed.rows[0][cell].bg}"
            )


def test_quadrant_cli_alias(ctx: TestContext) -> None:
    arr = np.zeros((2, 2, 3), dtype=np.uint8)
    arr[0, 1] = (255, 255, 255)
    arr[1, 0] = (255, 255, 255)
    image = ctx.image(arr)
    result = ctx.render(
        image, ["--fullscreen", "-m", "quad", "-c", "truecolor", "-q", "highquality"], 1, 1
    )
    parsed = parse_ok(result)
    raster = h.render_raster(parsed.rows, "quadrant")
    assert np.array_equal(raster, arr), (raster, arr)


def test_stateful_solid_output(ctx: TestContext) -> None:
    arr = np.full((2, 4, 3), (40, 50, 60), dtype=np.uint8)
    image = ctx.image(arr)
    result = ctx.render(image, ["--fullscreen", "-m", "full", "-c", "truecolor"], 4, 2)
    parsed = parse_ok(result)
    assert len(parsed.rows) == 2
    assert all(len(r) == 4 for r in parsed.rows)
    assert all(c.bg == (40, 50, 60) for r in parsed.rows for c in r)
    assert result.stdout.count(b"\x1b[0m") == 1, result.stdout
    assert parsed.reset_count == 1
    assert parsed.sgr_count <= 3, parsed.sgr_count
    assert len(result.stdout) < 120, len(result.stdout)


def test_ascii_ramp_exhaustive(ctx: TestContext) -> None:
    gray = np.arange(256, dtype=np.uint8).reshape(1, 256)
    arr = np.repeat(gray[:, :, None], 3, axis=2)
    image = ctx.image(arr)
    result = ctx.render(
        image,
        [
            "--fullscreen",
            "-m",
            "ascii",
            "-c",
            "truecolor",
            "--grayscale",
            "true",
        ],
        256,
        1,
    )
    parsed = parse_ok(result)
    row = parsed.rows[0]
    assert len(row) == 256, len(row)
    densities = [h.ASCII_DENSITY[ch] for ch in h.ASCII_RAMP]
    ramp = h.ASCII_RAMP
    for v, cell in enumerate(row):
        target = v / 255.0
        best = 0
        best_diff = 2.0
        for i, density in enumerate(densities):
            diff = abs(density - target)
            if diff < best_diff:
                best_diff = diff
                best = i
        expected_char = ramp[best]
        assert cell.char == expected_char, (v, cell.char, expected_char)
        assert cell.fg[0] == cell.fg[1] == cell.fg[2], (v, cell.fg)
        density = densities[best]
        expected_gray = 0 if density == 0 else int(
            min(1.0, max(0.0, target / density)) * 255.0 + 0.5
        )
        assert abs(cell.fg[0] - expected_gray) <= 1, (v, cell.fg, expected_gray)
    assert result.stdout.count(b"\x1b[0m") == 1
    assert parsed.reset_count == 1


def test_palette_quantization_and_neutral_grayscale(ctx: TestContext) -> None:
    red = np.array([[[255, 0, 0]]], dtype=np.uint8)
    red_image = ctx.image(red)
    for colors in ("truecolor", "256", "16"):
        result = ctx.render(
            red_image, ["--fullscreen", "-m", "full", "-c", colors], 1, 1
        )
        parsed = parse_ok(result)
        raster = h.render_raster(parsed.rows, "full")
        assert tuple(raster[0, 0]) == (255, 0, 0), (colors, raster[0, 0])

    mixed = np.array([[[200, 30, 60]]], dtype=np.uint8)
    mixed_image = ctx.image(mixed)
    for colors in ("truecolor", "256", "16"):
        result = ctx.render(
            mixed_image,
            ["--fullscreen", "-m", "full", "-c", colors, "--grayscale", "true"],
            1,
            1,
        )
        parsed = parse_ok(result)
        r, g, b = (int(v) for v in h.render_raster(parsed.rows, "full")[0, 0])
        assert r == g == b, (colors, r, g, b)
        if colors == "16":
            assert r in {0, 128, 192, 255}, (colors, r)


def test_aspect_ratio_detection_and_fallback(ctx: TestContext) -> None:
    arr = np.zeros((100, 100, 3), dtype=np.uint8)
    arr[:, :50] = (200, 80, 40)
    arr[:, 50:] = (40, 80, 200)
    image = ctx.image(arr)

    fallback = ctx.render(
        image, ["--fit", "-m", "full", "-c", "truecolor"], cols=20, rows=10
    )
    parsed = parse_ok(fallback)
    assert len(parsed.rows) == 10, len(parsed.rows)
    assert parsed.cols == 20, parsed.cols

    detected = ctx.render(
        image,
        ["--fit", "-m", "full", "-c", "truecolor"],
        cols=20,
        rows=10,
        xpixel=200,
        ypixel=100,
    )
    parsed_detected = parse_ok(detected)
    assert len(parsed_detected.rows) == 10, len(parsed_detected.rows)
    assert parsed_detected.cols == 10, parsed_detected.cols


def test_all_modes_smoke(ctx: TestContext) -> None:
    yy, xx = np.mgrid[0:30, 0:40]
    arr = np.stack(
        [
            (xx * 6) % 256,
            (yy * 8) % 256,
            ((xx + yy) * 4) % 256,
        ],
        axis=-1,
    ).astype(np.uint8)
    image = ctx.image(arr)
    for mode in h.MODES:
        result = ctx.render(
            image, ["--fit", "-m", mode, "-c", "16", "-q", "decent"], cols=20, rows=10
        )
        parsed = parse_ok(result)
        assert parsed.rows and parsed.cols > 0, mode
        assert parsed.reset_count == 1, (mode, parsed.reset_count)
        assert result.stdout.count(b"\x1b[0m") == 1, mode


def test_metrics_target_self_comparison(ctx: TestContext) -> None:
    rng = np.random.default_rng(1234)
    target = rng.integers(0, 256, size=(24, 32, 3), dtype=np.uint8)
    metrics = h.compare_images(target, target)
    assert abs(metrics.ssim - 1.0) < 1e-9, metrics.ssim
    assert metrics.ssim_p05 == 1.0 and metrics.ssim_p95 == 1.0
    assert metrics.mse == 0.0, metrics.mse
    assert metrics.rmse == 0.0, metrics.rmse
    assert metrics.mae == 0.0, metrics.mae
    assert metrics.oklab_de == 0.0, metrics.oklab_de
    assert math.isinf(metrics.psnr) or metrics.psnr >= 100.0, metrics.psnr


def test_metrics_known_values_and_ssim_sanity(ctx: TestContext) -> None:
    x = np.full((16, 16, 3), 100, dtype=np.uint8)
    y = np.full((16, 16, 3), 150, dtype=np.uint8)
    metrics = h.compare_images(x, y)
    assert abs(metrics.mse - 2500.0) < 1e-6, metrics.mse
    assert abs(metrics.rmse - 50.0) < 1e-6, metrics.rmse
    assert abs(metrics.mae - 50.0) < 1e-6, metrics.mae
    expected_psnr = 20.0 * math.log10(255.0 / 50.0)
    assert abs(metrics.psnr - expected_psnr) < 1e-6, (metrics.psnr, expected_psnr)
    c1 = (0.01 * 255.0) ** 2
    expected_ssim = (2.0 * 100.0 * 150.0 + c1) / (100.0**2 + 150.0**2 + c1)
    assert abs(metrics.ssim - expected_ssim) < 1e-6, (metrics.ssim, expected_ssim)

    base = np.zeros((20, 20, 3), dtype=np.uint8)
    base[::2, :, :] = 200
    noisy = base.copy()
    noisy[3, 4] = (255, 0, 0)
    noisy_metrics = h.compare_images(noisy, base)
    assert 0.0 < noisy_metrics.ssim < 1.0, noisy_metrics.ssim
    assert noisy_metrics.mse > 0.0
    assert math.isfinite(noisy_metrics.psnr)


def test_common_grid_comparison_path(ctx: TestContext) -> None:
    h_img, w_img = 30, 40
    yy, xx = np.mgrid[0:h_img, 0:w_img]
    arr = np.stack(
        [
            (xx * 6) % 256,
            (yy * 8) % 256,
            ((xx + 2 * yy) * 4) % 256,
        ],
        axis=-1,
    ).astype(np.uint8)
    image = ctx.image(arr)
    cols, rows = 20, 10
    cell_aspect = h.DEFAULT_CELL_ASPECT
    common_w, common_h = h.common_grid_size(
        (w_img, h_img), cols, rows, cell_aspect, h.DEFAULT_CELL_PX_W
    )
    assert abs(common_w / common_h - w_img / h_img) < 0.02, (common_w, common_h)
    target = h.prepare_target(str(image), common_w, common_h)
    assert target.shape == (common_h, common_w, 3)

    common_shapes = []
    for mode in h.MODES:
        result = ctx.render(
            image,
            ["--fit", "-m", mode, "-c", "truecolor", "-q", "decent"],
            cols=cols,
            rows=rows,
            xpixel=cols * 10,
            ypixel=int(rows * 10 * cell_aspect),
        )
        parsed = parse_ok(result)
        common = h.reconstruct_common(
            parsed.rows,
            mode,
            common_w,
            common_h,
            cell_aspect=cell_aspect,
            cell_px_w=h.DEFAULT_CELL_PX_W,
        )
        assert common.shape == target.shape, (mode, common.shape, target.shape)
        metrics = h.compare_images(common, target)
        assert math.isfinite(metrics.ssim) and -1.0 <= metrics.ssim <= 1.0, (
            mode,
            metrics.ssim,
        )
        assert math.isfinite(metrics.mse) and metrics.mse >= 0.0, (mode, metrics.mse)
        common_shapes.append(common.shape)
    assert len(set(common_shapes)) == 1, common_shapes

    physical = h.reconstruct_physical(
        parse_ok(
            ctx.render(
                image,
                ["--fit", "-m", "octant", "-c", "truecolor", "-q", "decent"],
                cols=cols,
                rows=rows,
            )
        ).rows,
        "octant",
        cell_aspect=cell_aspect,
        cell_px_w=h.DEFAULT_CELL_PX_W,
    )
    cell_w, cell_h = h.physical_cell_size(cell_aspect, h.DEFAULT_CELL_PX_W)
    assert physical.shape[0] % cell_h == 0, physical.shape
    assert physical.shape[1] % cell_w == 0, physical.shape


def test_braille_dot_glyph_model(ctx: TestContext) -> None:
    cells = [
        [
            h.Cell("\u2801", (255, 255, 255), (0, 0, 0)),
            h.Cell("\u2801", (255, 255, 255), (0, 0, 0)),
        ],
        [
            h.Cell("\u2801", (255, 255, 255), (0, 0, 0)),
            h.Cell("\u2801", (255, 255, 255), (0, 0, 0)),
        ],
    ]
    braille = h.reconstruct_physical(cells, "braille", cell_aspect=2.0, cell_px_w=6)
    # A single braille dot per cell must cover far less ink than a solid 2x4 octant cell.
    solid_cells = [[h.Cell("\u2588", (255, 255, 255), (0, 0, 0))]]
    octant = h.reconstruct_physical(solid_cells, "octant", cell_aspect=2.0, cell_px_w=6)
    braille_mean = float(np.mean(h.reconstruct_physical([[cells[0][0]]], "braille")))
    octant_mean = float(np.mean(octant))
    assert 0.0 < braille_mean < octant_mean * 0.6, (braille_mean, octant_mean)
    assert braille.shape == (24, 12, 3), braille.shape


def test_glyph_coverage_model(ctx: TestContext) -> None:
    atlas = gm.load_atlas(cell_w=6, cell_h=12)
    assert atlas.masks.shape == (atlas.size, 72), atlas.masks.shape
    assert np.allclose(atlas.mask(" "), 0.0)
    assert np.allclose(atlas.mask("\u2588"), 1.0)
    triangle = float(np.mean(atlas.mask("\u25e2")))
    assert 0.42 <= triangle <= 0.58, triangle
    light = float(np.mean(atlas.mask("\u2591")))
    medium = float(np.mean(atlas.mask("\u2592")))
    dark = float(np.mean(atlas.mask("\u2593")))
    assert 0.20 <= light < medium < dark <= 0.80, (light, medium, dark)
    line = float(np.mean(atlas.mask("\u2500")))
    assert 0.03 <= line <= 0.20, line
    dot = float(np.mean(atlas.mask("\u2801")))
    assert 0.01 <= dot <= 0.10, dot
    assert float(np.mean(atlas.mask("A"))) > 0.05
    assert atlas.spec("\u259a").category == "block"


def test_ansi_buffer_to_image_roundtrip(ctx: TestContext) -> None:
    atlas = gm.load_atlas(cell_w=6, cell_h=12)
    cells = [[h.Cell("\u2588", (255, 0, 0), (0, 0, 255))]]
    image = ansi_image.cells_to_image(cells, atlas)
    assert image.shape == (12, 6, 3), image.shape
    assert np.all(image == np.array([255, 0, 0], dtype=np.uint8)), image
    triangle_cells = [
        [
            h.Cell(" ", (0, 0, 0), (0, 0, 0)),
            h.Cell("\u25e2", (255, 255, 255), (0, 0, 0)),
        ]
    ]
    triangle_image = ansi_image.cells_to_image(triangle_cells, atlas)
    assert triangle_image.shape == (12, 12, 3), triangle_image.shape
    triangle_region = triangle_image[:, 6:, 0]
    assert 0.5 <= float(np.mean(triangle_region)) / 255.0 <= 0.6
    config = proto.PrototypeConfig()
    ansi = proto.cells_to_ansi(
        [[proto.GlyphCell("\u25e2", (255, 255, 255), (0, 0, 0))]],
        config,
    )
    parsed_image = ansi_image.ansi_to_image(ansi, atlas)
    expected = ansi_image.cells_to_image(
        [[h.Cell("\u25e2", (255, 255, 255), (0, 0, 0))]], atlas
    )
    assert np.array_equal(parsed_image, expected), "ANSI roundtrip changed pixels"


def test_prototype_quality_tiers_and_modes(ctx: TestContext) -> None:
    atlas = gm.load_atlas(cell_w=6, cell_h=12)
    mode_counts = {}
    for mode in proto.PROTOTYPE_MODES:
        counts = [len(atlas.candidates(mode, q)) for q in gm.TIERS]
        assert counts == sorted(counts), (mode, counts)
        mode_counts[mode] = counts
    all_fast = set(atlas.candidates("all", "fastest"))
    unicode_fast = set(atlas.candidates("unicode", "fastest"))
    assert all_fast - unicode_fast, "all should add ASCII candidates"
    assert not any(
        atlas.specs[int(index)].category == "ascii" for index in unicode_fast
    )
    all_high = set(atlas.candidates("all", "highquality"))
    assert atlas.char_to_index["\u2801"] in all_high
    assert atlas.char_to_index["\u2801"] not in all_fast
    assert atlas.char_to_index["\u25e2"] in set(atlas.candidates("all", "decent"))
    assert atlas.char_to_index["\u25e2"] not in all_fast


def test_prototype_render_and_selection(tmp_dir: Path) -> None:
    target = np.zeros((24, 12, 3), dtype=np.uint8)
    for y in range(24):
        for x in range(12):
            target[y, x] = (220, 40, 30) if x >= y / 2 else (20, 40, 200)
    config_fast = proto.PrototypeConfig(quality="fastest")
    config_high = proto.PrototypeConfig(quality="highquality", rerank_k=24)
    cells_fast, atlas = proto.select_cells(target, "unicode", config_fast)
    cells_high, _ = proto.select_cells(target, "unicode", config_high)
    raster_fast = ansi_image.cells_to_image(cells_fast, atlas)
    raster_high = ansi_image.cells_to_image(cells_high, atlas)
    mse_fast = float(np.mean((raster_fast.astype(np.float32) - target) ** 2))
    mse_high = float(np.mean((raster_high.astype(np.float32) - target) ** 2))
    assert mse_high <= mse_fast + 1e-6, (mse_high, mse_fast)
    image_path = save_rgb(tmp_dir / "proto.png", target)
    result = proto.render_image(
        image_path,
        "all",
        proto.PrototypeConfig(cols=4, rows=4, quality="decent"),
    )
    parsed = h.parse_ansi(result.stdout)
    assert len(parsed.rows) == result.grid_rows
    assert len(parsed.rows[0]) == result.grid_cols
    image = ansi_image.ansi_to_image(result.stdout, atlas)
    assert image.shape == (result.native_h, result.native_w, 3)


def test_prototype_experimental_flags(tmp_dir: Path) -> None:
    base = proto.PrototypeConfig()
    assert base.error_diffusion is False
    assert base.two_pass is False
    target = np.zeros((24, 24, 3), dtype=np.uint8)
    for y in range(24):
        for x in range(24):
            target[y, x] = (
                int(255 * x / 23),
                int(255 * y / 23),
                int(255 * (x + y) / 46),
            )
    image_path = save_rgb(tmp_dir / "flags.png", target)
    plain = proto.render_image(image_path, "all", proto.PrototypeConfig(cols=4, rows=2))
    diffused = proto.render_image(
        image_path,
        "all",
        proto.PrototypeConfig(cols=4, rows=2, error_diffusion=True),
    )
    two_pass = proto.render_image(
        image_path,
        "all",
        proto.PrototypeConfig(cols=4, rows=2, two_pass=True),
    )
    assert plain.stdout and diffused.stdout and two_pass.stdout
    assert plain.stdout != diffused.stdout, "error diffusion should change selection"
    assert plain.stdout != two_pass.stdout, "two-pass selection should change output"


TESTS = [
    ("full_block_exact", test_full_block_exact),
    ("half_block_exact", test_half_block_exact),
    ("all_masks_for_glyph_modes", test_all_masks_for_glyph_modes),
    ("quadrant_cli_alias", test_quadrant_cli_alias),
    ("stateful_solid_output", test_stateful_solid_output),
    ("ascii_ramp_exhaustive", test_ascii_ramp_exhaustive),
    ("palette_quantization_and_neutral_grayscale", test_palette_quantization_and_neutral_grayscale),
    ("aspect_ratio_detection_and_fallback", test_aspect_ratio_detection_and_fallback),
    ("all_modes_smoke", test_all_modes_smoke),
    ("metrics_target_self_comparison", test_metrics_target_self_comparison),
    ("metrics_known_values_and_ssim_sanity", test_metrics_known_values_and_ssim_sanity),
    ("common_grid_comparison_path", test_common_grid_comparison_path),
    ("braille_dot_glyph_model", test_braille_dot_glyph_model),
    ("glyph_coverage_model", test_glyph_coverage_model),
    ("ansi_buffer_to_image_roundtrip", test_ansi_buffer_to_image_roundtrip),
    ("prototype_quality_tiers_and_modes", test_prototype_quality_tiers_and_modes),
    ("prototype_render_and_selection", test_prototype_render_and_selection),
    ("prototype_experimental_flags", test_prototype_experimental_flags),
]


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--binary", type=Path, default=None)
    parser.add_argument("--no-build", action="store_true")
    parser.add_argument("--filter", default="")
    args = parser.parse_args()

    binary = args.binary
    if binary is None:
        binary = h.build_binary(force=not args.no_build)
    elif not args.no_build:
        binary = h.build_binary(binary, force=True)

    failures = 0
    passed = 0
    with tempfile.TemporaryDirectory(prefix="imagetext_tests_") as tmp_name:
        ctx = TestContext(binary, Path(tmp_name))
        for name, fn in TESTS:
            if args.filter and args.filter not in name:
                continue
            try:
                if name in ("prototype_render_and_selection", "prototype_experimental_flags"):
                    fn(ctx.tmp)
                else:
                    fn(ctx)
                passed += 1
                print(f"PASS {name}")
            except Exception:
                failures += 1
                print(f"FAIL {name}")
                traceback.print_exc()
    print(f"\n{passed} passed, {failures} failed")
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
