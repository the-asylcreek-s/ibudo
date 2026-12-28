package vt

/*
#include <ghostty/vt.h>
#include <stdlib.h>
#include <unistd.h>
// terminal_ctx is the terminal's userdata: the reply PTY and the Go handle of its Emulator.
// The change flags are set by the title, working directory, prompt and reset callbacks, so a flood
// of output costs no string copies until the program actually changes one of them.
// dark is the scheme CSI ? 996 n reports, derived from the background colour.
// command_running is true from a command's OSC 133 C mark to its D mark. A title sent outside a
// command is a shell's own, and sets shell_titles for good. The marks do not say which shell sent
// them, so a nested shell with titles counts too, and leaving it changes nothing.
typedef enum { TITLE_UNCHANGED, TITLE_SET, TITLE_CLEARED } title_change;
typedef struct {
    int fd; uintptr_t handle; int async_replies; title_change title; int pwd_dirty; int dark;
    bool command_running; bool shell_titles;
} terminal_ctx;
extern void goProgramStatus(uintptr_t handle, GhosttyTerminalProgramStatus *report);
extern void goSemanticPrompt(uintptr_t handle, GhosttyTerminalSemanticPrompt *event);
extern void goReply(uintptr_t handle, uint8_t *data, size_t len);
static void reply(GhosttyTerminal t, void *ctx, const uint8_t *data, size_t len) {
    terminal_ctx *c = (terminal_ctx *)ctx;
    // With a reply writer the Go side queues the bytes, so a full PTY never stalls the terminal lock.
    if (c->async_replies) { goReply(c->handle, (uint8_t *)data, len); return; }
    int fd = c->fd;
    // The PTY is the sole reply destination, even while no viewer is attached.
    while (len) { ssize_t n = write(fd, data, len); if (n <= 0) break; data += n; len -= n; }
}
static GhosttyColorScheme current_scheme(terminal_ctx *c) {
    return c->dark ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT;
}
static bool color_scheme(GhosttyTerminal t, void *ctx, GhosttyColorScheme *out) {
    *out = current_scheme((terminal_ctx *)ctx);
    return true;
}
// Mode 2031 gates unsolicited reports; returns 1 when one was queued.
static int report_color_scheme(GhosttyTerminal t, terminal_ctx *c) {
    GhosttyTerminalModeConfig mode = {.mode = GHOSTTY_MODE_REPORT_COLOR_SCHEME};
    if (ghostty_terminal_get(t, GHOSTTY_TERMINAL_DATA_MODE, &mode) != GHOSTTY_SUCCESS || !mode.value) return 0;
    uint8_t buf[16];
    size_t len = 0;
    if (ghostty_color_scheme_report_encode(current_scheme(c), buf, sizeof buf, &len) != GHOSTTY_SUCCESS) return -1;
    reply(t, c, buf, len);
    return 1;
}
static void title_changed(GhosttyTerminal t, void *ctx) {
    terminal_ctx *c = (terminal_ctx *)ctx;
    c->title = TITLE_SET;
    if (!c->command_running) c->shell_titles = true;
}
static void pwd_changed(GhosttyTerminal t, void *ctx) { ((terminal_ctx *)ctx)->pwd_dirty = 1; }
// A full reset clears the directory without calling its callback. It clears the title too, but
// programs reset just to clear the screen, so the title the user sees stays.
static void terminal_reset(GhosttyTerminal t, void *ctx) { ((terminal_ctx *)ctx)->pwd_dirty = 1; }
extern bool goSnapshotWrite(void *userdata, uint8_t *data, size_t len);
static bool snapshot_write(void *userdata, const uint8_t *data, size_t len) {
    return goSnapshotWrite(userdata, (uint8_t *)data, len);
}
static int snapshot_stream(GhosttyFormatter f, uintptr_t sink) {
    GhosttyWriter writer = {.write = snapshot_write, .userdata = (void *)sink};
    return ghostty_formatter_format(f, writer);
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
    terminal_ctx *c = (terminal_ctx *)ctx;
    switch (event->kind) {
    case GHOSTTY_SEMANTIC_PROMPT_OUTPUT_START:
        c->command_running = true;
        break;
    case GHOSTTY_SEMANTIC_PROMPT_COMMAND_END:
        // Nothing replaces the title of a program that quit in a shell that sets none.
        if (c->command_running && !c->shell_titles) c->title = TITLE_CLEARED;
        c->command_running = false;
        break;
    case GHOSTTY_SEMANTIC_PROMPT_PROMPT_START:
        c->command_running = false; // A shell that the command started has no D mark yet.
        break;
    default:
        break;
    }
    goSemanticPrompt(c->handle, (GhosttyTerminalSemanticPrompt *)event);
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
    ghostty_terminal_set(t, GHOSTTY_TERMINAL_OPT_TITLE_CHANGED, title_changed);
    ghostty_terminal_set(t, GHOSTTY_TERMINAL_OPT_PWD_CHANGED, pwd_changed);
    ghostty_terminal_set(t, GHOSTTY_TERMINAL_OPT_RESET, terminal_reset);
    // Setting the program status callback makes the terminal answer OSC 7501 support probes.
    ghostty_terminal_set(t, GHOSTTY_TERMINAL_OPT_PROGRAM_STATUS, program_status);
    ghostty_terminal_set(t, GHOSTTY_TERMINAL_OPT_SEMANTIC_PROMPT, semantic_prompt);
    ghostty_terminal_set(t, GHOSTTY_TERMINAL_OPT_SIZE, query_size);
    ghostty_terminal_set(t, GHOSTTY_TERMINAL_OPT_CLIPBOARD_READ, deny_clipboard_read);
    ghostty_terminal_set(t, GHOSTTY_TERMINAL_OPT_COLOR_SCHEME, color_scheme);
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
	"io"
	"math"
	"runtime/cgo"
	"strconv"
	"strings"
	"sync"
	"unsafe"
)

type Emulator struct {
	terminal C.GhosttyTerminal
	ctx      *C.terminal_ctx
	handle   cgo.Handle
	events   []StatusEvent
	// altScreen is the active screen as of the last TakeScreenChange.
	altScreen bool
	// screenRead receives the ACTIVE_SCREEN read; a field, so the per-chunk read allocates nothing.
	screenRead C.GhosttyTerminalScreen
	// snapshotHint is the size of the last snapshot, so the next one rarely regrows its buffer.
	snapshotHint int

	replyMu       sync.Mutex
	replyWriter   io.Writer
	pendingReply  []byte
	replyDraining bool
	replyClosed   bool
}

// SetReplyWriter sends terminal replies (device reports, query answers) through w from a
// separate goroutine, in order, instead of writing the PTY while the caller holds the
// terminal lock. Without one, replies are written synchronously to the PTY descriptor.
func (e *Emulator) SetReplyWriter(w io.Writer) {
	e.replyMu.Lock()
	e.replyWriter = w
	e.replyMu.Unlock()
	e.ctx.async_replies = 1
}

//export goReply
func goReply(handle C.uintptr_t, data *C.uint8_t, length C.size_t) {
	e := cgo.Handle(handle).Value().(*Emulator)
	e.replyMu.Lock()
	defer e.replyMu.Unlock()
	if e.replyClosed || e.replyWriter == nil {
		return
	}
	e.pendingReply = append(e.pendingReply, unsafe.Slice((*byte)(unsafe.Pointer(data)), int(length))...)
	if !e.replyDraining {
		e.replyDraining = true
		go e.drainReplies()
	}
}

// drainReplies is the only writer while replyDraining is set, which keeps replies ordered.
func (e *Emulator) drainReplies() {
	for {
		e.replyMu.Lock()
		batch, writer := e.pendingReply, e.replyWriter
		e.pendingReply = nil
		if len(batch) == 0 || e.replyClosed {
			e.pendingReply, e.replyDraining = nil, false
			e.replyMu.Unlock()
			return
		}
		e.replyMu.Unlock()
		for len(batch) > 0 {
			n, err := writer.Write(batch)
			if err != nil && n <= 0 {
				break
			}
			batch = batch[n:]
		}
	}
}

// TitleChange is the last thing that happened to the title.
type TitleChange int

const (
	TitleUnchanged TitleChange = C.TITLE_UNCHANGED
	// TitleSet means TitleReport has a new title.
	TitleSet TitleChange = C.TITLE_SET
	// TitleCleared means the program that set the title quit and its shell sets none.
	TitleCleared TitleChange = C.TITLE_CLEARED
)

// TakeMetadataChanges reports what happened to the title, and whether the working directory may
// have changed, since the last call. The caller holds the terminal lock, as for Write.
func (e *Emulator) TakeMetadataChanges() (title TitleChange, pwd bool) {
	title, pwd = TitleChange(e.ctx.title), e.ctx.pwd_dirty != 0
	e.ctx.title, e.ctx.pwd_dirty = C.TITLE_UNCHANGED, 0
	return title, pwd
}

// TakeScreenChange reports whether the active screen differs from the one at the previous call,
// and which screen is active now. Starts on the primary screen. The caller holds the terminal
// lock, as for Write.
func (e *Emulator) TakeScreenChange() (alt, changed bool) {
	if C.ghostty_terminal_get(e.terminal, C.GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, unsafe.Pointer(&e.screenRead)) != C.GHOSTTY_SUCCESS {
		return e.altScreen, false
	}
	alt = e.screenRead == C.GHOSTTY_TERMINAL_SCREEN_ALTERNATE
	changed = alt != e.altScreen
	e.altScreen = alt
	return alt, changed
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
	ctx := (*C.terminal_ctx)(C.calloc(1, C.sizeof_terminal_ctx))
	if ctx == nil {
		return nil, fmt.Errorf("Ghostty context allocation failed")
	}
	ctx.fd = C.int(fd)
	ctx.dark = 1 // The default background is dark.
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

// snapshotSink collects the formatter's output in one pass, stopping at its budget.
type snapshotSink struct {
	buf      []byte
	budget   int
	overflow bool
}

//export goSnapshotWrite
func goSnapshotWrite(userdata unsafe.Pointer, data *C.uint8_t, length C.size_t) C.bool {
	sink := cgo.Handle(uintptr(userdata)).Value().(*snapshotSink)
	n := int(length)
	if n > sink.budget-len(sink.buf) {
		sink.overflow = true
		return false
	}
	if need := len(sink.buf) + n; need > cap(sink.buf) {
		grown := make([]byte, len(sink.buf), max(need, 2*cap(sink.buf)))
		copy(grown, sink.buf)
		sink.buf = grown
	}
	sink.buf = append(sink.buf, unsafe.Slice((*byte)(unsafe.Pointer(data)), n)...)
	return true
}

func (e *Emulator) SnapshotWithLimit(maxBytes int) ([]byte, error) {
	var formatter C.GhosttyFormatter
	if r := C.snapshot_formatter(e.terminal, &formatter, 0); r != C.GHOSTTY_SUCCESS {
		return nil, fmt.Errorf("Ghostty formatter: %d", r)
	}
	defer C.ghostty_formatter_free(formatter)
	// RIS clears the viewer's previous parser state before canonical reconstruction.
	// The replay carries only what the program set; the viewer keeps its own theme.
	// Synchronized output keeps the viewer from drawing the reset before the cells arrive.
	prefix := []byte("\x1bc\x1b[?2026h")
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
	// One formatter pass writes straight into Go storage, bounded by what the frame may still hold.
	// Native growable buffers leave empty malloc regions resident after large snapshots on macOS.
	tail := len(syncEnd) + len(titleSequence) + int(length)
	budget := maxBytes - tail
	if budget < len(prefix) {
		return nil, ErrSnapshotTooLarge
	}
	sink := &snapshotSink{buf: make([]byte, 0, max(e.snapshotHint, 4096)), budget: budget}
	sink.buf = append(sink.buf, prefix...)
	handle := cgo.NewHandle(sink)
	r := C.snapshot_stream(formatter, C.uintptr_t(handle))
	handle.Delete()
	if sink.overflow {
		return nil, ErrSnapshotTooLarge
	}
	if r != C.GHOSTTY_SUCCESS {
		return nil, fmt.Errorf("Ghostty formatter output: %d", r)
	}
	result := sink.buf
	result = append(result, syncEnd...)
	result = append(result, titleSequence...)
	result = append(result, unsafe.Slice((*byte)(unsafe.Pointer(continuation)), int(length))...)
	e.snapshotHint = len(result) + len(result)/8
	return result, nil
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

func (e *Emulator) Close() {
	e.replyMu.Lock()
	e.replyClosed, e.pendingReply = true, nil
	e.replyMu.Unlock()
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
		rgb, _ := appearanceRGB(value) // The attach and appearance ops validate it first.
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
		if key == "background" {
			e.ctx.dark = 0
			if C.ghostty_color_perceived_luminance(&value) <= 0.5 {
				e.ctx.dark = 1
			}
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
	if result := C.ghostty_terminal_get(e.terminal, C.GHOSTTY_TERMINAL_DATA_COLOR_PALETTE_DEFAULT, unsafe.Pointer(&palette[0])); result != C.GHOSTTY_SUCCESS {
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

// ReportColorScheme tells the program the scheme from the last ApplyAppearance when it set
// mode 2031. Call it after the colours are applied, because programs re-query them on the report.
func (e *Emulator) ReportColorScheme() error {
	if C.report_color_scheme(e.terminal, e.ctx) < 0 {
		return errors.New("Ghostty color scheme report failed")
	}
	return nil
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
