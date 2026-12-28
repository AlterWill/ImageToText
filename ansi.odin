package main

import "core:fmt"
import "core:strings"

// ANSI escape sequences for terminal rendering.
//
// The functions in this file return strings. For a complete image, avoid
// concatenating one returned string per pixel: build the output with
// strings.Builder and convert it to a string once at the end.

// -----------------------------------------------------------------------------
// Basic terminal control
// -----------------------------------------------------------------------------

ESC :: "\x1b"
CSI :: "\x1b["

RESET :: "\x1b[0m"
RESET_FG :: "\x1b[39m"
RESET_BG :: "\x1b[49m"

CURSOR_HIDE :: "\x1b[?25l"
CURSOR_SHOW :: "\x1b[?25h"

ALT_SCREEN_ENTER :: "\x1b[?1049h"
ALT_SCREEN_EXIT :: "\x1b[?1049l"

CLEAR_SCREEN :: "\x1b[2J"
CLEAR_SCREEN_HOME :: "\x1b[2J\x1b[H"
CLEAR_LINE :: "\x1b[2K"
CURSOR_HOME :: "\x1b[H"

// RGB is used by the true-colour (24-bit) SGR functions.
RGB :: struct {
	r, g, b: u8,
}

// Active terminal color configuration. Set from CLI options in main.
active_color_mode: Color_Mode = .True_Color
active_grayscale := false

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
palette_is_neutral: [256]bool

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
		palette_is_neutral[i] = c.r == c.g && c.g == c.b
	}
}

@(private)
rgb_luminance :: proc(c: RGB) -> int {
	return (int(c.r) * 77 + int(c.g) * 150 + int(c.b) * 29) >> 8
}

@(private)
palette_entry :: proc(mode: Color_Mode, index: int) -> RGB {
	if mode == .Color_16 {
		return color16_palette[index]
	}
	return color256_palette[index]
}

// Perceptual color distance in OKLab, expressed as an integer cost.
palette_color_distance :: proc(a, b: RGB) -> int {
	return lab_dist2_int(rgb_to_oklab(a), rgb_to_oklab(b))
}

@(private)
palette_entry_distance :: proc(target: OKLab, chromatic: bool, index: int) -> int {
	d := lab_dist2_int(target, palette_oklab[index])
	if chromatic && !active_grayscale && palette_is_neutral[index] {
		d = int(f32(d) * CHROMA_PENALTY)
	}
	return d
}

@(private)
palette_cell_distance :: proc(p: Cell_Color, dither: OKLab, index: int) -> int {
	target := OKLab{
		l = p.lab.l + dither.l,
		a = p.lab.a + dither.a,
		b = p.lab.b + dither.b,
	}
	return palette_entry_distance(target, p.chromatic, index)
}

