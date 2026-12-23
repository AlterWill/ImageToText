package main

import "core:c"
import "core:fmt"
import "core:image"

FFMPEG_IMAGE_LIB :: "build/libffmpeg_image.a"

when !#exists(FFMPEG_IMAGE_LIB) {
	#panic("ffmpeg_image library not built. Run: cmake -S . -B build && cmake --build build")
}

foreign import ffmpeg_image {
	FFMPEG_IMAGE_LIB,
	"system:swscale",
	"system:avutil",
}

@(default_calling_convention = "c")
foreign ffmpeg_image {
	ffmpeg_downscale_image :: proc(
		src: [^]u8,
		src_w, src_h, src_channels: c.int,
		dst: [^]u8,
		dst_w, dst_h, dst_channels: c.int,
	) -> c.int ---
	ffmpeg_last_error :: proc() -> cstring ---
}

/*
 * Downscale `img` in place to dst_w x dst_h using FFmpeg's libswscale.
 *
 * The FFmpeg libraries operate on raw pixel buffers, so the C++ bridge in
 * ffmpeg_image.cpp maps core:image's channel layout (1/2/3/4 = G/GA/RGB/RGBA)
 * to an AVPixelFormat and runs sws_scale. The resulting pixels replace
 * img.pixels and img.width/height are updated.
 */
downscaleImage :: proc(img: ^image.Image, dst_w, dst_h: int, allocator := context.allocator) {
	if img == nil {
		fmt.eprintln("downscaleImage: nil image")
		return
	}
	if dst_w <= 0 || dst_h <= 0 {
		fmt.eprintfln("downscaleImage: invalid destination size %dx%d", dst_w, dst_h)
		return
	}
	if img.width <= 0 || img.height <= 0 {
		fmt.eprintfln("downscaleImage: invalid source size %dx%d", img.width, img.height)
		return
	}
	if img.depth != 8 {
		fmt.eprintfln("downscaleImage: unsupported bit depth %d (expected 8)", img.depth)
		return
	}
	if img.channels < 1 || img.channels > 4 {
		fmt.eprintfln("downscaleImage: unsupported channel count %d", img.channels)
		return
	}

	ch := img.channels
	pixel_count := dst_w * dst_h * ch
	new_pixels := make([dynamic]u8, pixel_count, allocator)

	ok := ffmpeg_downscale_image(
		raw_data(img.pixels),
		c.int(img.width),
		c.int(img.height),
		c.int(ch),
		raw_data(new_pixels),
		c.int(dst_w),
		c.int(dst_h),
		c.int(ch),
	)

	if ok == 0 {
		delete(new_pixels)
		fmt.eprintfln("downscaleImage failed: %s", ffmpeg_last_error())
		return
	}

	delete(img.pixels)
	img.pixels = new_pixels
	img.width = dst_w
	img.height = dst_h
}
