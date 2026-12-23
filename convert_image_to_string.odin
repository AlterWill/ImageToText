package main

import "core:image"
import "core:strings"

// BUG 
// the cause of seg fault
convertImageToTextRGBA :: proc(img: ^image.Image) -> string {
	builder := strings.builder_make()
	//defer strings.builder_destroy(&builder)

	pixels := img.pixels
	cell: RGB


	for i: int = 0; i < len(pixels); i += img.channels {
		cell.r = pixels[i]
		cell.g = pixels[i + 1]
		cell.b = pixels[i + 2]

		//write_fg_rgb(&builder, cell)
		write_bg_rgb(&builder, cell)
    // TODO: reminder to change " " to a variable or something 
    // to handle different characters for outputs
    // or just use separte functions for each
		strings.write_string(&builder, " ")
		write_reset(&builder)

		if i % img.width * img.channels == 0 {
			strings.write_string(&builder, "\n")
		}
	}

  // maybe making a allocation here
	return strings.to_string(builder)
}
