package server

import (
	"bytes"
	"time"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/vt"
)

// A program's command is typed into its pane's shell once, when the shell is
// ready for it. The run follows that one command through the shell's prompt marks
// and closes the pane when it exits with 0.

const (
	// How long after a prompt starts a shell that marks no input start gets the command.
	programPromptSettle = 200 * time.Millisecond
	// How long a shell has to show a prompt before the command is typed anyway.
	programPromptWait = 10 * time.Second
	// The same for a shell without integration, which marks nothing.
	programPlainWait = time.Second
)

type programState int

const (
	programWaiting programState = iota
	programTyped
	programRunning
)

type programRun struct {
	command     string
	closeOnQuit bool
	state       programState
	// timer types the command when no input start mark does; never after deadline.
	timer    *time.Timer
	deadline time.Time
}

// Requires s.mu.
func (s *server) addPendingProgramLocked(paneID string, program hostapi.Program) {
	if s.pendingPrograms == nil {
		s.pendingPrograms = make(map[string]hostapi.Program)
	}
	s.pendingPrograms[paneID] = program
}

// startPendingProgramLocked starts the run a new terminal was created for, if any.
// Requires s.mu, before anything reads the terminal.
func (s *server) startPendingProgramLocked(t *terminal) {
	program, ok := s.pendingPrograms[t.id]
	if !ok {
		return
	}
	delete(s.pendingPrograms, t.id)
	wait := programPromptWait
	if policy, _ := loadTerminalPolicy(s.host.terminalPolicyPath); policy.ShellIntegration != nil && !*policy.ShellIntegration {
		wait = programPlainWait
	}
	if s.programWait > 0 {
		wait = s.programWait
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	run := &programRun{command: program.Command, closeOnQuit: program.CloseOnQuit, deadline: time.Now().Add(wait)}
	run.timer = time.AfterFunc(wait, func() {
		t.mu.Lock()
		defer t.mu.Unlock()
		s.typeProgramLocked(t)
	})
	t.program = run
}

// Requires t.mu.
func (s *server) typeProgramLocked(t *terminal) {
	run := t.program
	if run == nil || run.state != programWaiting || t.exited {
		return
	}
	run.state = programTyped
	run.timer.Stop()
	// Not on this goroutine: the reader would block on its own terminal.
	go t.writeProgramCommand(run)
}

// writeProgramCommand types the command unless client input has dropped the run.
// Holding the input lock while asking keeps the command from landing behind that input.
func (t *terminal) writeProgramCommand(run *programRun) {
	t.protectedInput.mu.Lock()
	defer t.protectedInput.mu.Unlock()
	t.mu.Lock()
	wanted := t.program == run
	t.mu.Unlock()
	if wanted {
		t.master.Write([]byte(run.command + "\r"))
	}
}

// Requires t.mu.
func (s *server) followProgramLocked(t *terminal, events []vt.StatusEvent) {
	for _, e := range events {
		run := t.program
		if run == nil {
			return
		}
		switch e.Type {
		case vt.StatusPromptStart:
			if run.state == programWaiting {
				run.timer.Reset(min(programPromptSettle, time.Until(run.deadline)))
			}
		case vt.StatusInputStart:
			s.typeProgramLocked(t)
		case vt.StatusOutputStart:
			if run.state == programTyped {
				run.state = programRunning
			}
		case vt.StatusCommandEnd:
			// A shell the command started marks its own commands; only the pane's shell counts.
			if run.state == programWaiting || t.foregroundGroup() != t.pid {
				continue
			}
			t.endProgramLocked()
			// An end with no output start is a line that never ran, such as a parse error.
			if run.state == programRunning && run.closeOnQuit && e.ExitCode != nil && *e.ExitCode == 0 {
				t.closedByProgram = true
				t.terminate()
			}
		}
	}
}

// Requires t.mu.
func (t *terminal) endProgramLocked() {
	if t.program != nil {
		t.program.timer.Stop()
		t.program = nil
	}
}

// noteClientInput drops a program the user typed ahead of. Once its command runs,
// input is the command's own.
func (t *terminal) noteClientInput(data []byte) {
	// A terminal with focus reporting on sends these by itself.
	if len(data) == 0 || bytes.Equal(data, []byte("\x1b[I")) || bytes.Equal(data, []byte("\x1b[O")) {
		return
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.program != nil && t.program.state != programRunning {
		t.endProgramLocked()
	}
}
