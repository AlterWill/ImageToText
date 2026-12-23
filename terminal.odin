package main

import "core:os"
import "core:fmt"
import "core:terminal"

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

