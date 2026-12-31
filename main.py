#!/usr/bin/env python3
"""Unified entry point for ImageText commands and experiments."""

from __future__ import annotations

import argparse
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
SCRIPTS = ROOT / "scripts"
BINARY = ROOT / "build" / "imagetext"
STATIC_LIBS = (ROOT / "build" / "libffmpeg_image.a", ROOT / "build" / "libsixel_image.a")

MODES = ("ascii", "full", "half", "quadrant", "braille", "sextant", "octant", "sixel")
COLORS = ("truecolor", "256", "16")
QUALITIES = ("fastest", "fast", "decent", "quality", "highquality")
ALGORITHMS = (
    "auto",
    "two_means",
    "kmeans_pp",
    "otsu",
    "median_mad",
    "outlier",
    "luminance_split",
    "spatial",
    "gradient",
    "adaptive",
)
SIXEL_CELLS = ("auto", "4x8", "6x12", "8x16", "10x20", "12x24")


def _run(cmd: list[str]) -> int:
    try:
        return subprocess.call(cmd, cwd=ROOT)
    except FileNotFoundError:
        print(f"Command not found: {cmd[0]}", file=sys.stderr)
        return 127


def build_project() -> int:
    for cmd in (
        ["cmake", "-S", str(ROOT), "-B", str(ROOT / "build")],
        ["cmake", "--build", str(ROOT / "build")],
        ["odin", "build", ".", "-o:speed", f"-out:{BINARY}"],
    ):
        rc = _run(cmd)
        if rc != 0:
            return rc
    return 0


def _binary_needs_build() -> bool:
    if not BINARY.exists():
        return True
    if not all(path.exists() for path in STATIC_LIBS):
        return True
    binary_mtime = BINARY.stat().st_mtime
    deps = list(ROOT.glob("**/*.odin")) + list(STATIC_LIBS)
    return any(path.stat().st_mtime > binary_mtime for path in deps if path.exists())


def cmd_build(_args: argparse.Namespace) -> int:
    print("Building C++ helper libraries and ImageText...")
    return build_project()


def cmd_images(_args: argparse.Namespace) -> int:
    return _run([sys.executable, str(ROOT / "assets" / "test_images" / "generate_test_images.py")])


def cmd_render(args: argparse.Namespace) -> int:
    if args.rebuild or _binary_needs_build():
        rc = build_project()
        if rc != 0:
            return rc

    cmd = [str(BINARY), args.image]
    if args.mode is not None:
        cmd += ["--mode", args.mode]
    if args.color is not None:
        cmd += ["--color", args.color]
    if args.algo is not None:
        cmd += ["--algo", args.algo]
    if args.quality is not None:
        cmd += ["--quality", args.quality]
    if args.grayscale:
        cmd += ["--grayscale", "true"]
    elif args.no_grayscale:
        cmd += ["--grayscale", "false"]
    if args.grey_processing is not None:
        cmd += ["--grey-processing", args.grey_processing]
    if args.fullscreen:
        cmd.append("--fullscreen")
    if args.fit:
        cmd.append("--fit")
    if args.compare:
        cmd.append("--compare")
    if args.sixel_cell is not None:
        cmd += ["--sixel-cell", args.sixel_cell]
    return _run(cmd)


