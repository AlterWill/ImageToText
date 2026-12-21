package main

import "core:fmt"
import "core:strings"

// Common ANSI / VT100 escape sequence constants
ESC :: "\x1b"
CSI :: "\x1b["

RESET              :: "\x1b[0m"
CURSOR_HIDE        :: "\x1b[?25l"
CURSOR_SHOW        :: "\x1b[?25h"
CURSOR_HOME        :: "\x1b[H"
CURSOR_SAVE        :: "\x1b[s"
CURSOR_RESTORE     :: "\x1b[u"
CURSOR_SAVE_DEC    :: "\x1b7"
CURSOR_RESTORE_DEC :: "\x1b8"

ALT_SCREEN_ENTER :: "\x1b[?1049h"
ALT_SCREEN_EXIT  :: "\x1b[?1049l"

CLEAR_SCREEN          :: "\x1b[2J"
CLEAR_SCREEN_FROM_CUR :: "\x1b[0J"
CLEAR_SCREEN_TO_CUR   :: "\x1b[1J"
CLEAR_SCROLLBACK      :: "\x1b[3J"
CLEAR_SCREEN_HOME     :: "\x1b[2J\x1b[H"

CLEAR_LINE          :: "\x1b[2K"
CLEAR_LINE_FROM_CUR :: "\x1b[0K"
CLEAR_LINE_TO_CUR   :: "\x1b[1K"

STYLE_BOLD      :: "\x1b[1m"
STYLE_DIM       :: "\x1b[2m"
STYLE_ITALIC    :: "\x1b[3m"
STYLE_UNDERLINE :: "\x1b[4m"
STYLE_BLINK     :: "\x1b[5m"
STYLE_REVERSE   :: "\x1b[7m"
STYLE_HIDDEN    :: "\x1b[8m"
STYLE_STRIKE    :: "\x1b[9m"

RESET_FG :: "\x1b[39m"
RESET_BG :: "\x1b[49m"

LINE_WRAP_ENABLE       :: "\x1b[?7h"
LINE_WRAP_DISABLE      :: "\x1b[?7l"
CURSOR_POSITION_REPORT :: "\x1b[6n"

Color_RGB :: struct {
	r, g, b: u8,
}

// Standard 16 ANSI colors (foreground code = 30-37, 90-97; background = fg + 10)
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
color16_fg_code :: proc(c: Color_16) -> u8 {
	v := u8(c)
	return v < 8 ? 30 + v : 90 + (v - 8)
}

@(private)
color16_bg_code :: proc(c: Color_16) -> u8 {
	v := u8(c)
	return v < 8 ? 40 + v : 100 + (v - 8)
}

// -----------------------------------------------------------------------------
// strings.Builder writers (append to a buffer and print once at the end)
// -----------------------------------------------------------------------------

write_hide_cursor :: proc(b: ^strings.Builder) {
	strings.write_string(b, CURSOR_HIDE)
}

write_show_cursor :: proc(b: ^strings.Builder) {
	strings.write_string(b, CURSOR_SHOW)
}

write_enter_alt_screen :: proc(b: ^strings.Builder) {
	strings.write_string(b, ALT_SCREEN_ENTER)
}

write_exit_alt_screen :: proc(b: ^strings.Builder) {
	strings.write_string(b, ALT_SCREEN_EXIT)
}

write_reset :: proc(b: ^strings.Builder) {
	strings.write_string(b, RESET)
}

write_save_cursor :: proc(b: ^strings.Builder) {
	strings.write_string(b, CURSOR_SAVE)
}

write_restore_cursor :: proc(b: ^strings.Builder) {
	strings.write_string(b, CURSOR_RESTORE)
}

write_clear_screen :: proc(b: ^strings.Builder) {
	strings.write_string(b, CLEAR_SCREEN)
}

write_clear_screen_and_home :: proc(b: ^strings.Builder) {
	strings.write_string(b, CLEAR_SCREEN_HOME)
}

