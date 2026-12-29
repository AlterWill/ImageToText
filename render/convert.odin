package render

import "core:fmt"
import "core:image"
import "core:strings"
import "../config"

// -----------------------------------------------------------------------------
// Cell color clustering
// -----------------------------------------------------------------------------

convertImageToTextRGBABlock :: proc(img: ^image.Image) -> string {
	builder := strings.builder_make()
	//defer strings.builder_destroy(&builder)

	pixels := img.pixels
	cell: RGB

	for i: int = 0; i < len(pixels); i += img.channels {
		cell.r = pixels[i]
		cell.g = pixels[i + 1]
		cell.b = pixels[i + 2]

		write_bg_color(&builder, cell)
		strings.write_string(&builder, " ")
		write_reset(&builder)

		if i % img.width * img.channels == 0 {
			strings.write_string(&builder, "\n")
		}
	}

	// maybe making a allocation here
	return strings.to_string(builder)
}

convertImageToTextRGBAHalfBlock :: proc(img: ^image.Image) -> string {
	builder := strings.builder_make()

	for y := 0; y < img.height; y += 2 {
		for x := 0; x < img.width; x += 1 {
			top := pixel_at(img, x, y)
			bottom := pixel_at(img, x, y + 1) // returns black if out of bounds

				write_fg_bg_color(&builder, bottom, top)
			strings.write_string(&builder, "▄")
			write_reset(&builder)
		}
		strings.write_byte(&builder, '\n')
	}

	return strings.to_string(builder)
}

// Returns the RGB color at pixel (x, y). Out-of-bounds returns black.
// Coordinates are int because image dimensions are int (u8 only covers 0..255).
pixel_at :: proc(img: ^image.Image, x, y: int) -> RGB {
	if img == nil || x < 0 || y < 0 || x >= img.width || y >= img.height {
		return {}
	}
	if img.channels < 1 {
		return {}
	}

	idx := (y * img.width + x) * img.channels
	p := img.pixels

	switch img.channels {
	case 1:
		v := p[idx]
		return RGB{v, v, v}
	case 2:
		v := p[idx]
		return RGB{v, v, v}
	case 3:
		return RGB{p[idx], p[idx + 1], p[idx + 2]}
	case 4:
		return RGB{p[idx], p[idx + 1], p[idx + 2]}
	}
	return {}
}


convertImageToTextUnicode :: proc(img: ^image.Image, mode: config.Render_Mode) -> string {
	builder := strings.builder_make()

	if img == nil || img.width <= 0 || img.height <= 0 {
		return strings.to_string(builder)
	}
	if img.depth != 8 {
		fmt.eprintfln(
			"convertImageToTextUnicode: unsupported bit depth %d (expected 8)",
			img.depth,
		)
		return strings.to_string(builder)
	}

	cellW, cellH := config.mode_subpixels(mode)
	cell_count := cellW * cellH
	cell := make([]Cell_Color, cell_count)
	defer delete(cell)

	style := Style_State{}
	style_init(&style)

	for y := 0; y < img.height; y += cellH {
		for x := 0; x < img.width; x += cellW {
			for dy in 0 ..< cellH {
				for dx in 0 ..< cellW {
					cell[dy * cellW + dx] = make_cell_color(pixel_at(img, x + dx, y + dy))
				}
			}

			dither := bayer_dither(x / cellW, y / cellH)

			switch mode {
			case .Ascii:
				c := pixel_at(img, x, y)
				luminance := rgb_luminance(c)
				glyph, density := ascii_glyph_for_luminance(luminance)

				fg := c
				if config.active_grayscale {
					target := f32(luminance) / 255.0
					gray_value := 0
					if density > 0 {
						desired := clamp(target / density, 0.0, 1.0)
						gray_value = int(desired * 255.0 + 0.5)
					}
					fg = RGB{u8(gray_value), u8(gray_value), u8(gray_value)}
				}

				style_set_fg_color(&builder, &style, fg)
				style_set_bg_color(&builder, &style, RGB{})
				strings.write_byte(&builder, glyph)

			case .Full_Block:
				c := pixel_at(img, x, y)
				style_set_bg_color(&builder, &style, c, dither)
				strings.write_byte(&builder, ' ')

			case .Half_Block:
				top := pixel_at(img, x, y)
				bottom := pixel_at(img, x, y + 1)
				style_set_fg_color(&builder, &style, bottom, dither)
				style_set_bg_color(&builder, &style, top, dither)
				strings.write_string(&builder, "▄")

			case .Braille, .Sextant, .Octant, .Quadrant:
				mask: u16
				if config.active_color_mode == .True_Color {
					fg, bg: RGB
					if config.active_cell_color_algorithm == .Auto {
						auto_fg, auto_bg, auto_mask := auto_cell_colors_truecolor(
							cell[:cell_count],
							cell_count,
							cellW,
							cellH,
							config.active_quality,
						)
						fg, bg, mask = auto_fg, auto_bg, auto_mask
					} else {
						explicit_fg, explicit_bg, explicit_mask := run_cell_algorithm(
							config.active_cell_color_algorithm,
							cell[:cell_count],
							cell_count,
							cellW,
							cellH,
						)
						fg, bg, mask = explicit_fg, explicit_bg, explicit_mask
					}
					style_set_fg_color(&builder, &style, fg, dither)
					style_set_bg_color(&builder, &style, bg, dither)
				} else {
					fg_index, bg_index: u8
					if config.active_cell_color_algorithm == .Auto {
						auto_fg_index, auto_bg_index, auto_mask := auto_cell_colors_palette(
							cell[:cell_count],
							cell_count,
							cellW,
							cellH,
							config.active_color_mode,
							config.active_quality,
							dither,
						)
						fg_index, bg_index, mask = auto_fg_index, auto_bg_index, auto_mask
					} else {
						_, _, explicit_mask := run_cell_algorithm(
							config.active_cell_color_algorithm,
							cell[:cell_count],
							cell_count,
							cellW,
							cellH,
						)
						mask = explicit_mask
						explicit_fg_index, explicit_bg_index := quantize_cell_palette(
							cell[:cell_count],
							cell_count,
							mask,
							config.active_color_mode,
							dither,
						)
						fg_index, bg_index = explicit_fg_index, explicit_bg_index
					}
					palette_16_gray_dither_cell(
						cell[:cell_count],
						cell_count,
						&mask,
						&fg_index,
						&bg_index,
						cellW,
						cellH,
						x,
						y,
					)
					style_set_fg_index(&builder, &style, fg_index)
					style_set_bg_index(&builder, &style, bg_index)
				}
				strings.write_rune(&builder, glyph_for_mask(mode, mask))

			case .Sixel:
				// Sixel is not glyph-based; handled separately.
			}
		}

		if y + cellH < img.height {
			strings.write_byte(&builder, '\n')
		} else {
			style_reset(&builder, &style)
			strings.write_byte(&builder, '\n')
		}
	}
	style_reset(&builder, &style)

	return strings.to_string(builder)
}
