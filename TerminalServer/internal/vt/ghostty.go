package vt

/*
#include <ghostty/vt.h>
#include <stdlib.h>
#include <unistd.h>
// terminal_ctx is the terminal's userdata: the reply PTY and the Go handle of its Emulator.
typedef struct { int fd; uintptr_t handle; } terminal_ctx;
extern void goProgramStatus(uintptr_t handle, GhosttyTerminalProgramStatus *report);
extern void goPromptStart(uintptr_t handle);
static void reply(GhosttyTerminal t, void *ctx, const uint8_t *data, size_t len) {
    int fd = ((terminal_ctx *)ctx)->fd;
    // The PTY is the sole reply destination, even while no viewer is attached.
    while (len) { ssize_t n = write(fd, data, len); if (n <= 0) break; data += n; len -= n; }
}
static bool query_size(GhosttyTerminal t, void *ctx, GhosttySizeReportSize *size) {
    *size = (GhosttySizeReportSize){0};
    uint32_t width = 0, height = 0;
    if (ghostty_terminal_get(t, GHOSTTY_TERMINAL_DATA_COLS, &size->columns) != GHOSTTY_SUCCESS ||
        ghostty_terminal_get(t, GHOSTTY_TERMINAL_DATA_ROWS, &size->rows) != GHOSTTY_SUCCESS) return false;
    // Pixel sizes are zero until a viewer has sent its cell size.
    ghostty_terminal_get(t, GHOSTTY_TERMINAL_DATA_WIDTH_PX, &width);
    ghostty_terminal_get(t, GHOSTTY_TERMINAL_DATA_HEIGHT_PX, &height);
    size->cell_width = width / size->columns;
    size->cell_height = height / size->rows;
    return true;
}
// Programs never read the Mac clipboard, but a program waiting on OSC 52 must not hang:
// a denied read answers with an empty clipboard (OSC 52) or EPERM (OSC 5522).
static void deny_clipboard_read(GhosttyTerminal t, void *ctx, const GhosttyClipboardRead *read) {
    GhosttyClipboardReadReply denied = GHOSTTY_INIT_SIZED(GhosttyClipboardReadReply);
    denied.result = GHOSTTY_CLIPBOARD_READ_RESULT_DENIED;
    read->reply(read, &denied);
}
static void program_status(GhosttyTerminal t, void *ctx, const GhosttyTerminalProgramStatus *report) {
    goProgramStatus(((terminal_ctx *)ctx)->handle, (GhosttyTerminalProgramStatus *)report);
}
static void semantic_prompt(GhosttyTerminal t, void *ctx, const GhosttyTerminalSemanticPrompt *event) {
    if (event->kind == GHOSTTY_SEMANTIC_PROMPT_PROMPT_START) goPromptStart(((terminal_ctx *)ctx)->handle);
}
static GhosttyTerminal new_terminal(int cols, int rows, terminal_ctx *ctx, size_t max_scrollback, size_t max_scrollback_lines) {
    GhosttyTerminal t = NULL;
    if (ghostty_terminal_new(NULL, &t, cols, rows) != GHOSTTY_SUCCESS) return NULL;
    // Bound unfinished escape payloads; never silently emit a corrupt replay.
    size_t continuation_limit = 1024 * 1024;
    if (ghostty_terminal_set(t, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &max_scrollback) != GHOSTTY_SUCCESS ||
        ghostty_terminal_set(t, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, &max_scrollback_lines) != GHOSTTY_SUCCESS ||
        ghostty_terminal_set(t, GHOSTTY_TERMINAL_OPT_CONTINUATION_MAX_BYTES, &continuation_limit) != GHOSTTY_SUCCESS) {
        ghostty_terminal_free(t);
        return NULL;
    }
    ghostty_terminal_set(t, GHOSTTY_TERMINAL_OPT_USERDATA, ctx);
    ghostty_terminal_set(t, GHOSTTY_TERMINAL_OPT_WRITE_PTY, reply);
    // Setting the program status callback makes the terminal answer OSC 7501 support probes.
    ghostty_terminal_set(t, GHOSTTY_TERMINAL_OPT_PROGRAM_STATUS, program_status);
    ghostty_terminal_set(t, GHOSTTY_TERMINAL_OPT_SEMANTIC_PROMPT, semantic_prompt);
    ghostty_terminal_set(t, GHOSTTY_TERMINAL_OPT_SIZE, query_size);
    ghostty_terminal_set(t, GHOSTTY_TERMINAL_OPT_CLIPBOARD_READ, deny_clipboard_read);
    // Match the native lab renderer's configured defaults in canonical state.
    GhosttyColorRgb foreground = {0xe6, 0xe9, 0xef};
    GhosttyColorRgb background = {0x14, 0x18, 0x20};
    ghostty_terminal_set(t, GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND, &foreground);
    ghostty_terminal_set(t, GHOSTTY_TERMINAL_OPT_COLOR_BACKGROUND, &background);
    return t;
}
static int snapshot_formatter(GhosttyTerminal t, GhosttyFormatter *out, int plain) {
    GhosttyFormatter f;
    int result = ghostty_formatter_terminal_new(NULL, &f, t);
    if (result) return result;
    GhosttyFormatterFormat format = plain ? GHOSTTY_FORMATTER_FORMAT_PLAIN : GHOSTTY_FORMATTER_FORMAT_VT;
    GhosttyFormatterExtras extras = GHOSTTY_FORMATTER_EXTRAS_ALL;
    result = ghostty_formatter_set(f, GHOSTTY_FORMATTER_OPT_EMIT, &format);
    if (!result) result = ghostty_formatter_set(f, GHOSTTY_FORMATTER_OPT_EXTRAS, &extras);
    if (result) { ghostty_formatter_free(f); return result; }
    GhosttySelection selection = {0};
    if (plain == 2) {
        uint16_t cols = 0, rows = 0;
        ghostty_terminal_get(t, GHOSTTY_TERMINAL_DATA_COLS, &cols);
        ghostty_terminal_get(t, GHOSTTY_TERMINAL_DATA_ROWS, &rows);
        GhosttyPoint first = {.tag = GHOSTTY_POINT_TAG_ACTIVE, .value.coordinate = {0, 0}};
        GhosttyPoint last = {.tag = GHOSTTY_POINT_TAG_ACTIVE, .value.coordinate = {cols - 1, rows - 1}};
        result = ghostty_terminal_grid_ref(t, first, &selection.start);
        if (result) { ghostty_formatter_free(f); return result; }
        result = ghostty_terminal_grid_ref(t, last, &selection.end);
        if (!result) result = ghostty_formatter_set(f, GHOSTTY_FORMATTER_OPT_SELECTION, &selection);
        if (result) { ghostty_formatter_free(f); return result; }
    }
    *out = f;
    return GHOSTTY_SUCCESS;
}
static int snapshot(GhosttyTerminal t, uint8_t **out, size_t *len, int plain) {
    GhosttyFormatter f;
    int result = snapshot_formatter(t, &f, plain);
    if (result) return result;
    result = ghostty_formatter_format_alloc(f, NULL, out, len);
    ghostty_formatter_free(f);
    return result;
}
*/
import "C"
import (
	"errors"
	"fmt"
	"math"
	"runtime/cgo"
	"strconv"
	"strings"
	"unsafe"
)

