package vt

/*
#include <ghostty/vt.h>
#include <stdint.h>
*/
import "C"
import (
	"runtime/cgo"
	"unsafe"
)

// StatusEventType says what a StatusEvent reports.
type StatusEventType int

const (
	// StatusReport is an OSC 7501 report that sets a record.
	StatusReport StatusEventType = iota
	// StatusClear is an OSC 7501 clear (or a full reset, which clears everything with an empty ID).
	StatusClear
	// StatusPromptStart is the shell starting a prompt.
	StatusPromptStart
)

// StatusEvent is one program-status event, in arrival order.
type StatusEvent struct {
	Type StatusEventType
	// State is idle, working, done, blocked or error. Only for StatusReport.
	State string
	// Kind is permission, question or auth, only for a blocked report that named one.
	Kind string
	// Progress is 0-100, or -1 when the report has none.
	Progress int
	// ID is the record the event is about; empty is the root. For StatusReport and StatusClear.
	ID, App, Title, Message string
}

// TakeStatusEvents returns the events Write produced since the last call. The caller holds the
// terminal lock, as for Write.
func (e *Emulator) TakeStatusEvents() []StatusEvent {
	events := e.events
	e.events = nil
	return events
}

var statusStates = [...]string{"idle", "working", "done", "blocked", "error"}

var statusKinds = map[C.GhosttyProgramStatusKind]string{
	C.GHOSTTY_PROGRAM_STATUS_KIND_PERMISSION: "permission",
	C.GHOSTTY_PROGRAM_STATUS_KIND_QUESTION:   "question",
	C.GHOSTTY_PROGRAM_STATUS_KIND_AUTH:       "auth",
}

func goString(s C.GhosttyString) string {
	if s.len == 0 {
		return ""
	}
	return C.GoStringN((*C.char)(unsafe.Pointer(s.ptr)), C.int(s.len))
}

//export goProgramStatus
func goProgramStatus(handle C.uintptr_t, report *C.GhosttyTerminalProgramStatus) {
	e := cgo.Handle(handle).Value().(*Emulator)
	if report.state == C.GHOSTTY_PROGRAM_STATUS_STATE_CLEAR {
		e.events = append(e.events, StatusEvent{Type: StatusClear, ID: goString(report.id)})
		return
	}
	if int(report.state) >= len(statusStates) {
		return
	}
	e.events = append(e.events, StatusEvent{
		Type:     StatusReport,
		State:    statusStates[report.state],
		Kind:     statusKinds[report.kind],
		Progress: int(report.progress),
		ID:       goString(report.id),
		App:      goString(report.app),
		Title:    goString(report.title),
		Message:  goString(report.message),
	})
}

//export goPromptStart
func goPromptStart(handle C.uintptr_t) {
	e := cgo.Handle(handle).Value().(*Emulator)
	e.events = append(e.events, StatusEvent{Type: StatusPromptStart})
}
