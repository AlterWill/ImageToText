package render

import "core:fmt"
import "core:strings"
import "../config"

// Stateful ANSI/SGR output helpers for terminal rendering.

RESET :: "\x1b[0m"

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