type Emulator struct {
	terminal C.GhosttyTerminal
	ctx      *C.terminal_ctx
	handle   cgo.Handle
	events   []StatusEvent
}

// defaultScrollbackLimit is Ghostty's default scrollback-limit, in bytes.
const DefaultScrollbackLimit = 10_000_000

func New(cols, rows, fd int) (*Emulator, error) {
	return NewWithScrollback(cols, rows, fd, DefaultScrollbackLimit, nil)
}

// newEmulatorWithScrollback applies Ghostty's byte limit and, when set, its
// line limit; whichever is reached first trims history.
func NewWithScrollback(cols, rows, fd int, scrollbackLimit uint64, scrollbackLimitLines *uint64) (*Emulator, error) {
	lines := ^C.size_t(0) // SIZE_MAX: no line limit
	if scrollbackLimitLines != nil {
		lines = C.size_t(*scrollbackLimitLines)
	}
	ctx := (*C.terminal_ctx)(C.malloc(C.sizeof_terminal_ctx))
	ctx.fd = C.int(fd)
	t := C.new_terminal(C.int(cols), C.int(rows), ctx, C.size_t(scrollbackLimit), lines)
	if t == nil {
		C.free(unsafe.Pointer(ctx))
		return nil, fmt.Errorf("Ghostty allocation failed")
	}
	e := &Emulator{terminal: t, ctx: ctx}
	e.handle = cgo.NewHandle(e)
	ctx.handle = C.uintptr_t(e.handle)
	return e, nil
}
func (e *Emulator) Write(b []byte) {
	if len(b) > 0 {
		C.ghostty_terminal_vt_write(e.terminal, (*C.uint8_t)(unsafe.Pointer(&b[0])), C.size_t(len(b)))
	}
}

