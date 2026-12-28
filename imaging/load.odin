package imaging

import "core:fmt"
import "core:os"

import "core:image"
import _ "core:image/bmp"
import _ "core:image/jpeg"
import _ "core:image/netpbm"
import _ "core:image/png"
import _ "core:image/qoi"
import _ "core:image/tga"

read_image :: proc(path: string) -> ^image.Image {
	img, err := image.load_from_file(path)
	if err != nil {
		fmt.eprintln("Failed to load image")
		os.exit(1)
	}
	return img
}

destroy_image :: proc(img: ^image.Image) {
	image.destroy(img)
}
