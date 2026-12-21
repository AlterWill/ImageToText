package main

import "core:image"
import stbi "vendor:stb/image"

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

downscaleImage :: proc(img: ^image.Image, dst_w, dst_h: int, allocator := context.allocator) -> []byte {
	ch  := img.channels
	dst := make([]byte, dst_w * dst_h * ch, allocator)

	layout: stbi.pixel_layout = .RGBA if ch == 4 else .RGB
	stbi.resize_uint8_srgb(
		raw_data(img.pixels), i64(img.width), i64(img.height), i64(img.width * ch),
		raw_data(dst),        i64(dst_w),     i64(dst_h),      i64(dst_w * ch), layout,
	) 
  return dst
}