// resize takes the cell size in pixels, zero when the viewer did not send one.
func (e *Emulator) Resize(cols, rows, cellWidth, cellHeight int) {
	C.ghostty_terminal_resize(e.terminal, C.uint16_t(cols), C.uint16_t(rows), C.uint32_t(cellWidth), C.uint32_t(cellHeight))
}
func (e *Emulator) Snapshot() ([]byte, error) {
	return e.SnapshotWithLimit(math.MaxInt)
}

func (e *Emulator) SnapshotWithLimit(maxBytes int) ([]byte, error) {
	var formatter C.GhosttyFormatter
	if r := C.snapshot_formatter(e.terminal, &formatter, 0); r != C.GHOSTTY_SUCCESS {
		return nil, fmt.Errorf("Ghostty formatter: %d", r)
	}
	defer C.ghostty_formatter_free(formatter)
	var n C.size_t
	if r := C.ghostty_formatter_format_buf(formatter, nil, 0, &n); r != C.GHOSTTY_SUCCESS && r != C.GHOSTTY_OUT_OF_SPACE {
		return nil, fmt.Errorf("Ghostty formatter size: %d", r)
	}
	// The formatter omits dynamic cursor color; reset stale replay RGB when absent.
	// RIS clears the viewer's previous parser state before canonical reconstruction.
	// Synchronized output keeps the viewer from drawing the reset before the cells arrive.
	prefix := append([]byte("\x1bc\x1b[?2026h"), e.CursorSequence()...)
	// When the program holds frames itself, the formatter re-emits mode 2026 and the
	// program's own ?2026l ends the hold.
	var syncEnd []byte
	if !e.synchronizedOutput() {
		syncEnd = []byte("\x1b[?2026l")
	}
	// The formatter reconstructs screen state and PWD, but omits window title.
	var titleSequence string
	if text := e.TitleReport(); text != "" {
		text = strings.Map(func(r rune) rune {
			if r < 32 || r == 127 {
				return -1
			}
			return r
		}, text)
		titleSequence = "\x1b]2;" + text + "\x07"
	}
	// Append last: subsequent output must finish the same UTF-8/VT sequence.
	var continuation *C.uint8_t
	var length C.size_t
	if r := C.ghostty_terminal_continuation_alloc(e.terminal, nil, &continuation, &length); r != C.GHOSTTY_SUCCESS {
		return nil, fmt.Errorf("Ghostty continuation unavailable: %d", r)
	}
	defer C.ghostty_free(nil, continuation, length)
	// Size first, then write directly into Go storage. Native growable buffers
	// leave empty malloc regions resident after large snapshots on macOS.
	size := len(prefix) + int(n) + len(syncEnd) + len(titleSequence) + int(length)
	if size > maxBytes {
		return nil, ErrSnapshotTooLarge
	}
	result := make([]byte, size)
	offset := copy(result, prefix)
	if n > 0 {
		var written C.size_t
		if r := C.ghostty_formatter_format_buf(formatter, (*C.uint8_t)(unsafe.Pointer(&result[offset])), n, &written); r != C.GHOSTTY_SUCCESS {
			return nil, fmt.Errorf("Ghostty formatter output: %d", r)
		}
		if written != n {
			return nil, fmt.Errorf("Ghostty formatter size changed: %d != %d", written, n)
		}
		offset += int(written)
	}
	offset += copy(result[offset:], syncEnd)
	offset += copy(result[offset:], titleSequence)
	offset += copy(result[offset:], unsafe.Slice((*byte)(unsafe.Pointer(continuation)), int(length)))
	return result[:offset], nil
}

