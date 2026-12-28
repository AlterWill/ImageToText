package render

import "../config"

// Terminal palette definitions, perceptual matching, and cell quantization.

@(private)
color16_palette := [16]RGB{
	{0, 0, 0},
	{128, 0, 0},
	{0, 128, 0},
	{128, 128, 0},
	{0, 0, 128},
	{128, 0, 128},
	{0, 128, 128},
	{192, 192, 192},
	{128, 128, 128},
	{255, 0, 0},
	{0, 255, 0},
	{255, 255, 0},
	{0, 0, 255},
	{255, 0, 255},
	{0, 255, 255},
	{255, 255, 255},
}

@(private)
color256_palette: [256]RGB

@(private)
palette_oklab: [256]OKLab

@(private)
palette_cie: [256]CIELab

@(private)
palette_is_neutral: [256]bool

@(private)
palette_is_white: [256]bool

@(private)
NEAR_WHITE_L :: f32(0.96)

@(private)
CHROMA_PENALTY :: f32(1.15)

@(private)
cube_levels := [6]int{0, 95, 135, 175, 215, 255}

@(init)
init_color_tables :: proc "contextless" () {
	for i in 0 ..< 16 {
		color256_palette[i] = color16_palette[i]
	}
	for r in 0 ..< 6 {
		for g in 0 ..< 6 {
			for b in 0 ..< 6 {
				idx := 16 + (r * 6 + g) * 6 + b
				color256_palette[idx] = RGB{
					u8(cube_levels[r]),
					u8(cube_levels[g]),
					u8(cube_levels[b]),
				}
			}
		}
	}
	for i in 0 ..< 24 {
		v := u8(8 + i * 10)
		color256_palette[232 + i] = RGB{v, v, v}
	}
	for i in 0 ..< 256 {
		c := color256_palette[i]
		palette_oklab[i] = rgb_to_oklab_exact(c)
		palette_cie[i] = rgb_to_cie_lab_exact(c)
		palette_is_neutral[i] = c.r == c.g && c.g == c.b
		palette_is_white[i] = c.r == 255 && c.g == 255 && c.b == 255
	}
}

@(private)
rgb_luminance :: proc(c: RGB) -> int {
	return (int(c.r) * 77 + int(c.g) * 150 + int(c.b) * 29) >> 8
}

@(private)
palette_entry :: proc(mode: config.Color_Mode, index: int) -> RGB {
	if mode == .Color_16 {
		return color16_palette[index]
	}
	return color256_palette[index]
}

// Perceptual color distance, expressed as an integer cost.
palette_color_distance :: proc(a, b: RGB) -> int {
	return cie_dist2_int(rgb_to_cie_lab(a), rgb_to_cie_lab(b))
}

@(private)
palette_entry_distance :: proc(target: OKLab, chromatic: bool, index: int) -> int {
	// Prefer pure white over the 238-gray ramp entry for near-white neutral
	// colours. Without this, small shading differences around 246 sRGB snap to
	// two very different entries and expose large grey patches in white areas.
	if !chromatic && target.l >= NEAR_WHITE_L && palette_is_white[index] {
		return 0
	}
	d := lab_dist2_int(target, palette_oklab[index])
	if chromatic && !config.active_grayscale && palette_is_neutral[index] {
		d = int(f32(d) * CHROMA_PENALTY)
	}
	return d
}

@(private)
palette_entry_distance_cie :: proc(target: CIELab, index: int) -> int {
	return cie_dist2_int(target, palette_cie[index])
}

@(private)
palette_cell_distance :: proc(
	p: Cell_Color,
	dither: OKLab,
	index: int,
	mode: config.Color_Mode,
) -> int {
	if mode == .Color_16 {
		return palette_entry_distance_cie(p.cie, index)
	}
	target := OKLab{
		l = p.lab.l + dither.l,
		a = p.lab.a + dither.a,
		b = p.lab.b + dither.b,
	}
	return palette_entry_distance(target, p.chromatic, index)
}

@(private)
palette_nearest_slot_cie :: proc(
	target: CIELab,
	mode: config.Color_Mode,
	exclude_index := -1,
) -> (best_slot: int, best_dist: int) {
	best_dist = 1 << 60
	n := palette_allowed_count(mode)
	for slot in 0 ..< n {
		idx := palette_allowed_index(mode, slot)
		if idx == exclude_index {
			continue
		}
		d := palette_entry_distance_cie(target, idx)
		if d < best_dist {
			best_dist = d
			best_slot = slot
		}
	}
	return
}

