package term

import "core:os"
import "core:fmt"
import "core:terminal"
import "core:sys/linux"
import "core:sys/posix"

size :: struct {
	cols: int,
	rows: int,
}

termSize :size

get_terminal_size :: proc() -> size{
	cols, rows, size_ok := terminal.get_terminal_size()
	if !size_ok {
		fmt.eprintln("Failed to get Terminal Size")
    os.exit(1)
	}
	return size{cols = cols, rows = rows}
}

checkTerminalSizeChange :: proc() -> bool{
  terminalSize := get_terminal_size()
  if termSize.cols != terminalSize.cols || termSize.rows != terminalSize.rows{
    return true
  }
  return false
}

get_terminal_pixel_size :: proc() -> (width, height: int, ok: bool) {
	when ODIN_OS == .Linux {
		Winsize :: struct {
			row, col, xpixel, ypixel: u16,
		}
		ws: Winsize
		if linux.ioctl(posix.STDOUT_FILENO, linux.TIOCGWINSZ, uintptr(&ws)) == 0 {
			width = int(ws.xpixel)
			height = int(ws.ypixel)
			ok = width > 0 && height > 0
		}
	}
	return width, height, ok
}

get_terminal_cell_pixels :: proc() -> (cell_w, cell_h: int, ok: bool) {
	cols, rows, size_ok := terminal.get_terminal_size()
	px_w, px_h, px_ok := get_terminal_pixel_size()
	if !size_ok || !px_ok || cols <= 0 || rows <= 0 {
		return 0, 0, false
	}
	cell_w = px_w / cols
	cell_h = px_h / rows
	return cell_w, cell_h, cell_w > 0 && cell_h > 0
}