func (e *Emulator) synchronizedOutput() bool {
	config := C.GhosttyTerminalModeConfig{mode: C.GHOSTTY_MODE_SYNCHRONIZED_OUTPUT}
	return C.ghostty_terminal_get(e.terminal, C.GHOSTTY_TERMINAL_DATA_MODE, unsafe.Pointer(&config)) == C.GHOSTTY_SUCCESS && bool(config.value)
}

// titleReport copies the program title while the caller holds the terminal lock.
func (e *Emulator) TitleReport() string {
	var title C.GhosttyString
	if C.ghostty_terminal_get(e.terminal, C.GHOSTTY_TERMINAL_DATA_TITLE, unsafe.Pointer(&title)) != C.GHOSTTY_SUCCESS || title.len == 0 {
		return ""
	}
	return C.GoStringN((*C.char)(unsafe.Pointer(title.ptr)), C.int(title.len))
}

// pwdReport copies the raw OSC 7 payload while the caller holds the terminal lock.
func (e *Emulator) PWDReport() string {
	var pwd C.GhosttyString
	if C.ghostty_terminal_get(e.terminal, C.GHOSTTY_TERMINAL_DATA_PWD, unsafe.Pointer(&pwd)) != C.GHOSTTY_SUCCESS || pwd.len == 0 {
		return ""
	}
	return C.GoStringN((*C.char)(unsafe.Pointer(pwd.ptr)), C.int(pwd.len))
}

func (e *Emulator) CursorSequence() []byte {
	var cursor C.GhosttyColorRgb
	if C.ghostty_terminal_get(e.terminal, C.GHOSTTY_TERMINAL_DATA_COLOR_CURSOR, unsafe.Pointer(&cursor)) == C.GHOSTTY_SUCCESS {
		return []byte(fmt.Sprintf("\x1b]12;rgb:%02x/%02x/%02x\a", cursor.r, cursor.g, cursor.b))
	}
	return []byte("\x1b]112\a")
}

// Palette is the terminal's current palette, as r, g, b per entry.
type Palette [256][3]byte

func (e *Emulator) Palette() Palette {
	var colors [256]C.GhosttyColorRgb
	var palette Palette
	if C.ghostty_terminal_get(e.terminal, C.GHOSTTY_TERMINAL_DATA_COLOR_PALETTE, unsafe.Pointer(&colors[0])) == C.GHOSTTY_SUCCESS {
		for i, c := range colors {
			palette[i] = [3]byte{byte(c.r), byte(c.g), byte(c.b)}
		}
	}
	return palette
}

// PaletteSequence is OSC 4 for the entries that differ from before. A viewer's snapshot set every
// entry with OSC 4, which a later default palette does not override, so a configuration change has
// to reach it this way. Entries a program set itself are unchanged by the configuration and stay out.
func (e *Emulator) PaletteSequence(before Palette) []byte {
	var out []byte
	for i, c := range e.Palette() {
		if c != before[i] {
			out = append(out, fmt.Sprintf("\x1b]4;%d;rgb:%02x/%02x/%02x\x1b\\", i, c[0], c[1], c[2])...)
		}
	}
	return out
}

func (e *Emulator) Close() {
	C.ghostty_terminal_free(e.terminal)
	e.handle.Delete()
	C.free(unsafe.Pointer(e.ctx))
}

func (e *Emulator) ConfigureTerminfo(environment []string) error {
	for _, entry := range environment {
		name, found := strings.CutPrefix(entry, "TERM=")
		if !found {
			continue
		}
		// An unrepresentable name stays unknown and gets a negative TN reply.
		if len(name) > 128 {
			return nil
		}
		data := C.CString(name)
		defer C.free(unsafe.Pointer(data))
		value := C.GhosttyString{ptr: (*C.uint8_t)(unsafe.Pointer(data)), len: C.size_t(len(name))}
		if result := C.ghostty_terminal_set(e.terminal, C.GHOSTTY_TERMINAL_OPT_TERMINFO_NAME, unsafe.Pointer(&value)); result != C.GHOSTTY_SUCCESS {
			return fmt.Errorf("Ghostty terminfo name: %d", result)
		}
		return nil
	}
	return nil
}

