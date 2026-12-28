package main

import "core:fmt"
import "core:os"
import "core:strings"

print_usage :: proc(to_stderr := false) {
	out := os.stdout
	if to_stderr {
		out = os.stderr
	}

	fmt.fprintfln(out, "Usage: %s <image-or-video> [options]", os.args[0])
	fmt.fprintln(out)
	fmt.fprintln(out, "Options:")
	fmt.fprintln(out, "  -m, --mode <mode>       full, half, braille, sextant, octant, or sixel")
	fmt.fprintln(out, "  -c, --color <mode>      truecolor, 256, 16, or grayscale")
	fmt.fprintln(out, "  -a, --algo <name>       two_means, kmeans_pp, otsu, median_mad,")
	fmt.fprintln(out, "                          outlier, luminance_split, spatial, gradient, adaptive")
	fmt.fprintln(out, "  -f, --fullscreen        stretch the image to fill the entire terminal")
	fmt.fprintln(out, "      --fit               preserve aspect ratio and only downscale when needed (default)")
	fmt.fprintln(out, "  -h, --help              show this help")
	fmt.fprintln(out)
	fmt.fprintln(out, "Legacy positional form: <image> [mode] [color] [algo]")
}

main :: proc() {
	if len(os.args) < 2 {
		print_usage(to_stderr = true)
		os.exit(1)
	}

	mode := Render_Mode.Full_Block
	colour := Color_Mode.True_Color
	fullscreen := false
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

		case "-m", "--mode":
			if !has_value {
				i += 1
				if i >= len(os.args) {
					fmt.eprintfln("Missing value for %s", name)
					os.exit(1)
				}
				value = os.args[i]
			}
			parsed, ok := parse_mode(value)
			if !ok {
				fmt.eprintfln(
					"Unknown mode: %s (expected full, half, braille, sextant, octant, or sixel)",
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
			parsed, ok := parse_color_mode(value)
			if !ok {
				fmt.eprintfln(
					"Unknown color mode: %s (expected truecolor, 256, 16, or grayscale)",
					value,
				)
				os.exit(1)
			}
			colour = parsed
			colour_set = true

		case "-a", "--algo", "--algorithm":
			if !has_value {
				i += 1
				if i >= len(os.args) {
					fmt.eprintfln("Missing value for %s", name)
					os.exit(1)
				}
				value = os.args[i]
			}
			parsed, ok := parse_cell_color_algorithm(value)
			if !ok {
				fmt.eprintfln(
					"Unknown image algorithm: %s (expected two_means, kmeans_pp, otsu, median_mad, outlier, luminance_split, spatial, gradient, or adaptive)",
					value,
				)
				os.exit(1)
			}
			active_cell_color_algorithm = parsed
			algorithm_set = true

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
		parsed, ok := parse_mode(positionals[1])
		if !ok {
			fmt.eprintfln(
				"Unknown mode: %s (expected full, half, braille, sextant, octant, or sixel)",
				positionals[1],
			)
			os.exit(1)
		}
		mode = parsed
	}

	if len(positionals) >= 3 && !colour_set {
		parsed, ok := parse_color_mode(positionals[2])
		if !ok {
			fmt.eprintfln(
				"Unknown color mode: %s (expected truecolor, 256, 16, or grayscale)",
				positionals[2],
			)
			os.exit(1)
		}
		colour = parsed
	}

	if len(positionals) >= 4 && !algorithm_set {
		parsed, ok := parse_cell_color_algorithm(positionals[3])
		if !ok {
			fmt.eprintfln(
				"Unknown image algorithm: %s (expected two_means, kmeans_pp, otsu, median_mad, outlier, luminance_split, spatial, gradient, or adaptive)",
				positionals[3],
			)
			os.exit(1)
		}
		active_cell_color_algorithm = parsed
	}

	media := media_kind_by_ext(path)
	if media == Media_Kind.Unknown {
		fmt.eprintfln("Unknown file format: %s", path)
		os.exit(1)
	}
	if media == Media_Kind.Video {
		fmt.eprintln("Video rendering is not implemented yet")
		os.exit(1)
	}

	img := read_image(path)
	drawingBoard := get_terminal_size()
	downscaleImageTerminal(img, drawingBoard, mode, fullscreen)
	str := convertImageToTextUnicode(img, mode)
	fmt.print(str)
}
