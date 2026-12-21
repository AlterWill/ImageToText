package main

import "core:terminal"

Terminal_Size :: struct {
	cols: int,
	rows: int,
}

termSize :Terminal_Size

get_terminal_size :: proc() -> (Terminal_Size,bool){
	cols, rows, size_ok := terminal.get_terminal_size()
	if !size_ok {
		return Terminal_Size{}, false
	}
	return Terminal_Size{cols = cols, rows = rows}, true
}

checkTerminalSizeChange :: proc() -> bool{
  terminalSize, ok := get_terminal_size()
  if termSize.cols != terminalSize.cols || termSize.rows != terminalSize.rows{
    return true
  }
  return false
}