@(private)
palette_nearest_slot_lab :: proc(
	target: OKLab,
	chromatic: bool,
	mode: Color_Mode,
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
palette_allowed_count :: proc(mode: Color_Mode) -> int {
	if active_grayscale {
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
palette_allowed_index :: proc(mode: Color_Mode, slot: int) -> int {
	if active_grayscale {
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
nearest_palette_slot :: proc(c: RGB, mode: Color_Mode, dither: OKLab = {}) -> int {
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
	if active_grayscale {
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
	mode: Color_Mode,
	exclude_index: int = -1,
	dither: OKLab = {},
) -> (index: u8, distance: int) {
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
	mode: Color_Mode,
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
	mode: Color_Mode,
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
				cost += palette_cell_distance(cell[p], dither, idx)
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
			d := palette_cell_distance(cell[p], dither, idx)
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
) -> int {
	fg_lab := palette_oklab[int(fg_index)]
	bg_lab := palette_oklab[int(bg_index)]
	total := 0
	for i in 0 ..< count {
		c := bg_lab
		if (mask & (u16(1) << uint(i))) != 0 {
			c = fg_lab
		}
		total += lab_dist2_int(cell[i].lab, c)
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
	mode: Color_Mode,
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
		d := palette_entry_distance(target, p.chromatic, idx)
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
	mode: Color_Mode,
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

	if mode == .Color_16 || active_grayscale {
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
			dists[ci][p] = palette_cell_distance(cell[p], dither, idx)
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

// -----------------------------------------------------------------------------
// String-returning escape sequence functions
// -----------------------------------------------------------------------------

reset :: proc() -> string {
	return RESET
}

hide_cursor :: proc() -> string {
	return CURSOR_HIDE
}

show_cursor :: proc() -> string {
	return CURSOR_SHOW
}

enter_alt_screen :: proc() -> string {
	return ALT_SCREEN_ENTER
}

exit_alt_screen :: proc() -> string {
	return ALT_SCREEN_EXIT
}

clear_screen :: proc() -> string {
	return CLEAR_SCREEN_HOME
}

clear_line :: proc() -> string {
	return CLEAR_LINE
}

cursor_home :: proc() -> string {
	return CURSOR_HOME
}

cursor_to :: proc(row, col: int, allocator := context.temp_allocator) -> string {
	// ANSI cursor coordinates are 1-based. Clamp to a valid minimum.
	r := max(1, row)
	c := max(1, col)
	return fmt.aprintf("\x1b[%d;%dH", r, c, allocator = allocator)
}

// -----------------------------------------------------------------------------
// True-colour (24-bit) foreground and background
// -----------------------------------------------------------------------------

fg_rgb :: proc(c: RGB, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("\x1b[38;2;%d;%d;%dm", c.r, c.g, c.b, allocator = allocator)
}

bg_rgb :: proc(c: RGB, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("\x1b[48;2;%d;%d;%dm", c.r, c.g, c.b, allocator = allocator)
}

fg_bg_rgb :: proc(fg, bg: RGB, allocator := context.temp_allocator) -> string {
	return fmt.aprintf(
		"\x1b[38;2;%d;%d;%d;48;2;%d;%d;%dm",
		fg.r,
		fg.g,
		fg.b,
		bg.r,
		bg.g,
		bg.b,
		allocator = allocator,
	)
}

// -----------------------------------------------------------------------------
// 256-colour foreground and background
// -----------------------------------------------------------------------------

fg_256 :: proc(index: u8, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("\x1b[38;5;%dm", index, allocator = allocator)
}

bg_256 :: proc(index: u8, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("\x1b[48;5;%dm", index, allocator = allocator)
}

fg_bg_256 :: proc(fg, bg: u8, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("\x1b[38;5;%d;48;5;%dm", fg, bg, allocator = allocator)
}

// -----------------------------------------------------------------------------
// 16-colour foreground and background
// -----------------------------------------------------------------------------

Color_16 :: enum u8 {
	Black          = 0,
	Red            = 1,
	Green          = 2,
	Yellow         = 3,
	Blue           = 4,
	Magenta        = 5,
	Cyan           = 6,
	White          = 7,
	Bright_Black   = 8,
	Bright_Red     = 9,
	Bright_Green   = 10,
	Bright_Yellow  = 11,
	Bright_Blue    = 12,
	Bright_Magenta = 13,
	Bright_Cyan    = 14,
	Bright_White   = 15,
}

@(private)
color16_fg_code :: proc(c: Color_16) -> int {
	v := int(c)
	return v < 8 ? 30 + v : 90 + v - 8
}

@(private)
color16_bg_code :: proc(c: Color_16) -> int {
	v := int(c)
	return v < 8 ? 40 + v : 100 + v - 8
}

fg_16 :: proc(c: Color_16, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("\x1b[%dm", color16_fg_code(c), allocator = allocator)
}

bg_16 :: proc(c: Color_16, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("\x1b[%dm", color16_bg_code(c), allocator = allocator)
}

fg_bg_16 :: proc(fg, bg: Color_16, allocator := context.temp_allocator) -> string {
	return fmt.aprintf(
		"\x1b[%d;%dm",
		color16_fg_code(fg),
		color16_bg_code(bg),
		allocator = allocator,
	)
}

// -----------------------------------------------------------------------------
// Builder writers
//
// These are useful in hot loops. They append directly to an existing builder,
// avoiding a temporary string allocation for every pixel.
// -----------------------------------------------------------------------------

write_reset :: proc(b: ^strings.Builder) {
	strings.write_string(b, RESET)
}

write_fg_rgb :: proc(b: ^strings.Builder, c: RGB) {
	fmt.sbprintf(b, "\x1b[38;2;%d;%d;%dm", c.r, c.g, c.b)
}

write_bg_rgb :: proc(b: ^strings.Builder, c: RGB) {
	fmt.sbprintf(b, "\x1b[48;2;%d;%d;%dm", c.r, c.g, c.b)
}

write_fg_bg_rgb :: proc(b: ^strings.Builder, fg, bg: RGB) {
	fmt.sbprintf(b, "\x1b[38;2;%d;%d;%d;48;2;%d;%d;%dm", fg.r, fg.g, fg.b, bg.r, bg.g, bg.b)
}

write_fg_index :: proc(b: ^strings.Builder, mode: Color_Mode, index: u8) {
	switch mode {
	case .Color_256:
		fmt.sbprintf(b, "\x1b[38;5;%dm", int(index))
	case .Color_16:
		fmt.sbprintf(b, "\x1b[%dm", color16_fg_code(Color_16(index)))
	case .True_Color:
	}
}

write_bg_index :: proc(b: ^strings.Builder, mode: Color_Mode, index: u8) {
	switch mode {
	case .Color_256:
		fmt.sbprintf(b, "\x1b[48;5;%dm", int(index))
	case .Color_16:
		fmt.sbprintf(b, "\x1b[%dm", color16_bg_code(Color_16(index)))
	case .True_Color:
	}
}

write_fg_color :: proc(b: ^strings.Builder, c: RGB, dither: OKLab = {}) {
	switch active_color_mode {
	case .True_Color:
		t := truecolor_value(c, dither)
		fmt.sbprintf(b, "\x1b[38;2;%d;%d;%dm", t.r, t.g, t.b)
	case .Color_256:
		fmt.sbprintf(b, "\x1b[38;5;%dm", int(rgb_to_256(c, dither)))
	case .Color_16:
		idx := Color_16(rgb_to_16(c, dither))
		fmt.sbprintf(b, "\x1b[%dm", color16_fg_code(idx))
	}
}

write_bg_color :: proc(b: ^strings.Builder, c: RGB, dither: OKLab = {}) {
	switch active_color_mode {
	case .True_Color:
		t := truecolor_value(c, dither)
		fmt.sbprintf(b, "\x1b[48;2;%d;%d;%dm", t.r, t.g, t.b)
	case .Color_256:
		fmt.sbprintf(b, "\x1b[48;5;%dm", int(rgb_to_256(c, dither)))
	case .Color_16:
		idx := Color_16(rgb_to_16(c, dither))
		fmt.sbprintf(b, "\x1b[%dm", color16_bg_code(idx))
	}
}

write_fg_bg_color :: proc(b: ^strings.Builder, fg, bg: RGB, dither: OKLab = {}) {
	switch active_color_mode {
	case .True_Color:
		tf := truecolor_value(fg, dither)
		tb := truecolor_value(bg, dither)
		fmt.sbprintf(
			b,
			"\x1b[38;2;%d;%d;%d;48;2;%d;%d;%dm",
			tf.r,
			tf.g,
			tf.b,
			tb.r,
			tb.g,
			tb.b,
		)
	case .Color_256:
		fmt.sbprintf(
			b,
			"\x1b[38;5;%d;48;5;%dm",
			int(rgb_to_256(fg, dither)),
			int(rgb_to_256(bg, dither)),
		)
	case .Color_16:
		fi := Color_16(rgb_to_16(fg, dither))
		bi := Color_16(rgb_to_16(bg, dither))
		fmt.sbprintf(b, "\x1b[%d;%dm", color16_fg_code(fi), color16_bg_code(bi))
	}
}

write_cursor_to :: proc(b: ^strings.Builder, row, col: int) {
	r := max(1, row)
	c := max(1, col)
	fmt.sbprintf(b, "\x1b[%d;%dH", r, c)
}

// Draw two vertically adjacent image pixels in one terminal cell.
//
// The upper pixel is the foreground colour and the lower pixel is the
// background colour. U+2580 is the upper-half block character: ▀
write_half_block_rgb :: proc(b: ^strings.Builder, top, bottom: RGB) {
	fmt.sbprintf(
		b,
		"\x1b[38;2;%d;%d;%d;48;2;%d;%d;%dm▀",
		top.r,
		top.g,
		top.b,
		bottom.r,
		bottom.g,
		bottom.b,
	)
}

// Append a newline and reset colours so the next row does not inherit state.
write_newline_reset :: proc(b: ^strings.Builder) {
	strings.write_string(b, RESET)
	strings.write_string(b, "\n")
}