def cmd_proto(args: argparse.Namespace) -> int:
    sys.path.insert(0, str(SCRIPTS))
    import unicode_render as ur

    config = ur.PrototypeConfig(
        quality=args.quality,
        color=args.color,
        cols=args.cols,
        rows=args.rows,
        cell_aspect=args.cell_aspect,
        cell_px_w=args.cell_px_w,
        grayscale=args.grayscale,
        error_diffusion=args.error_diffusion,
        two_pass=args.two_pass,
        manifest_path=str(Path(args.manifest).resolve()),
        rerank_k=args.rerank_k,
        oklab_weight=args.oklab_weight,
    )

    if args.png:
        from PIL import Image

        raster, result = ur.render_to_image(args.image, args.mode, config)
        png_path = Path(args.png)
        png_path.parent.mkdir(parents=True, exist_ok=True)
        Image.fromarray(raster).save(png_path)
    else:
        result = ur.render_image(args.image, args.mode, config)

    if args.output:
        if args.output == "-":
            if not args.png:
                sys.stdout.buffer.write(result.stdout)
        else:
            out_path = Path(args.output)
            out_path.parent.mkdir(parents=True, exist_ok=True)
            out_path.write_bytes(result.stdout)
    elif not args.png:
        sys.stdout.buffer.write(result.stdout)
        sys.stdout.buffer.flush()

    if not args.quiet:
        extra = []
        if args.png:
            extra.append(f"png={args.png}")
        if args.output and args.output != "-":
            extra.append(f"ansi={args.output}")
        suffix = (" " + " ".join(extra)) if extra else ""
        print(
            f"mode={args.mode} color={args.color} quality={args.quality} "
            f"grid={result.grid_cols}x{result.grid_rows} time={result.elapsed_ms:.1f}ms{suffix}",
            file=sys.stderr,
        )
    return 0


def _passthrough(script_name: str, args: list[str]) -> int:
    return _run([sys.executable, str(SCRIPTS / script_name), *args])


def cmd_test(args: argparse.Namespace) -> int:
    return _passthrough("test_render.py", args.passthrough)


