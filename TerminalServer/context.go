package main

// #include <ghostty/vt.h>
import "C"

import (
	"fmt"
	"unsafe"
)

// Title, PWD and AtPrompt are terminal reports, not OS process observations.
type terminalContext struct {
	Text     string `json:"text"`
	Title    string `json:"title"`
	PWD      string `json:"pwd"`
	Screen   string `json:"screen"`
	CursorX  uint16 `json:"cursorX"`
	CursorY  uint16 `json:"cursorY"`
	AtPrompt bool   `json:"atPrompt"`
}

// Caller holds terminal.mu so borrowed strings and screen data share a sequence.
func (e *emulator) context() (*terminalContext, error) {
	if e == nil {
		return nil, fmt.Errorf("context requires an available Ghostty terminal")
	}
	text, err := e.visibleText()
	if err != nil {
		return nil, err
	}
	var title, pwd C.GhosttyString
	var screen C.GhosttyTerminalScreen
	var prompt C.bool
	for _, item := range []struct {
		key C.GhosttyTerminalData
		out unsafe.Pointer
	}{
		{C.GHOSTTY_TERMINAL_DATA_TITLE, unsafe.Pointer(&title)},
		{C.GHOSTTY_TERMINAL_DATA_PWD, unsafe.Pointer(&pwd)},
		{C.GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, unsafe.Pointer(&screen)},
		{C.GHOSTTY_TERMINAL_DATA_CURSOR_AT_PROMPT, unsafe.Pointer(&prompt)},
	} {
		if result := C.ghostty_terminal_get(e.terminal, item.key, item.out); result != C.GHOSTTY_SUCCESS {
			return nil, fmt.Errorf("Ghostty context field %d: %d", item.key, result)
		}
	}
	x, y := e.cursorPosition()
	name := "primary"
	if screen == C.GHOSTTY_TERMINAL_SCREEN_ALTERNATE {
		name = "alternate"
	}
	return &terminalContext{
		Text: string(text), Title: C.GoStringN((*C.char)(unsafe.Pointer(title.ptr)), C.int(title.len)),
		PWD:    C.GoStringN((*C.char)(unsafe.Pointer(pwd.ptr)), C.int(pwd.len)),
		Screen: name, CursorX: x, CursorY: y, AtPrompt: bool(prompt),
	}, nil
}
