package main

import "core:image"
import "core:fmt"
import "core:os"

mode := Render_Mode.Full_Block
colour := Color_Mode.True_Color
media := Media_Kind.Unknown
image : ^image.Image

main :: proc() {
	if len(os.args) < 2 {
		fmt.eprintfln("Usage: %s <image-or-video> [full|half|braille|sextant|octant|sixel] [truecolor|256|16|grayscale]", os.args[0])
		os.exit(1)
	}

	path := os.args[1]

	if len(os.args) >= 3 {
		parsed, ok := parse_mode(os.args[2])
		if !ok {
			fmt.eprintfln("Unknown mode: %s (expected full, half, braille, sextant, octant, or sixel)", os.args[2])
			os.exit(1)
		}
		mode = parsed
	}

	if len(os.args) >= 4 {
		parsed_color, ok := parse_color_mode(os.args[3])
		if !ok {
			fmt.eprintfln("Unknown color mode: %s (expected truecolor, 256, 16, or grayscale)", os.args[3])
			os.exit(1)
		}
    colour = parsed_color
	}

  media := media_kind_by_ext(path)
  if media == Media_Kind.Unknown{
		fmt.eprintfln("Unknown file format", os.args[3])
		os.exit(1)
  }

}
