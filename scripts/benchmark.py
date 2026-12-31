#!/usr/bin/env python3
"""Render benchmark matrix with quality metrics and contact sheets.

Primary quality metrics are computed on a shared physical common grid: every
mode is rendered over the same terminal area, its logical subpixels are mapped
into a common physical cell size (cell aspect configurable, default 2:1), and
the source is resampled to that same grid. Native logical-grid metrics are
retained in *_native columns but are not used to rank modes.

Caveats:
- SSIM is per-channel sRGB Gaussian-windowed (7x7, sigma=1.5, data_range=255)
  and averaged over RGB; it is not a terminal-font rendering comparison.
- ASCII metrics use an approximate linear-light density blend per glyph rather
  than the real terminal font rasterization. Braille is modelled as round,
  spaced dots (circular coverage per 2x4 dot position, idealised) instead of
  solid rectangular subpixels; actual terminal fonts vary.
- The experimental all/unicode modes run in the Python prototype renderer. They
  use procedural glyph coverage masks (ASCII uses Pillow's built-in font as an
  approximation) and are not evidence of exact terminal-font output yet.
- Elapsed times include subprocess/PTY startup noise for Odin modes and Python
  selection/render time for prototype modes; use --jobs 1 when timing matters.
"""

from __future__ import annotations

import argparse
import csv
import math
import os
import statistics
import sys
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from PIL import Image, ImageDraw

sys.path.insert(0, str(Path(__file__).resolve().parent))
import ansi_image
import glyph_model as gm
import render_harness as h
import unicode_render as proto


IMAGE_EXTENSIONS = {".png", ".jpg", ".jpeg", ".webp", ".bmp", ".tif", ".tiff"}


