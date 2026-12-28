package lib

import "core:c"
import "core:fmt"
import "core:image"
import "../config"

SIXEL_IMAGE_LIB :: "../build/libsixel_image.a"

when !#exists(SIXEL_IMAGE_LIB) {
	#panic("sixel_image library not built. Run: cmake -S . -B build && cmake --build build")
}

foreign import sixel_image {
	SIXEL_IMAGE_LIB,
	"system:sixel",
}

Sixel_Color_Mode :: enum c.int {
	Adaptive_256 = 0,
	Xterm_256    = 1,
	Xterm_16     = 2,
	Grayscale    = 3,
}

@(default_calling_convention = "c")
foreign sixel_image {
	sixel_context_new :: proc() -> rawptr ---
	sixel_context_free :: proc(ctx: rawptr) ---
	sixel_image_encode :: proc(
		ctx: rawptr,
		pixels: [^]u8,
		width, height, channels, color_mode: c.int,
		out_data: ^[^]u8,
		out_len: ^c.int,
	) -> c.int ---
	sixel_last_error :: proc() -> cstring ---
}

Sixel_Context :: struct {
	handle: rawptr,
}

sixel_context_init :: proc() -> (ctx: Sixel_Context, ok: bool) {
	handle := sixel_context_new()
	if handle == nil {
		return {}, false
	}
	return Sixel_Context{handle = handle}, true
}

sixel_context_destroy :: proc(ctx: ^Sixel_Context) {
	if ctx == nil {
		return
	}
	if ctx.handle != nil {
		sixel_context_free(ctx.handle)
		ctx.handle = nil
	}
}

sixel_color_mode :: proc(colour: config.Color_Mode, grayscale: bool) -> Sixel_Color_Mode {
	if grayscale {
		return .Grayscale
	}
	switch colour {
	case .True_Color:
		return .Adaptive_256
	case .Color_256:
		return .Xterm_256
	case .Color_16:
		return .Xterm_16
	}
	return .Adaptive_256
}

sixel_encode_image :: proc(
	ctx: ^Sixel_Context,
	img: ^image.Image,
	colour: config.Color_Mode,
	grayscale: bool,
) -> (data: []u8, ok: bool) {
	if ctx == nil || ctx.handle == nil || img == nil {
		return nil, false
	}
	if img.channels != 1 && img.channels != 3 {
		return nil, false
	}
	if img.width <= 0 || img.height <= 0 || len(img.pixels) < img.width * img.height * img.channels {
		return nil, false
	}

	out_ptr: [^]u8
	out_len: c.int
	mode := sixel_color_mode(colour, grayscale)
	encoded := sixel_image_encode(
		ctx.handle,
		raw_data(img.pixels),
		c.int(img.width),
		c.int(img.height),
		c.int(img.channels),
		c.int(mode),
		&out_ptr,
		&out_len,
	)
	if encoded == 0 || out_ptr == nil || out_len <= 0 {
		return nil, false
	}
	return out_ptr[:int(out_len)], true
}

sixel_print_image :: proc(
	ctx: ^Sixel_Context,
	img: ^image.Image,
	colour: config.Color_Mode,
	grayscale: bool,
) -> bool {
	data, ok := sixel_encode_image(ctx, img, colour, grayscale)
	if !ok {
		fmt.eprintfln("sixel encode failed: %s", sixel_last_error())
		return false
	}
	fmt.print(string(data))
	return true
}
