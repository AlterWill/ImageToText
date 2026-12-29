package config

import "core:strings"

SIXEL_CELL_PIXEL_W :: 8
SIXEL_CELL_PIXEL_H :: 16

Render_Mode :: enum {
	Ascii,
	Full_Block,
	Half_Block,
	Quadrant,
	Braille,
	Sextant,
	Octant,
	Sixel,
}

Color_Mode :: enum {
	True_Color,
	Color_256,
	Color_16,
}

Quality_Mode :: enum {
	Fastest,
	Fast,
	Decent,
	Quality,
	High_Quality,
}

DEFAULT_QUALITY :: Quality_Mode.Decent

active_color_mode: Color_Mode = .True_Color
active_grayscale := false
active_quality: Quality_Mode = DEFAULT_QUALITY

Cell_Color_Algorithm :: enum {
	Auto,
	Two_Means,
	Kmeans_PP,
	Otsu,
	Median_MAD,
	Outlier,
	Luminance_split,
	Spatial,
	Gradient,
	Adaptive,
}

active_cell_color_algorithm: Cell_Color_Algorithm = .Auto

parse_cell_color_algorithm :: proc(s: string) -> (Cell_Color_Algorithm, bool) {
	lower := strings.to_lower(s, context.temp_allocator)
	switch lower {
	case "auto":
		return .Auto, true
	case "two_means", "two-means", "twomeans", "2means", "2-means", "two":
		return .Two_Means, true
	case "kmeans_pp", "kmeans++", "k-means++", "kmeanspp", "kpp", "kmeans":
		return .Kmeans_PP, true
	case "otsu", "otsu_threshold", "otsu-threshold":
		return .Otsu, true
	case "median_mad", "median-mad", "median", "mad":
		return .Median_MAD, true
	case "outlier", "distance", "edge", "avg_distance", "average_distance":
		return .Outlier, true
	case "luminance_split", "luminance", "lum", "luma", "brightness", "threshold":
		return .Luminance_split, true
	case "spatial", "spatial_cluster", "spatial_clustering":
		return .Spatial, true
	case "gradient", "gradient_aware", "edges", "edge_aware":
		return .Gradient, true
	case "adaptive":
		return .Adaptive, true
	}
	return .Auto, false
}

Grey_Processing :: enum {
	Pre,
	Post,
}

Sixel_Cell_Size :: enum {
	Auto,
	Px_4x8,
	Px_6x12,
	Px_8x16,
	Px_10x20,
	Px_12x24,
}

DEFAULT_SIXEL_CELL_SIZE :: Sixel_Cell_Size.Px_8x16

sixel_cell_pixels :: proc(mode: Sixel_Cell_Size) -> (w, h: int) {
	switch mode {
	case .Px_4x8:
		return 4, 8
	case .Px_6x12:
		return 6, 12
	case .Px_10x20:
		return 10, 20
	case .Px_12x24:
		return 12, 24
	case .Px_8x16, .Auto:
		return 8, 16
	}
	return 8, 16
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
	switch strings.to_lower(s, context.temp_allocator) {
	case "true", "truecolor", "true_color", "24", "24bit", "rgb":
		return .True_Color, true
	case "256", "8bit", "xterm":
		return .Color_256, true
	case "16", "4bit", "ansi":
		return .Color_16, true
	}
	return .True_Color, false
}

parse_quality :: proc(s: string) -> (quality: Quality_Mode, ok: bool) {
	switch strings.to_lower(s, context.temp_allocator) {
	case "fastest", "0", "min":
		return .Fastest, true
	case "fast", "1":
		return .Fast, true
	case "decent", "2", "default", "balanced":
		return .Decent, true
	case "quality", "3", "high":
		return .Quality, true
	case "highquality", "high_quality", "high-quality", "4", "max", "best":
		return .High_Quality, true
	}
	return DEFAULT_QUALITY, false
}

parse_bool :: proc(s: string) -> (value: bool, ok: bool) {
	switch strings.to_lower(s, context.temp_allocator) {
	case "true", "1", "yes", "on":
		return true, true
	case "false", "0", "no", "off":
		return false, true
	}
	return false, false
}

parse_grey_processing :: proc(s: string) -> (processing: Grey_Processing, ok: bool) {
	switch strings.to_lower(s, context.temp_allocator) {
	case "pre":
		return .Pre, true
	case "post":
		return .Post, true
	}
	return .Pre, false
}

parse_sixel_cell_size :: proc(s: string) -> (cell: Sixel_Cell_Size, ok: bool) {
	switch strings.to_lower(s, context.temp_allocator) {
	case "auto":
		return .Auto, true
	case "4x8":
		return .Px_4x8, true
	case "6x12":
		return .Px_6x12, true
	case "8x16":
		return .Px_8x16, true
	case "10x20":
		return .Px_10x20, true
	case "12x24":
		return .Px_12x24, true
	}
	return .Auto, false
}

mode_subpixels :: proc(mode: Render_Mode) -> (w, h: int) {
	switch mode {
	case .Ascii:
		return 1, 1
	case .Full_Block:
		return 1, 1
	case .Half_Block:
		return 1, 2
	case .Quadrant:
		return 2, 2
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
	case "ascii", "ascii_art", "ascii-art", "text", "char", "chars":
		return .Ascii, true
	case "full", "full_block", "block":
		return .Full_Block, true
	case "quadrant", "quadrants", "quad":
		return .Quadrant, true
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