@(private)
palette_nearest_slot_lab :: proc(
	target: OKLab,
	chromatic: bool,
	mode: config.Color_Mode,
	exclude_index := -1,
) -> (best_slot: int, best_dist: int) {
	best_dist = 1 << 60
	n := palette_allowed_count(mode)
	for slot in 0 ..< n {
		idx := palette_allowed_index(mode, slot)
		if idx == exclude_index {
			continue
		}
		d := palette_entry_distance(target, chromatic, idx)
		if d < best_dist {
			best_dist = d
			best_slot = slot
		}
	}
	return
}

// Returns the number of palette slots usable in the active grayscale/palette mode.
@(private)
palette_allowed_count :: proc(mode: config.Color_Mode) -> int {
	if config.active_grayscale {
		if mode == .Color_16 {
			return 4
		}
		return 26
	}
	if mode == .Color_16 {
		return 16
	}
	// 0..15 are terminal-theme dependent, so avoid them for 256-color output.
	return 240
}

@(private)
palette_allowed_index :: proc(mode: config.Color_Mode, slot: int) -> int {
	if config.active_grayscale {
		if mode == .Color_16 {
			neutral := [4]int{0, 8, 7, 15}
			return neutral[slot]
		}
		if slot == 0 {
			return 16
		}
		if slot == 1 {
			return 231
		}
		return 232 + (slot - 2)
	}
	if mode == .Color_16 {
		return slot
	}
	return 16 + slot
}

@(private)
nearest_palette_slot :: proc(c: RGB, mode: config.Color_Mode, dither: OKLab = {}) -> int {
	if mode == .Color_16 {
		target := rgb_to_cie_lab(c)
		slot, _ := palette_nearest_slot_cie(target, mode)
		return slot
	}
	target := rgb_to_oklab(c)
	target.l += dither.l
	target.a += dither.a
	target.b += dither.b
	chromatic := lab_chroma(target) > CHROMA_PENALTY_THRESHOLD
	slot, _ := palette_nearest_slot_lab(target, chromatic, mode)
	return slot
}

@(private)
rgb_to_gray256 :: proc(c: RGB, dither: OKLab = {}) -> u8 {
	return u8(palette_allowed_index(.Color_256, nearest_palette_slot(c, .Color_256, dither)))
}

@(private)
rgb_to_256 :: proc(c: RGB, dither: OKLab = {}) -> u8 {
	return u8(palette_allowed_index(.Color_256, nearest_palette_slot(c, .Color_256, dither)))
}

@(private)
rgb_to_16 :: proc(c: RGB, dither: OKLab = {}) -> u8 {
	return u8(palette_allowed_index(.Color_16, nearest_palette_slot(c, .Color_16, dither)))
}

@(private)
truecolor_value :: proc(c: RGB, dither: OKLab = {}) -> RGB {
	if config.active_grayscale {
		v := rgb_luminance(c)
		if dither.l != 0 {
			offset := int(dither.l * 255.0)
			if dither.l > 0 {
				offset += 1
			}
			v += offset
		}
		clamped := clamp(v, 0, 255)
		return RGB{u8(clamped), u8(clamped), u8(clamped)}
	}
	return c
}

@(private)
palette_nearest_to_color :: proc(
	c: RGB,
	mode: config.Color_Mode,
	exclude_index: int = -1,
	dither: OKLab = {},
) -> (index: u8, distance: int) {
	if mode == .Color_16 {
		target := rgb_to_cie_lab(c)
		slot, dist := palette_nearest_slot_cie(target, mode, exclude_index)
		return u8(palette_allowed_index(mode, slot)), dist
	}
	target := rgb_to_oklab(c)
	target.l += dither.l
	target.a += dither.a
	target.b += dither.b
	chromatic := lab_chroma(target) > CHROMA_PENALTY_THRESHOLD
	slot, dist := palette_nearest_slot_lab(target, chromatic, mode, exclude_index)
	return u8(palette_allowed_index(mode, slot)), dist
}

// Snaps an ideal foreground/background color directly to the active palette.
palette_snap_color :: proc(
	c: RGB,
	mode: config.Color_Mode,
	dither: OKLab = {},
) -> (index: u8, distance: int) {
	return palette_nearest_to_color(c, mode, -1, dither)
}