func (e *Emulator) ApplyAppearance(a *Appearance) error {
	if a == nil {
		return nil
	}
	color := func(value string) C.GhosttyColorRgb {
		rgb, _ := appearanceRGB(value) // Validated before the server starts.
		return C.GhosttyColorRgb{r: C.uint8_t(rgb[0]), g: C.uint8_t(rgb[1]), b: C.uint8_t(rgb[2])}
	}
	set := func(option C.GhosttyTerminalOption, value unsafe.Pointer) error {
		if result := C.ghostty_terminal_set(e.terminal, option, value); result != C.GHOSTTY_SUCCESS {
			return fmt.Errorf("appearance option %d: %d", option, result)
		}
		return nil
	}
	for key, option := range map[string]C.GhosttyTerminalOption{
		"foreground": C.GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND,
		"background": C.GHOSTTY_TERMINAL_OPT_COLOR_BACKGROUND,
	} {
		value := color(a.Colors[key])
		if err := set(option, unsafe.Pointer(&value)); err != nil {
			return err
		}
	}
	var cursorPointer unsafe.Pointer
	if rgb, err := appearanceRGB(a.Colors["cursor-color"]); err == nil {
		cursor := C.GhosttyColorRgb{r: C.uint8_t(rgb[0]), g: C.uint8_t(rgb[1]), b: C.uint8_t(rgb[2])}
		cursorPointer = unsafe.Pointer(&cursor)
	}
	if err := set(C.GHOSTTY_TERMINAL_OPT_COLOR_CURSOR, cursorPointer); err != nil {
		return err
	}
	var palette [256]C.GhosttyColorRgb
	if result := C.ghostty_terminal_get(e.terminal, C.GHOSTTY_TERMINAL_DATA_COLOR_PALETTE, unsafe.Pointer(&palette[0])); result != C.GHOSTTY_SUCCESS {
		return fmt.Errorf("appearance palette: %d", result)
	}
	for key, value := range a.Palette {
		index, _ := strconv.Atoi(key)
		palette[index] = color(value)
	}
	if err := set(C.GHOSTTY_TERMINAL_OPT_COLOR_PALETTE, unsafe.Pointer(&palette[0])); err != nil {
		return err
	}
	style := map[string]C.GhosttyCursorStyle{"bar": C.GHOSTTY_CURSOR_STYLE_BAR,
		"block": C.GHOSTTY_CURSOR_STYLE_BLOCK, "underline": C.GHOSTTY_CURSOR_STYLE_UNDERLINE}[a.CursorStyle]
	if err := set(C.GHOSTTY_TERMINAL_OPT_DEFAULT_CURSOR_STYLE, unsafe.Pointer(&style)); err != nil {
		return err
	}
	blink := C.bool(a.CursorBlink)
	return set(C.GHOSTTY_TERMINAL_OPT_DEFAULT_CURSOR_BLINK, unsafe.Pointer(&blink))
}

// activeText is used by parser roundtrip checks, independently of VT extras.
func (e *Emulator) ActiveText() ([]byte, error) {
	var p *C.uint8_t
	var n C.size_t
	if r := C.snapshot(e.terminal, &p, &n, 1); r != 0 {
		return nil, fmt.Errorf("Ghostty text formatter: %d", r)
	}
	defer C.ghostty_free(nil, p, n)
	return C.GoBytes(unsafe.Pointer(p), C.int(n)), nil
}

// Parser-state inspection for focused snapshot regressions.
func (e *Emulator) CursorPosition() (uint16, uint16) {
	var x, y C.uint16_t
	C.ghostty_terminal_get(e.terminal, C.GHOSTTY_TERMINAL_DATA_CURSOR_X, unsafe.Pointer(&x))
	C.ghostty_terminal_get(e.terminal, C.GHOSTTY_TERMINAL_DATA_CURSOR_Y, unsafe.Pointer(&y))
	return uint16(x), uint16(y)
}
func (e *Emulator) VisibleText() ([]byte, error) {
	var p *C.uint8_t
	var n C.size_t
	if r := C.snapshot(e.terminal, &p, &n, 2); r != 0 {
		return nil, fmt.Errorf("Ghostty visible formatter: %d", r)
	}
	defer C.ghostty_free(nil, p, n)
	return C.GoBytes(unsafe.Pointer(p), C.int(n)), nil
}

var ErrSnapshotTooLarge = errors.New("Scrollback is too large to restore. Lower scrollback-limit and start a new terminal.")
