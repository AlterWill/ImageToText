package main

import "core:image"

/*
image -> processing -> string -> display
video -> get frame -> process -> string -> display
*/

fit_size :: proc(img_w, img_h, max_cols, max_rows: int) -> (dst_w, dst_h: int) {
	if img_w <= max_cols && img_h <= max_rows {
		return img_w, img_h
	}

	scale_x := f64(max_cols) / f64(img_w)
	scale_y := f64(max_rows) / f64(img_h)
	scale   := min(scale_x, scale_y)

	dst_w = max(1, int(f64(img_w) * scale))
	dst_h = max(1, int(f64(img_h) * scale))

	return dst_w, dst_h
}

downscaleImageTerminal :: proc(img: ^image.Image, drawBoard: size) {
	cols, rows := fit_size(img.width, img.height, drawBoard.cols, drawBoard.rows)
	downscaleImage(img, cols, rows)
}