write_clear_scrollback :: proc(b: ^strings.Builder) {
	strings.write_string(b, CLEAR_SCROLLBACK)
}

write_clear_line :: proc(b: ^strings.Builder) {
	strings.write_string(b, CLEAR_LINE)
}

write_clear_to_end_of_line :: proc(b: ^strings.Builder) {
	strings.write_string(b, CLEAR_LINE_FROM_CUR)
}

write_clear_to_start_of_line :: proc(b: ^strings.Builder) {
	strings.write_string(b, CLEAR_LINE_TO_CUR)
}

write_cursor_home :: proc(b: ^strings.Builder) {
	strings.write_string(b, CURSOR_HOME)
}

write_move_cursor_to :: proc(b: ^strings.Builder, row, col: int) {
	fmt.sbprintf(b, "\x1b[%d;%dH", row, col)
}

write_move_cursor_up :: proc(b: ^strings.Builder, h: int) {
	if h > 0 {
		fmt.sbprintf(b, "\x1b[%dA", h)
	}
}

write_move_cursor_down :: proc(b: ^strings.Builder, h: int) {
	if h > 0 {
		fmt.sbprintf(b, "\x1b[%dB", h)
	}
}

write_move_cursor_right :: proc(b: ^strings.Builder, l: int) {
	if l > 0 {
		fmt.sbprintf(b, "\x1b[%dC", l)
	}
}

write_move_cursor_left :: proc(b: ^strings.Builder, l: int) {
	if l > 0 {
		fmt.sbprintf(b, "\x1b[%dD", l)
	}
}

write_move_cursor_next_line :: proc(b: ^strings.Builder, n: int) {
	if n > 0 {
		fmt.sbprintf(b, "\x1b[%dE", n)
	}
}

write_move_cursor_prev_line :: proc(b: ^strings.Builder, n: int) {
	if n > 0 {
		fmt.sbprintf(b, "\x1b[%dF", n)
	}
}

write_move_cursor_column :: proc(b: ^strings.Builder, col: int) {
	fmt.sbprintf(b, "\x1b[%dG", col)
}

write_fg_rgb :: proc(b: ^strings.Builder, c: Color_RGB) {
	fmt.sbprintf(b, "\x1b[38;2;%d;%d;%dm", c.r, c.g, c.b)
}

write_bg_rgb :: proc(b: ^strings.Builder, c: Color_RGB) {
	fmt.sbprintf(b, "\x1b[48;2;%d;%d;%dm", c.r, c.g, c.b)
}

write_fg_bg_rgb :: proc(b: ^strings.Builder, fg, bg: Color_RGB) {
	fmt.sbprintf(b, "\x1b[38;2;%d;%d;%d;48;2;%d;%d;%dm", fg.r, fg.g, fg.b, bg.r, bg.g, bg.b)
}

write_fg_256 :: proc(b: ^strings.Builder, index: u8) {
	fmt.sbprintf(b, "\x1b[38;5;%dm", index)
}

write_bg_256 :: proc(b: ^strings.Builder, index: u8) {
	fmt.sbprintf(b, "\x1b[48;5;%dm", index)
}

write_fg_bg_256 :: proc(b: ^strings.Builder, fg, bg: u8) {
	fmt.sbprintf(b, "\x1b[38;5;%d;48;5;%dm", fg, bg)
}

write_fg_16 :: proc(b: ^strings.Builder, c: Color_16) {
	fmt.sbprintf(b, "\x1b[%dm", color16_fg_code(c))
}

write_bg_16 :: proc(b: ^strings.Builder, c: Color_16) {
	fmt.sbprintf(b, "\x1b[%dm", color16_bg_code(c))
}

write_fg_bg_16 :: proc(b: ^strings.Builder, fg, bg: Color_16) {
	fmt.sbprintf(b, "\x1b[%d;%dm", color16_fg_code(fg), color16_bg_code(bg))
}