// Quantizes a cell's two clusters to the active palette using the actual pixels
// assigned to each side of the mask, measured in OKLab with optional Bayer
// dithering. If both clusters land on the same palette entry, they stay
// collapsed so a uniform area is not polluted with a forced secondary color.
quantize_cell_palette :: proc(
	cell: []Cell_Color,
	count: int,
	mask: u16,
	mode: config.Color_Mode,
	dither: OKLab = {},
) -> (fg_index, bg_index: u8) {
	if count <= 0 {
		return
	}
	all_mask := u16((1 << uint(count)) - 1)
	n := palette_allowed_count(mode)

	if mask == 0 || mask == all_mask {
		best_index := 0
		best_cost := 1 << 60
		for slot in 0 ..< n {
			idx := palette_allowed_index(mode, slot)
			cost := 0
			for p in 0 ..< count {
				cost += palette_cell_distance(cell[p], dither, idx, mode)
			}
			if cost < best_cost {
				best_cost = cost
				best_index = idx
			}
		}
		u := u8(best_index)
		return u, u
	}

	fg_best_cost := 1 << 60
	bg_best_cost := 1 << 60
	for slot in 0 ..< n {
		idx := palette_allowed_index(mode, slot)
		fg_cost := 0
		bg_cost := 0
		for p in 0 ..< count {
			d := palette_cell_distance(cell[p], dither, idx, mode)
			if (mask & (u16(1) << uint(p))) != 0 {
				fg_cost += d
			} else {
				bg_cost += d
			}
		}
		if fg_cost < fg_best_cost {
			fg_best_cost = fg_cost
			fg_index = u8(idx)
		}
		if bg_cost < bg_best_cost {
			bg_best_cost = bg_cost
			bg_index = u8(idx)
		}
	}
	return fg_index, bg_index
}

@(private)
palette_reconstruction_error :: proc(
	cell: []Cell_Color,
	count: int,
	mask: u16,
	fg_index, bg_index: u8,
	mode: config.Color_Mode,
) -> int {
	total := 0
	for i in 0 ..< count {
		idx := bg_index
		if (mask & (u16(1) << uint(i))) != 0 {
			idx = fg_index
		}
		total += palette_cell_distance(cell[i], {}, int(idx), mode)
	}
	return total
}

@(private)
palette_candidate_add :: proc(candidates: []u8, count: ^int, index: u8) {
	for i in 0 ..< count^ {
		if candidates[i] == index {
			return
		}
	}
	if count^ >= len(candidates) {
		return
	}
	candidates[count^] = index
	count^ += 1
}

@(private)
palette_add_nearest_k :: proc(
	candidates: []u8,
	count: ^int,
	mode: config.Color_Mode,
	p: Cell_Color,
	dither: OKLab,
	k: int,
) {
	if k <= 0 {
		return
	}
	best_slots: [4]int
	best_dists: [4]int
	for i in 0 ..< k {
		best_slots[i] = -1
		best_dists[i] = 1 << 60
	}

	target := OKLab{
		l = p.lab.l + dither.l,
		a = p.lab.a + dither.a,
		b = p.lab.b + dither.b,
	}
	n := palette_allowed_count(mode)
	for slot in 0 ..< n {
		idx := palette_allowed_index(mode, slot)
		d: int
		if mode == .Color_16 {
			d = palette_entry_distance_cie(p.cie, idx)
		} else {
			d = palette_entry_distance(target, p.chromatic, idx)
		}
		pos := k
		for i in 0 ..< k {
			if d < best_dists[i] {
				pos = i
				break
			}
		}
		if pos < k {
			for i := k - 1; i > pos; i -= 1 {
				best_dists[i] = best_dists[i - 1]
				best_slots[i] = best_slots[i - 1]
			}
			best_dists[pos] = d
			best_slots[pos] = slot
		}
	}

	for i in 0 ..< k {
		if best_slots[i] >= 0 {
			index := u8(palette_allowed_index(mode, best_slots[i]))
			palette_candidate_add(candidates, count, index)
		}
	}
}

