package render

import "core:fmt"
import "core:strings"
import "../config"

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

// Tracks the currently emitted SGR fg/bg state so repeated colours do not
// produce another escape sequence or a reset after every cell.
Style_State :: struct {
	mode:     config.Color_Mode,
	has_fg:   bool,
	has_bg:   bool,
	fg_index: u8,
	bg_index: u8,
	fg_rgb:   RGB,
	bg_rgb:   RGB,
}

style_init :: proc(state: ^Style_State) {
	state^ = Style_State{mode = config.active_color_mode}
}

@(private)
style_emit_fg_index :: proc(b: ^strings.Builder, state: ^Style_State, index: u8) {
	if state.has_fg && state.fg_index == index {
		return
	}
	switch state.mode {
	case .Color_256:
		fmt.sbprintf(b, "\x1b[38;5;%dm", int(index))
	case .Color_16:
		fmt.sbprintf(b, "\x1b[%dm", color16_fg_code(Color_16(index)))
	case .True_Color:
		return
	}
	state.has_fg = true
	state.fg_index = index
}

@(private)
style_emit_bg_index :: proc(b: ^strings.Builder, state: ^Style_State, index: u8) {
	if state.has_bg && state.bg_index == index {
		return
	}
	switch state.mode {
	case .Color_256:
		fmt.sbprintf(b, "\x1b[48;5;%dm", int(index))
	case .Color_16:
		fmt.sbprintf(b, "\x1b[%dm", color16_bg_code(Color_16(index)))
	case .True_Color:
		return
	}
	state.has_bg = true
	state.bg_index = index
}

style_set_fg_index :: proc(b: ^strings.Builder, state: ^Style_State, index: u8) {
	style_emit_fg_index(b, state, index)
}

style_set_bg_index :: proc(b: ^strings.Builder, state: ^Style_State, index: u8) {
	style_emit_bg_index(b, state, index)
}

style_set_fg_color :: proc(b: ^strings.Builder, state: ^Style_State, c: RGB, dither: OKLab = {}) {
	switch state.mode {
	case .True_Color:
		tc := truecolor_value(c, dither)
		if state.has_fg && state.fg_rgb == tc {
			return
		}
		fmt.sbprintf(b, "\x1b[38;2;%d;%d;%dm", tc.r, tc.g, tc.b)
		state.has_fg = true
		state.fg_rgb = tc
	case .Color_256:
		style_emit_fg_index(b, state, rgb_to_256(c, dither))
	case .Color_16:
		style_emit_fg_index(b, state, rgb_to_16(c, dither))
	}
}

style_set_bg_color :: proc(b: ^strings.Builder, state: ^Style_State, c: RGB, dither: OKLab = {}) {
	switch state.mode {
	case .True_Color:
		tc := truecolor_value(c, dither)
		if state.has_bg && state.bg_rgb == tc {
			return
		}
		fmt.sbprintf(b, "\x1b[48;2;%d;%d;%dm", tc.r, tc.g, tc.b)
		state.has_bg = true
		state.bg_rgb = tc
	case .Color_256:
		style_emit_bg_index(b, state, rgb_to_256(c, dither))
	case .Color_16:
		style_emit_bg_index(b, state, rgb_to_16(c, dither))
	}
}

style_reset :: proc(b: ^strings.Builder, state: ^Style_State) {
	if !state.has_fg && !state.has_bg {
		return
	}
	write_reset(b)
	state.has_fg = false
	state.has_bg = false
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

write_fg_index :: proc(b: ^strings.Builder, mode: config.Color_Mode, index: u8) {
	switch mode {
	case .Color_256:
		fmt.sbprintf(b, "\x1b[38;5;%dm", int(index))
	case .Color_16:
		fmt.sbprintf(b, "\x1b[%dm", color16_fg_code(Color_16(index)))
	case .True_Color:
	}
}

write_bg_index :: proc(b: ^strings.Builder, mode: config.Color_Mode, index: u8) {
	switch mode {
	case .Color_256:
		fmt.sbprintf(b, "\x1b[48;5;%dm", int(index))
	case .Color_16:
		fmt.sbprintf(b, "\x1b[%dm", color16_bg_code(Color_16(index)))
	case .True_Color:
	}
}

write_fg_color :: proc(b: ^strings.Builder, c: RGB, dither: OKLab = {}) {
	switch config.active_color_mode {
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
	switch config.active_color_mode {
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
	switch config.active_color_mode {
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
