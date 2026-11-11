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

// imagePlacements exposes canonical state for replay roundtrip verification.
func (e *emulator) imagePlacements() (map[uint32]string, error) {
	var storage C.GhosttyKittyGraphics
	if r := C.ghostty_terminal_get(e.terminal, C.GHOSTTY_TERMINAL_DATA_KITTY_GRAPHICS, unsafe.Pointer(&storage)); r != C.GHOSTTY_SUCCESS {
		return nil, fmt.Errorf("graphics: %d", r)
	}
	var iterator C.GhosttyKittyGraphicsPlacementIterator
	if r := C.ghostty_kitty_graphics_placement_iterator_new(nil, &iterator); r != C.GHOSTTY_SUCCESS {
		return nil, fmt.Errorf("graphics iterator: %d", r)
	}
	defer C.ghostty_kitty_graphics_placement_iterator_free(iterator)
	if r := C.ghostty_kitty_graphics_get(storage, C.GHOSTTY_KITTY_GRAPHICS_DATA_PLACEMENT_ITERATOR, unsafe.Pointer(&iterator)); r != C.GHOSTTY_SUCCESS {
		return nil, fmt.Errorf("graphics placements: %d", r)
	}
	result := map[uint32]string{}
	for C.ghostty_kitty_graphics_placement_next(iterator) {
		var id, pid C.uint32_t
		C.ghostty_kitty_graphics_placement_get(iterator, C.GHOSTTY_KITTY_GRAPHICS_PLACEMENT_DATA_IMAGE_ID, unsafe.Pointer(&id))
		C.ghostty_kitty_graphics_placement_get(iterator, C.GHOSTTY_KITTY_GRAPHICS_PLACEMENT_DATA_PLACEMENT_ID, unsafe.Pointer(&pid))
		image := C.ghostty_kitty_graphics_image(storage, id)
		var pixels C.GhosttyString
		C.ghostty_kitty_graphics_image_get(image, C.GHOSTTY_KITTY_GRAPHICS_IMAGE_DATA_PIXELS, unsafe.Pointer(&pixels))
		var selection C.GhosttySelection
		var point C.GhosttyPointCoordinate
		r := C.ghostty_kitty_graphics_placement_rect(iterator, image, e.terminal, &selection)
		if r == C.GHOSTTY_SUCCESS {
			r = C.ghostty_terminal_point_from_grid_ref(e.terminal, &selection.start, C.GHOSTTY_POINT_TAG_SCREEN, &point)
		}
		result[uint32(id)] = fmt.Sprintf("%d:%d:%d:%d:%x", pid, r, point.x, point.y, C.GoBytes(unsafe.Pointer(pixels.ptr), C.int(pixels.len)))
	}
	return result, nil
}
