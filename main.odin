package main

import "core:fmt"
import "core:os"
import "core:strings"
import "config"
import "imaging"
import "lib"
import "render"
import "term"

print_usage :: proc(to_stderr := false) {
	out := os.stdout
	if to_stderr {
		out = os.stderr
	}

	fmt.fprintfln(out, "Usage: %s <image-or-video> [options]", os.args[0])
	fmt.fprintln(out)
	fmt.fprintln(out, "Options:")
	fmt.fprintln(out, "  -m, --mode <mode>         ascii, full, half, quadrant, braille, sextant, octant, or sixel")
	fmt.fprintln(out, "  -c, --color <palette>     Terminal palette: truecolor, 256, or 16")
	fmt.fprintln(out, "                            Default: truecolor")
	fmt.fprintln(out, "      --grayscale <bool>    Render monochrome (true or false). Default: false")
	fmt.fprintln(out, "                            truecolor + grayscale: 256 truecolor gray shades")
	fmt.fprintln(out, "                            256 + grayscale: xterm gray ramp")
	fmt.fprintln(out, "                            16 + grayscale: ANSI neutral gray entries")
	fmt.fprintln(out, "      --grey-processing <mode>")
	fmt.fprintln(out, "                            Only used with --grayscale true; ignored otherwise.")
	fmt.fprintln(out, "                            pre:  FFmpeg converts to gray before algorithms (faster)")
	fmt.fprintln(out, "                            post: algorithms use RGB, output colors convert to gray")
	fmt.fprintln(out, "                                  (better color-aware masks, slower)")
	fmt.fprintln(out, "                            Ignored by sixel mode.")
	fmt.fprintln(out, "  -a, --algo <name>         auto, two_means, kmeans_pp, otsu, median_mad,")
	fmt.fprintln(out, "                            outlier, luminance_split, spatial, gradient, adaptive")
	fmt.fprintln(out, "                            Default: auto (selects per palette/quality);")
	fmt.fprintln(out, "                            an explicit algorithm overrides auto.")
	fmt.fprintln(out, "  -q, --quality <mode>      fastest, fast, decent, quality, or highquality")
	fmt.fprintln(out, "                            fastest:    just display the image, cheapest path")
	fmt.fprintln(out, "                            fast:       quick rendering with basic quality")
	fmt.fprintln(out, "                            decent:     balanced quality/performance (default)")
	fmt.fprintln(out, "                            quality:    spend more time for better output")
	fmt.fprintln(out, "                            highquality: best quality, no time budget concern")
	fmt.fprintln(out, "                            Applies when --algo auto is used.")
	fmt.fprintln(out, "  -f, --fullscreen          Fill every terminal cell (allows upscaling/stretching)")
	fmt.fprintln(out, "      --fit                 Preserve aspect ratio and never upscale (default)")
	fmt.fprintln(out, "      --compare             Render truecolor, 256-color, and 256-color+dither")
	fmt.fprintln(out, "                            diagnostics at the same grid size")
	fmt.fprintln(out, "      --sixel-cell <size>   Sixel pixels per cell: auto, 4x8, 6x12, 8x16,")
	fmt.fprintln(out, "                            10x20, or 12x24. Default auto detects the terminal")
	fmt.fprintln(out, "                            with TIOCGWINSZ, falling back to 8x16.")
	fmt.fprintln(out, "                            Applies only to sixel.")
	fmt.fprintln(out, "  -h, --help                Show this help")
	fmt.fprintln(out)
	fmt.fprintln(out, "Legacy positional form: <image> [mode] [color] [algo]")
}

