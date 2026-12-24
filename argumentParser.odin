package main

SIXEL_CELL_PIXEL_W :: 8
SIXEL_CELL_PIXEL_H :: 16

Render_Mode :: enum {
	Full_Block,
	Half_Block,
	Braille,
	Sextant,
	Octant,
	Sixel,
}

Color_Mode :: enum {
	True_Color,
	Color_256,
	Color_16,
	Grayscale,
}

parse_image_algorithm :: proc(s: string) -> (mode: Cell_Color_Algorithm, ok: bool) {
	switch s {
	case "TwoMeans", "twoMeans":
		return .Two_Means, true
	case "Outlier", "outlier":
		return .Outlier, true
	case "LuminanceSplit", "luminanceSplit":
		return .Luminance_split, true
	}
	return .Luminance_split, true
}

parse_color_mode :: proc(s: string) -> (mode: Color_Mode, ok: bool) {
	switch s {
	case "true", "truecolor", "true_color", "24", "24bit", "rgb":
		return .True_Color, true
	case "256", "8bit", "xterm":
		return .Color_256, true
	case "16", "4bit", "ansi":
		return .Color_16, true
	case "gray", "grayscale", "grey", "greyscale":
		return .Grayscale, true
	}
	return .True_Color, false
}

mode_subpixels :: proc(mode: Render_Mode) -> (w, h: int) {
	switch mode {
	case .Full_Block:
		return 1, 1
	case .Half_Block:
		return 1, 2
	case .Braille:
		return 2, 4
	case .Sextant:
		return 2, 3
	case .Octant:
		return 2, 4
	case .Sixel:
		return SIXEL_CELL_PIXEL_W, SIXEL_CELL_PIXEL_H
	}
	return 1, 1
}

parse_mode :: proc(s: string) -> (mode: Render_Mode, ok: bool) {
	switch s {
	case "full", "full_block", "block":
		return .Full_Block, true
	case "half", "half_block":
		return .Half_Block, true
	case "braille":
		return .Braille, true
	case "sextant", "sextants":
		return .Sextant, true
	case "octant", "octants":
		return .Octant, true
	case "sixel", "sixels", "sixel_graphics":
		return .Sixel, true
	}
	return .Full_Block, false
}
