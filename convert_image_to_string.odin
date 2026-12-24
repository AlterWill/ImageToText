package main

import "core:fmt"
import "core:image"
import "core:strings"

Cell_Color_Algorithm :: enum {
	Two_Means,     // best default
	Outlier,       // distance-from-average (good for line art)
	Luminance_split,
}

active_cell_color_algorithm: Cell_Color_Algorithm = .Two_Means

parse_cell_color_algorithm :: proc(s: string) -> (Cell_Color_Algorithm, bool) {
	lower := strings.to_lower(s, context.temp_allocator)
	switch lower {
	case "two_means", "two-means", "twomeans", "2means", "2-means", "kmeans", "k-means", "two":
		return .Two_Means, true
	case "luminance_split", "luminance", "lum", "luma", "brightness", "threshold":
		return .Luminance_split, true
	case "outlier", "distance", "edge", "avg_distance", "average_distance":
		return .Outlier, true
	}
	return .Two_Means, false
}

convertImageToTextRGBABlock :: proc(img: ^image.Image) -> string {
	builder := strings.builder_make()
	//defer strings.builder_destroy(&builder)

	pixels := img.pixels
	cell: RGB

	for i: int = 0; i < len(pixels); i += img.channels {
		cell.r = pixels[i]
		cell.g = pixels[i + 1]
		cell.b = pixels[i + 2]

		write_bg_rgb(&builder, cell)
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

			write_fg_bg_rgb(&builder, bottom, top)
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

@(private)
cell_luminance :: proc(p: RGB) -> int {
	return (int(p.r) * 77 + int(p.g) * 150 + int(p.b) * 29) >> 8
}

@(private)
cell_dist2 :: proc(a, b: RGB) -> int {
	dr := int(a.r) - int(b.r)
	dg := int(a.g) - int(b.g)
	db := int(a.b) - int(b.b)
	return dr * dr + dg * dg + db * db
}

// Simple threshold split: bright/dark by average luminance.
cell_colors_luminance_split :: proc(cell: []RGB, count: int) -> (fg, bg: RGB, mask: u16) {
	total := 0
	for i in 0 ..< count {
		total += cell_luminance(cell[i])
	}
	avg := total / count

	on_r, on_g, on_b, on_count := 0, 0, 0, 0
	off_r, off_g, off_b, off_count := 0, 0, 0, 0

	for i in 0 ..< count {
		p := cell[i]
		if cell_luminance(p) >= avg {
			mask |= u16(1) << uint(i)
			on_r += int(p.r)
			on_g += int(p.g)
			on_b += int(p.b)
			on_count += 1
		} else {
			off_r += int(p.r)
			off_g += int(p.g)
			off_b += int(p.b)
			off_count += 1
		}
	}

	if on_count > 0 {
		fg = RGB{u8(on_r / on_count), u8(on_g / on_count), u8(on_b / on_count)}
	}
	if off_count > 0 {
		bg = RGB{u8(off_r / off_count), u8(off_g / off_count), u8(off_b / off_count)}
	}
	if on_count == 0 {
		fg = bg
	}
	if off_count == 0 {
		bg = fg
	}
	return
}

// Algorithm 2: 2-means clustering in RGB space.
// Finds two representative colors, then assigns each subpixel to the nearer one.
// Returns the color of the minority cluster as fg and the majority as bg.
cell_colors_two_means :: proc(cell: []RGB, count: int) -> (fg, bg: RGB, mask: u16) {
	if count <= 0 {
		return
	}
	if count == 1 {
		return cell[0], cell[0], 1
	}

	// Seed A = darkest pixel. Seed B = pixel farthest from A.
	a := 0
	for i in 1 ..< count {
		if cell_luminance(cell[i]) < cell_luminance(cell[a]) {
			a = i
		}
	}

	b := 0
	best := -1
	for i in 0 ..< count {
		d := cell_dist2(cell[a], cell[i])
		if d > best {
			best = d
			b = i
		}
	}

	fg = cell[a]
	bg = cell[b]

	prev_fg, prev_bg := fg, bg
	prev_mask: u16 = 0
	have_prev := false
	on_count, off_count := 0, 0

	for _ in 0 ..< 2 {
		on_r, on_g, on_b := 0, 0, 0
		off_r, off_g, off_b := 0, 0, 0
		on_count, off_count = 0, 0
		m: u16 = 0

		for i in 0 ..< count {
			p := cell[i]
			if cell_dist2(p, fg) <= cell_dist2(p, bg) {
				m |= u16(1) << uint(i)
				on_r += int(p.r)
				on_g += int(p.g)
				on_b += int(p.b)
				on_count += 1
			} else {
				off_r += int(p.r)
				off_g += int(p.g)
				off_b += int(p.b)
				off_count += 1
			}
		}

		if on_count == 0 || off_count == 0 {
			if !have_prev {
				return cell_colors_luminance_split(cell, count)
			}
			return prev_fg, prev_bg, prev_mask
		}

		new_fg := RGB{u8(on_r / on_count), u8(on_g / on_count), u8(on_b / on_count)}
		new_bg := RGB{u8(off_r / off_count), u8(off_g / off_count), u8(off_b / off_count)}

		prev_fg, prev_bg, prev_mask = new_fg, new_bg, m
		have_prev = true
		fg, bg, mask = new_fg, new_bg, m
	}

	// Prefer the minority cluster as the foreground (dots/details).
	if on_count > off_count {
		fg, bg = bg, fg
		all_mask := u16((1 << uint(count)) - 1)
		mask = all_mask ~ mask
	}

	return fg, bg, mask
}

// Algorithm 3: outlier detection against the cell's average color.
// Pixels sufficiently far from the average become foreground; the rest become
// background. Useful for line-art/icons where the background is mostly uniform.
cell_colors_outlier :: proc(
	cell: []RGB,
	count: int,
	threshold: int = 48,
) -> (
	fg, bg: RGB,
	mask: u16,
) {
	if count <= 0 {
		return
	}
	if count == 1 {
		return cell[0], cell[0], 1
	}

	sum_r, sum_g, sum_b := 0, 0, 0
	for i in 0 ..< count {
		p := cell[i]
		sum_r += int(p.r)
		sum_g += int(p.g)
		sum_b += int(p.b)
	}
	avg := RGB{u8(sum_r / count), u8(sum_g / count), u8(sum_b / count)}
	th2 := threshold * threshold

	on_r, on_g, on_b, on_count := 0, 0, 0, 0
	off_r, off_g, off_b, off_count := 0, 0, 0, 0

	for i in 0 ..< count {
		p := cell[i]
		if cell_dist2(p, avg) > th2 {
			mask |= u16(1) << uint(i)
			on_r += int(p.r)
			on_g += int(p.g)
			on_b += int(p.b)
			on_count += 1
		} else {
			off_r += int(p.r)
			off_g += int(p.g)
			off_b += int(p.b)
			off_count += 1
		}
	}

	// If everything or nothing is an outlier, this threshold is unusable.
	if on_count == 0 || off_count == 0 {
		return cell_colors_luminance_split(cell, count)
	}

	fg = RGB{u8(on_r / on_count), u8(on_g / on_count), u8(on_b / on_count)}
	bg = RGB{u8(off_r / off_count), u8(off_g / off_count), u8(off_b / off_count)}
	return
}

convertImageToTextUnicode :: proc(img: ^image.Image, mode: Render_Mode) -> string {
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

	cellW, cellH := mode_subpixels(mode)
	cell_count := cellW * cellH
	cell := make([]RGB, cell_count)
	defer delete(cell)

	for y := 0; y < img.height; y += cellH {
		for x := 0; x < img.width; x += cellW {
			for dy in 0 ..< cellH {
				for dx in 0 ..< cellW {
					cell[dy * cellW + dx] = pixel_at(img, x + dx, y + dy)
				}
			}

			switch mode {
			case .Full_Block:
				c := pixel_at(img, x, y)
				write_bg_rgb(&builder, c)
				strings.write_byte(&builder, ' ')
				write_reset(&builder)

			case .Half_Block:
				top := pixel_at(img, x, y)
				bottom := pixel_at(img, x, y + 1)
				write_fg_bg_rgb(&builder, bottom, top)
				strings.write_string(&builder, "▄")
				write_reset(&builder)

			case .Braille, .Sextant, .Octant:
				fg, bg: RGB
				mask: u16
				switch active_cell_color_algorithm {
				case .Two_Means:
					fg, bg, mask = cell_colors_two_means(cell[:cell_count], cell_count)
				case .Outlier:
					fg, bg, mask = cell_colors_outlier(cell[:cell_count], cell_count)
				case .Luminance_split:
					fg, bg, mask = cell_colors_luminance_split(cell[:cell_count], cell_count)
				}

				write_fg_rgb(&builder, fg)
				write_bg_rgb(&builder, bg)
				strings.write_rune(&builder, glyph_for_mask(mode, mask))
				write_reset(&builder)

			case .Sixel:
			// Sixel is not glyph-based; handled separately.
			}
		}
		strings.write_byte(&builder, '\n')
	}

	return strings.to_string(builder)
}