def discover_images(
    root: Path,
    categories: list[str] | None,
    per_category: int,
    name_filter: str,
    max_images: int | None,
) -> list[tuple[str, Path]]:
    selected: list[tuple[str, Path]] = []
    if not root.is_dir():
        raise SystemExit(f"Image root does not exist: {root}")
    dirs = sorted(p for p in root.iterdir() if p.is_dir())
    for directory in dirs:
        if categories and directory.name not in categories:
            continue
        files = sorted(
            p
            for p in directory.iterdir()
            if p.is_file()
            and p.suffix.lower() in IMAGE_EXTENSIONS
            and (not name_filter or name_filter.lower() in p.name.lower())
        )
        if not files:
            continue
        k = min(per_category, len(files))
        if k == 1:
            indices = [len(files) // 2]
        else:
            indices = [round(i * (len(files) - 1) / (k - 1)) for i in range(k)]
        for idx in indices:
            selected.append((directory.name, files[idx]))
    if max_images is not None:
        selected = selected[: max(0, max_images)]
    return selected


RESULT_METRIC_FIELDS = [
    "ssim",
    "ssim_p05",
    "ssim_p95",
    "mse",
    "psnr",
    "rmse",
    "mae",
    "oklab_de",
    "oklab_de_p95",
]
NATIVE_METRIC_FIELDS = [f"native_{name}" for name in RESULT_METRIC_FIELDS]


def run_combo(
    binary: Path,
    image_path: Path,
    category: str,
    cfg: argparse.Namespace,
    mode: str,
    color: str,
    quality: str,
    common_w: int,
    common_h: int,
):
    render_args = ["--fit", "-m", mode, "-c", color, "-q", quality]
    if cfg.grayscale:
        render_args += ["--grayscale", "true", "--grey-processing", cfg.grey_processing]
    row = {
        "category": category,
        "image": image_path.name,
        "mode": mode,
        "color": color,
        "quality": quality,
        "cols": "",
        "rows": "",
        "bytes": "",
        "time_ms": "",
        "common_grid_w": common_w,
        "common_grid_h": common_h,
        "native_grid_w": "",
        "native_grid_h": "",
        "error": "",
    }
    for key in RESULT_METRIC_FIELDS + NATIVE_METRIC_FIELDS:
        row[key] = ""
    thumb = None
    target = None
    try:
        if mode in proto.PROTOTYPE_MODES:
            config = proto.PrototypeConfig(
                quality=quality,
                color=color,
                cols=cfg.cols,
                rows=cfg.rows,
                cell_aspect=cfg.cell_aspect,
                cell_px_w=cfg.cell_px_w,
                grayscale=cfg.grayscale,
                error_diffusion=cfg.error_diffusion,
                two_pass=cfg.two_pass,
                manifest_path=str(cfg.manifest),
            )
            result = proto.render_image(image_path, mode, config)
            parsed = h.parse_ansi(result.stdout)
            if not parsed.rows:
                raise RuntimeError("no parsed rows")
            atlas = gm.load_atlas(config.manifest_path, config.cell_w, config.cell_h)
            raster = ansi_image.cells_to_image(parsed.rows, atlas)
            if raster.size == 0:
                raise RuntimeError("empty raster")
            raster_h, raster_w = raster.shape[:2]
            common_raster = h.resize_raster(raster, common_w, common_h, nearest=True)
            cols_count = result.grid_cols
            rows_count = result.grid_rows
            elapsed_ms = result.elapsed_ms
        else:
            result = h.run_render(
                binary,
                image_path,
                render_args,
                cols=cfg.cols,
                rows=cfg.rows,
                xpixel=cfg.xpixel,
                ypixel=cfg.ypixel,
                timeout=cfg.timeout,
                cell_aspect=cfg.cell_aspect,
            )
            if result.returncode != 0:
                raise RuntimeError(f"rc={result.returncode}: {result.stderr.strip()}")
            parsed = h.parse_ansi(result.stdout)
            if not parsed.rows:
                raise RuntimeError("no parsed rows")
            raster = h.render_raster(parsed.rows, mode)
            if raster.size == 0:
                raise RuntimeError("empty raster")
            raster_h, raster_w = raster.shape[:2]
            common_raster = h.reconstruct_common(
                parsed.rows,
                mode,
                common_w,
                common_h,
                cell_aspect=cfg.cell_aspect,
                cell_px_w=cfg.cell_px_w,
            )
            cols_count = len(parsed.rows[0]) if parsed.rows else 0
            rows_count = len(parsed.rows)
            elapsed_ms = result.elapsed_ms

        if common_raster.shape[:2] != (common_h, common_w):
            raise RuntimeError(
                f"common raster {common_raster.shape[:2]} != {(common_h, common_w)}"
            )
        target = h.prepare_target(str(image_path), common_w, common_h, cfg.grayscale)
        metrics = h.compare_images(common_raster, target)

        # Native logical-grid metrics are kept separately and never rank modes.
        native_target = h.prepare_target(str(image_path), raster_w, raster_h, cfg.grayscale)
        native_metrics = h.compare_images(raster, native_target)

        row.update(
            {
                "cols": cols_count,
                "rows": rows_count,
                "bytes": len(result.stdout),
                "time_ms": f"{elapsed_ms:.3f}",
                "native_grid_w": raster_w,
                "native_grid_h": raster_h,
            }
        )
        for key in RESULT_METRIC_FIELDS:
            row[key] = f"{getattr(metrics, key):.4f}"
        for key in RESULT_METRIC_FIELDS:
            row[f"native_{key}"] = f"{getattr(native_metrics, key):.4f}"
        if not cfg.no_sheets:
            common_img = Image.fromarray(common_raster, "RGB")
            common_img.thumbnail((240, 240), Image.Resampling.LANCZOS)
            thumb = common_img
    except Exception as exc:
        row["error"] = str(exc).replace("\n", " ")[:500]
    return row, thumb, target


def _draw_centered(
    draw: ImageDraw.ImageDraw,
    box: tuple[int, int, int, int],
    text: str,
    font,
    fill: tuple[int, int, int],
) -> None:
    x0, y0, x1, y1 = box
    bbox = draw.textbbox((0, 0), text, font=font)
    tw, th = bbox[2] - bbox[0], bbox[3] - bbox[1]
    x = x0 + max(0, (x1 - x0 - tw) // 2) - bbox[0]
    y = y0 + max(0, (y1 - y0 - th) // 2) - bbox[1]
    draw.text((x, y), text, font=font, fill=fill)


def build_contact_sheet(
    dest: Path,
    title: str,
    col_labels: list[str],
    row_labels: list[str],
    thumbs: dict[tuple[str, str], Image.Image | None],
    thumb_w: int,
    thumb_h: int,
) -> None:
    pad = 8
    title_h = 24
    col_header_h = 20
    label_w = 82
    width = pad + label_w + len(col_labels) * (thumb_w + pad) + pad
    height = pad + title_h + col_header_h + len(row_labels) * (thumb_h + pad) + pad
    sheet = Image.new("RGB", (width, height), (28, 28, 30))
    draw = ImageDraw.Draw(sheet)
    title_font = h._get_font(15)
    label_font = h._get_font(11)
    draw.text((pad, pad), title, fill=(235, 235, 235), font=title_font)

    header_y = pad + title_h
    first_x = pad + label_w
    for ci, col in enumerate(col_labels):
        x0 = first_x + ci * (thumb_w + pad)
        _draw_centered(
            draw,
            (x0, header_y, x0 + thumb_w, header_y + col_header_h),
            col,
            label_font,
            (205, 205, 210),
        )

    first_y = header_y + col_header_h
    for ri, row in enumerate(row_labels):
        y0 = first_y + ri * (thumb_h + pad)
        _draw_centered(
            draw,
            (pad, y0, pad + label_w - 2, y0 + thumb_h),
            row,
            label_font,
            (205, 205, 210),
        )
        for ci, col in enumerate(col_labels):
            x0 = first_x + ci * (thumb_w + pad)
            thumb = thumbs.get((row, col))
            if thumb is None:
                draw.rectangle(
                    [x0, y0, x0 + thumb_w - 1, y0 + thumb_h - 1],
                    outline=(120, 60, 60),
                    fill=(45, 25, 25),
                )
                _draw_centered(
                    draw,
                    (x0, y0, x0 + thumb_w, y0 + thumb_h),
                    "error",
                    label_font,
                    (220, 130, 130),
                )
            else:
                sheet.paste(thumb, (x0, y0))

    dest.parent.mkdir(parents=True, exist_ok=True)
    sheet.save(dest)


def _mean(values: list[float]) -> float:
    return statistics.fmean(values) if values else math.nan


def _numeric(rows: list[dict], key: str) -> list[float]:
    return [float(r[key]) for r in rows if r[key] not in ("", None)]


def _fmt(value: float, digits: int = 2) -> str:
    if math.isnan(value):
        return ""
    return f"{value:.{digits}f}"


def _aggregate_psnr(rows: list[dict], mse_key: str = "mse") -> float:
    mses = _numeric(rows, mse_key)
    if not mses:
        return math.nan
    mean_mse = statistics.fmean(mses)
    if mean_mse == 0.0:
        return float("inf")
    return 20.0 * math.log10(255.0 / math.sqrt(mean_mse))


def summarize_and_write(
    results: list[dict],
    out_dir: Path,
    group_keys: list[str],
    filename: str,
) -> None:
    groups: dict[tuple, list[dict]] = defaultdict(list)
    for row in results:
        groups[tuple(row[k] for k in group_keys)].append(row)
    metric_fields = RESULT_METRIC_FIELDS + NATIVE_METRIC_FIELDS
    path = out_dir / filename
    with path.open("w", newline="") as f:
        fieldnames = group_keys + ["n", "ok", "mean_ms", "mean_bytes"] + [
            f"mean_{name}" for name in metric_fields
        ]
        writer = csv.DictWriter(f, fieldnames=fieldnames)
        writer.writeheader()
        for key, rows in sorted(groups.items()):
            ok_rows = [r for r in rows if r["error"] == ""]
            out_row = {
                **dict(zip(group_keys, key)),
                "n": len(rows),
                "ok": len(ok_rows),
                "mean_ms": _fmt(_mean(_numeric(ok_rows, "time_ms"))),
                "mean_bytes": _fmt(_mean(_numeric(ok_rows, "bytes"))),
            }
            for name in metric_fields:
                if name.endswith("psnr"):
                    mse_key = "native_mse" if name.startswith("native_") else "mse"
                    value = _aggregate_psnr(ok_rows, mse_key)
                else:
                    value = _mean(_numeric(ok_rows, name))
                digits = 4 if name in (
                    "ssim",
                    "oklab_de",
                    "oklab_de_p95",
                    "native_ssim",
                    "native_oklab_de",
                    "native_oklab_de_p95",
                ) else 3
                out_row[f"mean_{name}"] = _fmt(value, digits)
            writer.writerow(out_row)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--binary", type=Path, default=None)
    parser.add_argument("--out", type=Path, default=h.REPO_ROOT / "build" / "bench")
    parser.add_argument(
        "--images-root", type=Path, default=h.REPO_ROOT / "assets" / "test_images"
    )
    parser.add_argument("--cols", type=int, default=80)
    parser.add_argument("--rows", type=int, default=24)
    parser.add_argument("--xpixel", type=int, default=0)
    parser.add_argument("--ypixel", type=int, default=0)
    available_modes = list(h.MODES) + list(proto.PROTOTYPE_MODES)
    parser.add_argument("--modes", nargs="+", default=list(h.MODES), choices=available_modes)
    parser.add_argument("--colors", nargs="+", default=list(h.COLORS), choices=h.COLORS)
    parser.add_argument(
        "--qualities", nargs="+", default=list(h.QUALITIES), choices=h.QUALITIES
    )
    parser.add_argument("--categories", nargs="+", default=None)
    parser.add_argument("--filter", default="")
    parser.add_argument("--per-category", type=int, default=1)
    parser.add_argument("--max-images", type=int, default=None)
    parser.add_argument("--grayscale", action="store_true")
    parser.add_argument("--grey-processing", choices=("pre", "post"), default="pre")
    parser.add_argument(
        "--error-diffusion",
        action="store_true",
        help="Enable experimental cell-level error diffusion for prototype modes",
    )
    parser.add_argument(
        "--two-pass",
        action="store_true",
        help="Enable experimental two-pass color/glyph selection for prototype modes",
    )
    parser.add_argument(
        "--manifest",
        type=Path,
        default=gm.DEFAULT_MANIFEST,
        help="Experimental glyph manifest for prototype all/unicode modes",
    )
    parser.add_argument(
        "--cell-aspect",
        type=float,
        default=h.DEFAULT_CELL_ASPECT,
        help="Terminal cell height/width for common-grid comparison (default 2.0)",
    )
    parser.add_argument(
        "--cell-px-w",
        type=int,
        default=h.DEFAULT_CELL_PX_W,
        help="Physical common-grid pixels per terminal cell width",
    )
    parser.add_argument("--no-sheets", action="store_true")
    parser.add_argument("--timeout", type=float, default=120.0)
    parser.add_argument("--no-build", action="store_true")
    parser.add_argument("--jobs", type=int, default=min(8, os.cpu_count() or 4))
    args = parser.parse_args()

    if args.xpixel > 0 and args.ypixel > 0:
        args.cell_aspect = (args.ypixel / args.rows) / (args.xpixel / args.cols)
    elif args.cell_aspect <= 0:
        raise SystemExit("--cell-aspect must be positive")

    if args.no_build:
        binary = args.binary or (h.REPO_ROOT / "build" / "imagetext")
        if not binary.exists():
            raise SystemExit(f"Binary not found (and --no-build was set): {binary}")
    else:
        binary = h.build_binary(
            args.binary or (h.REPO_ROOT / "build" / "imagetext"), force=False
        )

    selected = discover_images(
        args.images_root,
        args.categories,
        args.per_category,
        args.filter,
        args.max_images,
    )
    if not selected:
        raise SystemExit("No images selected")
    print(f"Selected {len(selected)} image(s):")
    for category, path in selected:
        print(f"  [{category}] {path.name}")

    out_dir: Path = args.out
    out_dir.mkdir(parents=True, exist_ok=True)
    results_path = out_dir / "results.csv"
    fieldnames = (
        [
            "category",
            "image",
            "mode",
            "color",
            "quality",
            "cols",
            "rows",
            "bytes",
            "time_ms",
            "common_grid_w",
            "common_grid_h",
            "native_grid_w",
            "native_grid_h",
        ]
        + RESULT_METRIC_FIELDS
        + NATIVE_METRIC_FIELDS
        + ["error"]
    )
    results: list[dict] = []
    failures = 0
    sheets_root = out_dir / "sheets"

    jobs = max(1, args.jobs)
    with results_path.open("w", newline="") as results_file, ThreadPoolExecutor(max_workers=jobs) as pool:
        writer = csv.DictWriter(results_file, fieldnames=fieldnames)
        writer.writeheader()
        for category, image_path in selected:
            sheet_dir = sheets_root / category / image_path.stem
            try:
                with Image.open(image_path) as original:
                    image_size = original.size
                    if not args.no_sheets:
                        sheet_dir.mkdir(parents=True, exist_ok=True)
                        preview = original.convert("RGB")
                        preview.thumbnail((360, 360), Image.Resampling.LANCZOS)
                        preview.save(sheet_dir / "original.png")
            except Exception:
                continue
            common_w, common_h = h.common_grid_size(
                image_size,
                args.cols,
                args.rows,
                args.cell_aspect,
                args.cell_px_w,
            )

            for mode in args.modes:
                futures = [
                    pool.submit(
                        run_combo,
                        binary,
                        image_path,
                        category,
                        args,
                        mode,
                        color,
                        quality,
                        common_w,
                        common_h,
                    )
                    for color in args.colors
                    for quality in args.qualities
                ]
                thumbs: dict[tuple[str, str], Image.Image | None] = {}
                target_preview: Image.Image | None = None
                thumb_w = thumb_h = 0
                for future in futures:
                    row, thumb, target = future.result()
                    results.append(row)
                    writer.writerow(row)
                    results_file.flush()
                    if row["error"]:
                        failures += 1
                    elif thumb is not None:
                        thumbs[(row["color"], row["quality"])] = thumb
                        if target is not None and target_preview is None:
                            thumb_w, thumb_h = thumb.size
                            target_preview = Image.fromarray(target).resize(
                                thumb.size, Image.Resampling.BILINEAR
                            )

                if not args.no_sheets and thumbs:
                    if target_preview is not None and thumb_w > 0:
                        sheet_dir.mkdir(parents=True, exist_ok=True)
                        target_preview.save(sheet_dir / f"{mode}_reference.png")
                    title = f"{category}/{image_path.name} | mode={mode} | cols={args.cols} rows={args.rows}"
                    build_contact_sheet(
                        sheet_dir / f"{mode}.png",
                        title,
                        args.qualities,
                        args.colors,
                        thumbs,
                        thumb_w,
                        thumb_h,
                    )

    summarize_and_write(
        results,
        out_dir,
        ["mode", "color", "quality"],
        "summary.csv",
    )
    summarize_and_write(
        results,
        out_dir,
        ["category", "mode", "color", "quality"],
        "summary_by_category.csv",
    )

    def print_group_summary(
        title: str,
        key: str,
        order: list[str],
    ) -> None:
        groups: dict[str, list[dict]] = defaultdict(list)
        for row in results:
            if row["error"] == "":
                groups[row[key]].append(row)
        print(f"\n{title} (common-grid primary metrics):")
        print(
            f"{key:<12} {'n':>5} {'ms':>8} {'bytes':>8} {'SSIM':>7} "
            f"{'MSE':>8} {'PSNR':>7} {'RMSE':>7} {'MAE':>7} {'OKLab dE':>9} {'p95 dE':>8}"
        )
        for name in order:
            rows = groups.get(name, [])
            ssim = _mean(_numeric(rows, "ssim"))
            mse = _mean(_numeric(rows, "mse"))
            psnr = _aggregate_psnr(rows)
            print(
                f"{name:<12} {len(rows):>5} "
                f"{_mean(_numeric(rows, 'time_ms')):>8.1f} "
                f"{_mean(_numeric(rows, 'bytes')):>8.0f} "
                f"{_fmt(ssim, 4):>7} {_fmt(mse, 2):>8} {_fmt(psnr, 2):>7} "
                f"{_mean(_numeric(rows, 'rmse')):>7.2f} "
                f"{_mean(_numeric(rows, 'mae')):>7.2f} "
                f"{_mean(_numeric(rows, 'oklab_de')):>9.3f} "
                f"{_mean(_numeric(rows, 'oklab_de_p95')):>8.3f}"
            )

    print(
        f"\nCommon physical grid: cell_aspect={args.cell_aspect:.3f}, "
        f"cell_px={h.physical_cell_size(args.cell_aspect, args.cell_px_w)}"
    )
    print_group_summary(
        "Overall mode summary",
        "mode",
        [m for m in args.modes],
    )
    print_group_summary(
        "Overall color summary",
        "color",
        [c for c in args.colors],
    )
    print_group_summary(
        "Overall quality summary",
        "quality",
        [q for q in args.qualities],
    )
    print(f"\nResults: {results_path}")
    print(f"Summary: {out_dir / 'summary.csv'}")
    print(f"By category: {out_dir / 'summary_by_category.csv'}")
    if not args.no_sheets:
        print(f"Contact sheets: {sheets_root}")
    print(f"Failures: {failures}")
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