def cmd_benchmark(args: argparse.Namespace) -> int:
    return _passthrough("benchmark.py", args.passthrough)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="main.py",
        description="Easy entry point for rendering, testing, benchmarking, and prototype experiments.",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="""Examples:
  python3 main.py --help
  python3 main.py build
  python3 main.py images
  python3 main.py render image.png --mode octant --color 256 --quality quality
  python3 main.py render image.png --compare
  python3 main.py proto image.png --mode all --quality decent
  python3 main.py proto image.png --mode unicode --error-diffusion --png /tmp/out.png
  python3 main.py test
  python3 main.py test --no-build
  python3 main.py benchmark --help
  python3 main.py benchmark --out /tmp/bench --modes octant all unicode --jobs 1

Subcommand help:
  python3 main.py render --help
  python3 main.py proto --help
  python3 main.py benchmark --help
  python3 main.py test --help
""",
    )
    sub = parser.add_subparsers(dest="command", required=True, metavar="command")

    p_build = sub.add_parser("build", help="Build C++ helper libraries and the Odin binary")
    p_build.set_defaults(func=cmd_build)

    p_images = sub.add_parser("images", help="Generate the synthetic test image corpus")
    p_images.set_defaults(func=cmd_images)

    p_render = sub.add_parser(
        "render",
        help="Render an image with the Odin binary",
        description=(
            "Render an image using the main Odin ImageText executable. "
            "These flags mirror ./build/imagetext exactly."
        ),
        epilog=(
            "Experimental features use the separate prototype subcommand:\n"
            "  python3 main.py proto --help\n"
            "  python3 main.py proto image.png --mode all --quality decent\n"
            "  python3 main.py proto image.png --mode unicode --error-diffusion\n"
        ),
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    p_render.add_argument("image", help="Path to the input image")
    p_render.add_argument("-m", "--mode", choices=MODES, help="Rendering mode (default: full)")
    p_render.add_argument("-c", "--color", choices=COLORS, help="Terminal color palette (default: truecolor)")
    p_render.add_argument("-q", "--quality", choices=QUALITIES, help="Quality preset (default: decent)")
    p_render.add_argument("-a", "--algo", choices=ALGORITHMS, help="Cell color algorithm (default: auto)")
    gray = p_render.add_mutually_exclusive_group()
    gray.add_argument("--grayscale", action="store_true", help="Render monochrome")
    gray.add_argument("--no-grayscale", action="store_true", help="Force color rendering (default)")
    p_render.add_argument(
        "--grey-processing",
        choices=("pre", "post"),
        help="Grayscale processing order (only with --grayscale)",
    )
    fit = p_render.add_mutually_exclusive_group()
    fit.add_argument("-f", "--fullscreen", action="store_true", help="Fill every terminal cell")
    fit.add_argument("--fit", action="store_true", help="Preserve aspect ratio, no upscaling (default)")
    p_render.add_argument(
        "--compare",
        action="store_true",
        help="Show truecolor, 256-color, and 256-color+dither diagnostics",
    )
    p_render.add_argument("--sixel-cell", choices=SIXEL_CELLS, help="Sixel cell pixel size")
    p_render.add_argument("--rebuild", action="store_true", help="Force building before rendering")
    p_render.set_defaults(func=cmd_render)

    p_proto = sub.add_parser(
        "proto",
        help="Try experimental Python all/unicode renderers directly in the terminal",
        description=(
            "Render an image with the experimental Python all/unicode prototype. "
            "ANSI output is written to stdout unless --output or --png is given."
        ),
        epilog="""Examples:
  python3 main.py proto image.png --mode all
  python3 main.py proto image.png --mode unicode --color 256 --quality highquality
  python3 main.py proto image.png --mode all --two-pass --output /tmp/render.ansi
  python3 main.py proto image.png --mode all --error-diffusion --png /tmp/render.png
""",
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    p_proto.add_argument("image", help="Path to the input image")
    p_proto.add_argument("--mode", choices=("all", "unicode"), default="all", help="Prototype mode")
    p_proto.add_argument("-c", "--color", choices=COLORS, default="truecolor", help="Terminal palette")
    p_proto.add_argument("-q", "--quality", choices=QUALITIES, default="decent", help="Quality preset")
    p_proto.add_argument("--grayscale", action="store_true", help="Render monochrome")
    p_proto.add_argument("--cols", type=int, default=80, help="Maximum terminal columns (default: 80)")
    p_proto.add_argument("--rows", type=int, default=24, help="Maximum terminal rows (default: 24)")
    p_proto.add_argument("--cell-aspect", type=float, default=2.0, help="Cell height/width (default: 2.0)")
    p_proto.add_argument("--cell-px-w", type=int, default=6, help="Prototype coverage grid width (default: 6)")
    p_proto.add_argument("--error-diffusion", action="store_true", help="Enable cell-level error diffusion")
    p_proto.add_argument("--two-pass", action="store_true", help="Enable two-pass color/glyph selection")
    p_proto.add_argument("--manifest", default=str(SCRIPTS / "glyph_manifest.json"), help="Glyph manifest JSON")
    p_proto.add_argument("--rerank-k", type=int, default=16, help="Rerank shortlist size for highquality")
    p_proto.add_argument("--oklab-weight", type=float, default=0.25, help="OKLab penalty weight")
    p_proto.add_argument("--output", help="Write ANSI output to this file instead of stdout ('-' for stdout)")
    p_proto.add_argument("--png", help="Save the rasterized prototype result as a PNG")
    p_proto.add_argument("--quiet", action="store_true", help="Suppress render statistics on stderr")
    p_proto.set_defaults(func=cmd_proto)

    p_test = sub.add_parser(
        "test",
        help="Run the correctness test suite (use 'test --help' for test options)",
        add_help=False,
    )
    p_test.add_argument("passthrough", nargs=argparse.REMAINDER)
    p_test.set_defaults(func=cmd_test)

    p_bench = sub.add_parser(
        "benchmark",
        help="Run the benchmark harness (use 'benchmark --help' for benchmark options)",
        add_help=False,
    )
    p_bench.add_argument("passthrough", nargs=argparse.REMAINDER)
    p_bench.set_defaults(func=cmd_benchmark)

    return parser


def main(argv: list[str] | None = None) -> int:
    argv = list(sys.argv[1:] if argv is None else argv)
    if argv and argv[0] in ("test", "benchmark"):
        script = "test_render.py" if argv[0] == "test" else "benchmark.py"
        rest = argv[1:]
        if any(arg in ("-h", "--help") for arg in rest):
            return _passthrough(script, ["--help"])
        return _passthrough(script, rest)

    parser = build_parser()
    args = parser.parse_args(argv)
    return int(args.func(args))


if __name__ == "__main__":
    raise SystemExit(main())