write_char_fg_rgb :: proc(b: ^strings.Builder, ch: rune, fg: Color_RGB) {
	fmt.sbprintf(b, "\x1b[38;2;%d;%d;%dm%r", fg.r, fg.g, fg.b, ch)
}

write_char_bg_rgb :: proc(b: ^strings.Builder, ch: rune, bg: Color_RGB) {
	fmt.sbprintf(b, "\x1b[48;2;%d;%d;%dm%r", bg.r, bg.g, bg.b, ch)
}

write_char_fg_bg_rgb :: proc(b: ^strings.Builder, ch: rune, fg, bg: Color_RGB) {
	fmt.sbprintf(b, "\x1b[38;2;%d;%d;%d;48;2;%d;%d;%dm%r", fg.r, fg.g, fg.b, bg.r, bg.g, bg.b, ch)
}

write_char_fg_256 :: proc(b: ^strings.Builder, ch: rune, fg: u8) {
	fmt.sbprintf(b, "\x1b[38;5;%dm%r", fg, ch)
}

write_char_bg_256 :: proc(b: ^strings.Builder, ch: rune, bg: u8) {
	fmt.sbprintf(b, "\x1b[48;5;%dm%r", bg, ch)
}

write_char_fg_bg_256 :: proc(b: ^strings.Builder, ch: rune, fg, bg: u8) {
	fmt.sbprintf(b, "\x1b[38;5;%d;48;5;%dm%r", fg, bg, ch)
}

write_char_fg_16 :: proc(b: ^strings.Builder, ch: rune, fg: Color_16) {
	fmt.sbprintf(b, "\x1b[%dm%r", color16_fg_code(fg), ch)
}

write_char_bg_16 :: proc(b: ^strings.Builder, ch: rune, bg: Color_16) {
	fmt.sbprintf(b, "\x1b[%dm%r", color16_bg_code(bg), ch)
}

write_char_fg_bg_16 :: proc(b: ^strings.Builder, ch: rune, fg, bg: Color_16) {
	fmt.sbprintf(b, "\x1b[%d;%dm%r", color16_fg_code(fg), color16_bg_code(bg), ch)
}

write_window_title :: proc(b: ^strings.Builder, title: string) {
	fmt.sbprintf(b, "\x1b]0;%s\x07", title)
}

write_request_cursor_position :: proc(b: ^strings.Builder) {
	strings.write_string(b, CURSOR_POSITION_REPORT)
}

write_enable_line_wrap :: proc(b: ^strings.Builder) {
	strings.write_string(b, LINE_WRAP_ENABLE)
}

write_disable_line_wrap :: proc(b: ^strings.Builder) {
	strings.write_string(b, LINE_WRAP_DISABLE)
}

// -----------------------------------------------------------------------------
// String-returning helpers (use temp_allocator by default)
// -----------------------------------------------------------------------------

seq_move_cursor_to :: proc(row, col: int, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("\x1b[%d;%dH", row, col, allocator = allocator)
}

seq_move_cursor_up :: proc(h: int, allocator := context.temp_allocator) -> string {
	if h <= 0 do return ""
	return fmt.aprintf("\x1b[%dA", h, allocator = allocator)
}

seq_move_cursor_down :: proc(h: int, allocator := context.temp_allocator) -> string {
	if h <= 0 do return ""
	return fmt.aprintf("\x1b[%dB", h, allocator = allocator)
}

seq_move_cursor_right :: proc(l: int, allocator := context.temp_allocator) -> string {
	if l <= 0 do return ""
	return fmt.aprintf("\x1b[%dC", l, allocator = allocator)
}

seq_move_cursor_left :: proc(l: int, allocator := context.temp_allocator) -> string {
	if l <= 0 do return ""
	return fmt.aprintf("\x1b[%dD", l, allocator = allocator)
}

seq_move_cursor_next_line :: proc(n: int, allocator := context.temp_allocator) -> string {
	if n <= 0 do return ""
	return fmt.aprintf("\x1b[%dE", n, allocator = allocator)
}