main :: proc() {
	if len(os.args) < 2 {
		print_usage(to_stderr = true)
		os.exit(1)
	}

	mode := config.Render_Mode.Full_Block
	colour := config.Color_Mode.True_Color
	quality := config.DEFAULT_QUALITY
	grayscale := false
	grey_processing := config.Grey_Processing.Pre
	sixel_cell := config.Sixel_Cell_Size.Auto
	fullscreen := false
	compare := false
	mode_set, colour_set, algorithm_set := false, false, false

	positionals: [dynamic]string
	defer delete(positionals)

	for i := 1; i < len(os.args); i += 1 {
		arg := os.args[i]
		if arg == "--" {
			for j := i + 1; j < len(os.args); j += 1 {
				append(&positionals, os.args[j])
			}
			break
		}

		if len(arg) <= 1 || arg[0] != '-' {
			append(&positionals, arg)
			continue
		}

		name := arg
		value := ""
		has_value := false
		if eq := strings.index_byte(arg, '='); eq >= 0 {
			name = arg[:eq]
			value = arg[eq + 1:]
			has_value = true
		}

		switch name {
		case "-h", "--help":
			print_usage()
			os.exit(0)

		case "-f", "--fullscreen":
			if has_value {
				fmt.eprintfln("Flag %s does not take a value", name)
				os.exit(1)
			}
			fullscreen = true

		case "--fit", "--no-fullscreen":
			if has_value {
				fmt.eprintfln("Flag %s does not take a value", name)
				os.exit(1)
			}
			fullscreen = false

		case "--compare":
			if has_value {
				fmt.eprintfln("Flag %s does not take a value", name)
				os.exit(1)
			}
			compare = true

		case "-m", "--mode":
			if !has_value {
				i += 1
				if i >= len(os.args) {
					fmt.eprintfln("Missing value for %s", name)
					os.exit(1)
				}
				value = os.args[i]
			}
			parsed, ok := config.parse_mode(value)
			if !ok {
				fmt.eprintfln(
					"Unknown mode: %s (expected ascii, full, half, quadrant, braille, sextant, octant, or sixel)",
					value,
				)
				os.exit(1)
			}
			mode = parsed
			mode_set = true

		case "-c", "--color", "--colour":
			if !has_value {
				i += 1
				if i >= len(os.args) {
					fmt.eprintfln("Missing value for %s", name)
					os.exit(1)
				}
				value = os.args[i]
			}
			parsed, ok := config.parse_color_mode(value)
			if !ok {
				fmt.eprintfln(
					"Unknown color mode: %s (expected truecolor, 256, or 16)",
					value,
				)
				os.exit(1)
			}
			colour = parsed
			colour_set = true

		case "--grayscale", "--grey":
			if !has_value {
				i += 1
				if i >= len(os.args) {
					fmt.eprintfln("Missing value for %s", name)
					os.exit(1)
				}
				value = os.args[i]
			}
			parsed, ok := config.parse_bool(value)
			if !ok {
				fmt.eprintfln("Invalid grayscale value: %s (expected true or false)", value)
				os.exit(1)
			}
			grayscale = parsed

		case "--grey-processing", "--gray-processing":
			if !has_value {
				i += 1
				if i >= len(os.args) {
					fmt.eprintfln("Missing value for %s", name)
					os.exit(1)
				}
				value = os.args[i]
			}
			parsed, ok := config.parse_grey_processing(value)
			if !ok {
				fmt.eprintfln("Invalid grey processing mode: %s (expected pre or post)", value)
				os.exit(1)
			}
			grey_processing = parsed

		case "--sixel-cell":
			if !has_value {
				i += 1
				if i >= len(os.args) {
					fmt.eprintfln("Missing value for %s", name)
					os.exit(1)
				}
				value = os.args[i]
			}
			parsed, ok := config.parse_sixel_cell_size(value)
			if !ok {
				fmt.eprintfln(
					"Invalid sixel cell size: %s (expected auto, 4x8, 6x12, 8x16, 10x20, or 12x24)",
					value,
				)
				os.exit(1)
			}
			sixel_cell = parsed

		case "-a", "--algo", "--algorithm":
			if !has_value {
				i += 1
				if i >= len(os.args) {
					fmt.eprintfln("Missing value for %s", name)
					os.exit(1)
				}
				value = os.args[i]
			}
			parsed, ok := config.parse_cell_color_algorithm(value)
			if !ok {
				fmt.eprintfln(
					"Unknown image algorithm: %s (expected auto, two_means, kmeans_pp, otsu, median_mad, outlier, luminance_split, spatial, gradient, or adaptive)",
					value,
				)
				os.exit(1)
			}
			config.active_cell_color_algorithm = parsed
			algorithm_set = true

		case "-q", "--quality":
			if !has_value {
				i += 1
				if i >= len(os.args) {
					fmt.eprintfln("Missing value for %s", name)
					os.exit(1)
				}
				value = os.args[i]
			}
			parsed, ok := config.parse_quality(value)
			if !ok {
				fmt.eprintfln(
					"Invalid quality mode: %s (expected fastest, fast, decent, quality, or highquality)",
					value,
				)
				os.exit(1)
			}
			quality = parsed

		case:
			fmt.eprintfln("Unknown flag: %s", name)
			print_usage(to_stderr = true)
			os.exit(1)
		}
	}

	if len(positionals) > 4 {
		fmt.eprintfln("Too many positional arguments")
		print_usage(to_stderr = true)
		os.exit(1)
	}
	if len(positionals) == 0 {
		fmt.eprintfln("Missing image or video path")
		print_usage(to_stderr = true)
		os.exit(1)
	}

	path := positionals[0]

	if len(positionals) >= 2 && !mode_set {
		parsed, ok := config.parse_mode(positionals[1])
		if !ok {
			fmt.eprintfln(
				"Unknown mode: %s (expected ascii, full, half, quadrant, braille, sextant, octant, or sixel)",
				positionals[1],
			)
			os.exit(1)
		}
		mode = parsed
	}

	if len(positionals) >= 3 && !colour_set {
		parsed, ok := config.parse_color_mode(positionals[2])
		if !ok {
			fmt.eprintfln(
				"Unknown color mode: %s (expected truecolor, 256, or 16)",
				positionals[2],
			)
			os.exit(1)
		}
		colour = parsed
	}

	if len(positionals) >= 4 && !algorithm_set {
		parsed, ok := config.parse_cell_color_algorithm(positionals[3])
		if !ok {
			fmt.eprintfln(
				"Unknown image algorithm: %s (expected auto, two_means, kmeans_pp, otsu, median_mad, outlier, luminance_split, spatial, gradient, or adaptive)",
				positionals[3],
			)
			os.exit(1)
		}
		config.active_cell_color_algorithm = parsed
	}

	media := imaging.media_kind_by_ext(path)
	if media == imaging.Media_Kind.Unknown {
		fmt.eprintfln("Unknown file format: %s", path)
		os.exit(1)
	}
	if media == imaging.Media_Kind.Video {
		fmt.eprintln("Video rendering is not implemented yet")
		os.exit(1)
	}

	img := imaging.read_image(path)
	defer imaging.destroy_image(img)
	drawingBoard := term.get_terminal_size()

	config.active_color_mode = colour
	config.active_grayscale = grayscale
	config.active_quality = quality

	if mode == .Sixel {
		cell_w, cell_h := config.sixel_cell_pixels(config.DEFAULT_SIXEL_CELL_SIZE)
		if sixel_cell == .Auto {
			detected_w, detected_h, ok := term.get_terminal_cell_pixels()
			if ok {
				cell_w, cell_h = detected_w, detected_h
			}
		} else {
			cell_w, cell_h = config.sixel_cell_pixels(sixel_cell)
		}

		max_w := max(1, drawingBoard.cols * cell_w)
		max_h := max(1, drawingBoard.rows * cell_h)
		dst_w, dst_h := max_w, max_h
		if !fullscreen {
			dst_w, dst_h = imaging.fit_pixel_size(img.width, img.height, max_w, max_h)
		}

		if img.channels != 3 || dst_w != img.width || dst_h != img.height {
			lib.downscaleImage(img, dst_w, dst_h, 3)
		}

		ctx, ok := lib.sixel_context_init()
		if !ok {
			fmt.eprintln("Failed to initialize libsixel context")
			os.exit(1)
		}
		defer lib.sixel_context_destroy(&ctx)

		if !lib.sixel_print_image(&ctx, img, colour, grayscale) {
			os.exit(1)
		}
		fmt.println()
		return
	}

	grayscale_pre := grayscale && grey_processing == .Pre
	imaging.downscaleImageTerminal(img, drawingBoard, mode, fullscreen, grayscale_pre)
	if compare {
		config.active_grayscale = grayscale
		config.active_color_mode = .True_Color
		fmt.eprintln("=== truecolor ===")
		s1 := render.convertImageToTextUnicode(img, mode)
		fmt.print(s1)
		delete(s1)

		config.active_color_mode = .Color_256
		render.dither_enabled = false
		fmt.eprintln("=== 256-color OKLab (no dither) ===")
		s2 := render.convertImageToTextUnicode(img, mode)
		fmt.print(s2)
		delete(s2)

		render.dither_enabled = true
		fmt.eprintln("=== 256-color OKLab + Bayer 4x4 ===")
		s3 := render.convertImageToTextUnicode(img, mode)
		fmt.print(s3)
		delete(s3)
		return
	}

	str := render.convertImageToTextUnicode(img, mode)
	defer delete(str)
	fmt.print(str)
}