// Chooses the best pair of actual terminal palette entries and glyph mask for a
// cell. This avoids collapsing both cluster colors to the same palette entry
// and lets low-color output naturally dither between two nearby palette colors.
palette_choose_cell :: proc(
	cell: []Cell_Color,
	count: int,
	mode: config.Color_Mode,
	dither: OKLab = {},
) -> (fg_index, bg_index: u8, mask: u16) {
	if count <= 0 {
		return
	}
	if count > 16 {
		sum: [3]f32
		for i in 0 ..< count {
			sum[0] += cell[i].lin[0]
			sum[1] += cell[i].lin[1]
			sum[2] += cell[i].lin[2]
		}
		avg, _ := cell_color_from_linear_sum(sum, count)
		index := rgb_to_16(avg, dither)
		if mode == .Color_256 {
			index = rgb_to_256(avg, dither)
		}
		return index, index, 0
	}

	candidates: [32]u8
	candidate_count := 0

	if mode == .Color_16 || config.active_grayscale {
		n := palette_allowed_count(mode)
		for slot in 0 ..< n {
			index := u8(palette_allowed_index(mode, slot))
			palette_candidate_add(candidates[:], &candidate_count, index)
		}
	} else {
		for i in 0 ..< count {
			palette_add_nearest_k(candidates[:], &candidate_count, mode, cell[i], dither, 2)
		}
	}

	if candidate_count == 0 {
		return
	}

	dists: [32][16]int
	for ci in 0 ..< candidate_count {
		idx := int(candidates[ci])
		for p in 0 ..< count {
			dists[ci][p] = palette_cell_distance(cell[p], dither, idx, mode)
		}
	}

	all_mask := u16((1 << uint(count)) - 1)
	best_cost := 1 << 60
	best_mask: u16
	have_best := false

	for i in 0 ..< candidate_count {
		for j in i ..< candidate_count {
			cost := 0
			m: u16
			if i == j {
				for p in 0 ..< count {
					cost += dists[i][p]
				}
			} else {
				for p in 0 ..< count {
					di := dists[i][p]
					dj := dists[j][p]
					if di <= dj {
						m |= u16(1) << uint(p)
						cost += di
					} else {
						cost += dj
					}
				}
			}

			better := cost < best_cost
			if !better && cost == best_cost && i == j && best_mask != 0 {
				better = true
			}
			if better {
				best_cost = cost
				best_mask = m
				fg_index = candidates[i]
				bg_index = candidates[j]
				have_best = true
			}
		}
	}

	if !have_best {
		return
	}
	mask = best_mask
	if mask == 0 {
		fg_index = bg_index
	} else if mask == all_mask {
		bg_index = fg_index
	}
	return
}

// Builds a 16-colour grayscale cell by dithering between adjacent neutral ANSI
// entries at subpixel resolution. This turns the four ANSI grays into a full
// luminance ramp without alternating whole character cells.
palette_16_gray_dither_cell :: proc(
	cell: []Cell_Color,
	count: int,
	mask: ^u16,
	fg_index, bg_index: ^u8,
	cell_w, cell_h, pixel_x, pixel_y: int,
) {
	if config.active_color_mode != .Color_16 || !config.active_grayscale || count <= 0 {
		return
	}
	all_mask := u16((1 << uint(count)) - 1)
	if fg_index^ != bg_index^ && mask^ != 0 && mask^ != all_mask {
		return
	}

	sum_y := f32(0)
	for i in 0 ..< count {
		p := cell[i]
		sum_y += 0.2126 * p.lin[0] + 0.7152 * p.lin[1] + 0.0722 * p.lin[2]
	}
	target_y := sum_y / f32(count)

	entries := [4]u8{0, 8, 7, 15}
	values: [4]f32
	for i in 0 ..< 4 {
		c := palette_entry(.Color_16, int(entries[i]))
		values[i] = rgb_to_linear(c)[0]
	}

	if target_y <= values[0] {
		fg_index^ = entries[0]
		bg_index^ = entries[0]
		mask^ = 0
		return
	}
	if target_y >= values[3] {
		fg_index^ = entries[3]
		bg_index^ = entries[3]
		mask^ = all_mask
		return
	}

	lo := 0
	for i in 0 ..< 3 {
		if target_y >= values[i] && target_y < values[i + 1] {
			lo = i
			break
		}
	}
	t := (target_y - values[lo]) / (values[lo + 1] - values[lo])

	dither_mask: u16
	for i in 0 ..< count {
		dx := i % cell_w
		dy := i / cell_w
		sx := pixel_x + dx
		sy := pixel_y + dy
		threshold := (f32(BAYER_4X4[sy & 3][sx & 3]) + 0.5) / 16.0
		if t > threshold {
			dither_mask |= u16(1) << uint(i)
		}
	}

	fg_index^ = entries[lo + 1]
	bg_index^ = entries[lo]
	mask^ = dither_mask
}