seq_move_cursor_prev_line :: proc(n: int, allocator := context.temp_allocator) -> string {
	if n <= 0 do return ""
	return fmt.aprintf("\x1b[%dF", n, allocator = allocator)
}

seq_move_cursor_column :: proc(col: int, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("\x1b[%dG", col, allocator = allocator)
}

seq_fg_rgb :: proc(c: Color_RGB, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("\x1b[38;2;%d;%d;%dm", c.r, c.g, c.b, allocator = allocator)
}

seq_bg_rgb :: proc(c: Color_RGB, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("\x1b[48;2;%d;%d;%dm", c.r, c.g, c.b, allocator = allocator)
}

seq_fg_bg_rgb :: proc(fg, bg: Color_RGB, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("\x1b[38;2;%d;%d;%d;48;2;%d;%d;%dm", fg.r, fg.g, fg.b, bg.r, bg.g, bg.b, allocator = allocator)
}

seq_fg_256 :: proc(index: u8, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("\x1b[38;5;%dm", index, allocator = allocator)
}

seq_bg_256 :: proc(index: u8, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("\x1b[48;5;%dm", index, allocator = allocator)
}

seq_fg_bg_256 :: proc(fg, bg: u8, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("\x1b[38;5;%d;48;5;%dm", fg, bg, allocator = allocator)
}

seq_fg_16 :: proc(c: Color_16, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("\x1b[%dm", color16_fg_code(c), allocator = allocator)
}

seq_bg_16 :: proc(c: Color_16, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("\x1b[%dm", color16_bg_code(c), allocator = allocator)
}

seq_fg_bg_16 :: proc(fg, bg: Color_16, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("\x1b[%d;%dm", color16_fg_code(fg), color16_bg_code(bg), allocator = allocator)
}

seq_char_fg_rgb :: proc(ch: rune, fg: Color_RGB, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("\x1b[38;2;%d;%d;%dm%r\x1b[0m", fg.r, fg.g, fg.b, ch, allocator = allocator)
}

seq_char_bg_rgb :: proc(ch: rune, bg: Color_RGB, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("\x1b[48;2;%d;%d;%dm%r\x1b[0m", bg.r, bg.g, bg.b, ch, allocator = allocator)
}

seq_char_fg_bg_rgb :: proc(ch: rune, fg, bg: Color_RGB, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("\x1b[38;2;%d;%d;%d;48;2;%d;%d;%dm%r\x1b[0m", fg.r, fg.g, fg.b, bg.r, bg.g, bg.b, ch, allocator = allocator)
}

seq_char_fg_256 :: proc(ch: rune, fg: u8, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("\x1b[38;5;%dm%r\x1b[0m", fg, ch, allocator = allocator)
}

seq_char_bg_256 :: proc(ch: rune, bg: u8, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("\x1b[48;5;%dm%r\x1b[0m", bg, ch, allocator = allocator)
}

seq_char_fg_bg_256 :: proc(ch: rune, fg, bg: u8, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("\x1b[38;5;%d;48;5;%dm%r\x1b[0m", fg, bg, ch, allocator = allocator)
}

seq_char_fg_16 :: proc(ch: rune, fg: Color_16, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("\x1b[%dm%r\x1b[0m", color16_fg_code(fg), ch, allocator = allocator)
}

seq_char_bg_16 :: proc(ch: rune, bg: Color_16, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("\x1b[%dm%r\x1b[0m", color16_bg_code(bg), ch, allocator = allocator)
}

seq_char_fg_bg_16 :: proc(ch: rune, fg, bg: Color_16, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("\x1b[%d;%dm%r\x1b[0m", color16_fg_code(fg), color16_bg_code(bg), ch, allocator = allocator)
}

seq_window_title :: proc(title: string, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("\x1b]0;%s\x07", title, allocator = allocator)
}
