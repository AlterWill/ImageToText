package lib

import "core:c"
import "core:fmt"
import "core:image"
import "core:strings"

FFMPEG_IMAGE_LIB :: "../build/libffmpeg_image.a"

when !#exists(FFMPEG_IMAGE_LIB) {
	#panic("ffmpeg_image library not built. Run: cmake -S . -B build && cmake --build build")
}

foreign import ffmpeg_image {
	FFMPEG_IMAGE_LIB,
	"system:avformat",
	"system:avcodec",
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

	video_open :: proc(
		path: cstring,
		out_width, out_height: ^c.int,
		out_fps: ^c.double,
	) -> rawptr ---
	video_read_frame :: proc(
		ctx: rawptr,
		dst: [^]u8,
		dst_w, dst_h, dst_channels: c.int,
	) -> c.int ---
	video_close :: proc(ctx: rawptr) ---
}

Video_Stream :: struct {
	handle: rawptr,
	width:  int,
	height: int,
	fps:    f64,
}

open_video_stream :: proc(path: string) -> (stream: Video_Stream, err_msg: string) {
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	out_w, out_h: c.int
	out_fps: c.double

	handle := video_open(cpath, &out_w, &out_h, &out_fps)
	if handle == nil {
		return {}, fmt.aprintf("failed to open video stream: %s", ffmpeg_last_error())
	}

	return Video_Stream{
		handle = handle,
		width  = int(out_w),
		height = int(out_h),
		fps    = f64(out_fps),
	}, ""
}

read_video_frame :: proc(
	stream: ^Video_Stream,
	dst: []u8,
	dst_w, dst_h, channels: int,
) -> bool {
	if stream == nil || stream.handle == nil || dst_w <= 0 || dst_h <= 0 {
		return false
	}
	if channels != 1 && channels != 3 {
		return false
	}
	if len(dst) < dst_w * dst_h * channels {
		return false
	}
	return video_read_frame(
		stream.handle,
		raw_data(dst),
		c.int(dst_w),
		c.int(dst_h),
		c.int(channels),
	) == 1
}

close_video_stream :: proc(stream: ^Video_Stream) {
	if stream == nil {
		return
	}
	if stream.handle != nil {
		video_close(stream.handle)
		stream.handle = nil
	}
	stream^ = {}
}

/*
 * Downscale `img` in place to dst_w x dst_h.
 *
 * The C++ bridge in ffmpeg_image.cpp maps core:image's channel layout
 * (1/2/3/4 = G/GA/RGB/RGBA), resamples in linear light (area filter when
 * shrinking, bilinear interpolation when growing), and encodes back to sRGB.
 * The resulting pixels replace img.pixels and img.width/height are updated.
 */
downscaleImage :: proc(
	img: ^image.Image,
	dst_w, dst_h: int,
	dst_channels := 0,
	allocator := context.allocator,
) {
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

	dst_ch := dst_channels
	if dst_ch == 0 {
		dst_ch = img.channels
	}
	if dst_ch < 1 || dst_ch > 4 {
		fmt.eprintfln("downscaleImage: unsupported destination channel count %d", dst_ch)
		return
	}

	pixel_count := dst_w * dst_h * dst_ch
	new_pixels := make([dynamic]u8, pixel_count, allocator)

	ok := ffmpeg_downscale_image(
		raw_data(img.pixels),
		c.int(img.width),
		c.int(img.height),
		c.int(img.channels),
		raw_data(new_pixels),
		c.int(dst_w),
		c.int(dst_h),
		c.int(dst_ch),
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
	img.channels = dst_ch
}
