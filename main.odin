package main

import "core:fmt"
import "core:image"
import "core:os"

mode := Render_Mode.Full_Block
colour := Color_Mode.True_Color
media := Media_Kind.Unknown
image: ^image.Image
drawingBoard: size

/* TODO 
❯ odin run . -- ~/Pictures/wallpaper/aesthetic-astronaut-laptop-quegmvv6tzu992n1_upscayl_4x_digital-art-4x.png full truecolor

debug this 
*/

main :: proc() {
	if len(os.args) < 2 {
		fmt.eprintfln(
			"Usage: %s <image-or-video> [full|half|braille|sextant|octant|sixel] [truecolor|256|16|grayscale] [two_means|luminance|outlier]",
			os.args[0],
		)
		os.exit(1)
	}

	path := os.args[1]

	if len(os.args) >= 3 {
		parsed_mode, ok := parse_mode(os.args[2])
		if !ok {
			fmt.eprintfln(
				"Unknown mode: %s (expected full, half, braille, sextant, octant, or sixel)",
				os.args[2],
			)
			os.exit(1)
		}
		mode = parsed_mode
	}

	if len(os.args) >= 4 {
		parsed_colour, ok := parse_color_mode(os.args[3])
		if !ok {
			fmt.eprintfln(
				"Unknown color mode: %s (expected truecolor, 256, 16, or grayscale)",
				os.args[3],
			)
			os.exit(1)
		}
		colour = parsed_colour
	}

	if len(os.args) >= 5 {
		parsed_algorithm, ok := parse_cell_color_algorithm(os.args[4])
		if !ok {
			fmt.eprintfln(
				"Unknown image algorithm: %s (expected two_means, luminance, or outlier)",
				os.args[4],
			)
			os.exit(1)
		}
		active_cell_color_algorithm = parsed_algorithm
	}

	media := media_kind_by_ext(path)
	if media == Media_Kind.Unknown {
		fmt.eprintfln("Unknown file format", os.args[3])
		os.exit(1)
	}
	resImageSize: size
	img := read_image(path)
	drawingBoard = get_terminal_size()
	downscaleImageTerminal(img, drawingBoard)
	str := convertImageToTextUnicode(img, mode)
	fmt.print( str, '\n')
  write_file(str,"debug.txt")
}
