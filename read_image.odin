package main

import "core:fmt"
import "core:image"

read_image :: proc(path: string,img:^image.Image) {
	img, err := image.load_from_file(path)
	if err != nil {
		fmt.eprintln("Failed to load image")
	}
}
