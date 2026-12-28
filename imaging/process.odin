package imaging

import "core:image"
import "../config"
import "../lib"
import "../term"

/*
image -> processing -> string -> display
video -> get frame -> process -> string -> display
*/

fit_size :: proc(
	img_w, img_h, max_cols, max_rows: int,
	sub_w := 1,
	sub_h := 1,
) -> (dst_w, dst_h: int) {
	// Terminal cells are roughly twice as tall as they are wide. Convert the
	// image's square-pixel aspect ratio into the mode's subpixel grid so the
	// result looks correct on screen.
	aspect_w := f64(2 * sub_w) / f64(sub_h)
	effective_w := f64(img_w) * aspect_w
	effective_h := f64(img_h)

	scale := min(1.0, min(f64(max_cols) / effective_w, f64(max_rows) / effective_h))

	dst_w = max(sub_w, int(effective_w * scale) / sub_w * sub_w)
	dst_h = max(sub_h, int(effective_h * scale) / sub_h * sub_h)
	return dst_w, dst_h
}

fit_pixel_size :: proc(img_w, img_h, max_w, max_h: int) -> (dst_w, dst_h: int) {
	scale := min(1.0, min(f64(max_w) / f64(img_w), f64(max_h) / f64(img_h)))
	dst_w = max(1, int(f64(img_w) * scale))
	dst_h = max(1, int(f64(img_h) * scale))
	return dst_w, dst_h
}

downscaleImageTerminal :: proc(
	img: ^image.Image,
	drawBoard: term.size,
	mode: config.Render_Mode,
	fullscreen := false,
	grayscale_pre := false,
) {
	sub_w, sub_h := config.mode_subpixels(mode)
	cols := max(1, drawBoard.cols * sub_w)
	rows := max(1, drawBoard.rows * sub_h)

	if !fullscreen {
		cols, rows = fit_size(img.width, img.height, cols, rows, sub_w, sub_h)
	}

	dst_channels := grayscale_pre ? 1 : 0
	needs_channel_change := dst_channels != 0 && img.channels != dst_channels
	if cols != img.width || rows != img.height || needs_channel_change {
		lib.downscaleImage(img, cols, rows, dst_channels)
	}
}
