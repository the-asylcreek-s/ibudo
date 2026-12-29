package server

import (
	"bytes"
	"math"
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
	// How long after a mark a prompt hook can still hold the terminal, and how often to look.
	programHookWait  = 2 * time.Second
	programHookCheck = 50 * time.Millisecond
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
	// exitCode is from the last end mark, nil when it sent none.
	exitCode *int
	// signingIn is true while an SSH terminal signs in.
	signingIn bool
	// timer types the command when no input start mark does; never after deadline. Once the
	// command runs, it looks for the end again.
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
	paneID := t.id
	// A managed SSH terminal has an id of its own; its connection names the pane.
	if t.managed != nil {
		c := s.sshConnections[t.managed.ConnectionID]
		if c == nil {
			return
		}
		paneID = c.snapshot.PaneID
	}
	program, ok := s.pendingPrograms[paneID]
	if !ok {
		return
	}
	delete(s.pendingPrograms, paneID)
	wait := programPromptWait
	if policy, _ := loadTerminalPolicy(s.host.terminalPolicyPath); policy.ShellIntegration != nil && !*policy.ShellIntegration {
		wait = programPlainWait
	}
	if s.programWait > 0 {
		wait = s.programWait
	}
	// Over SSH only a prompt mark types the command: after any wait it could land in a
	// password or host key question.
	if t.managed != nil {
		wait = math.MaxInt64
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	run := &programRun{command: program.Command, closeOnQuit: program.CloseOnQuit, signingIn: t.managed != nil, deadline: time.Now().Add(wait)}
	run.timer = time.AfterFunc(wait, func() {
		t.mu.Lock()
		defer t.mu.Unlock()
		s.typeProgramLocked(t)
	})
	t.program = run
	t.programUnstarted.Store(true)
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
		case vt.StatusPromptStart, vt.StatusInputStart:
			switch {
			case run.state == programRunning:
				t.finishProgramInFrontLocked(run, time.Now().Add(programHookWait))
			case e.Type == vt.StatusInputStart:
				s.typeProgramLocked(t)
			case run.state == programWaiting:
				run.timer.Reset(min(programPromptSettle, time.Until(run.deadline)))
			}
		case vt.StatusOutputStart:
			// Once running, this is a shell the command started, running one of its own.
			if run.state != programWaiting {
				run.timer.Stop()
				run.state = programRunning
				t.programUnstarted.Store(false)
			}
		case vt.StatusCommandEnd:
			if run.state == programWaiting {
				continue
			}
			run.exitCode = e.ExitCode
			t.finishProgramInFrontLocked(run, time.Now().Add(programHookWait))
		}
	}
}

// finishProgramInFrontLocked ends the run if the pane's shell holds the terminal: a shell the
// command started marks its own commands and prompts. A prompt hook can hold it while the last
// marks are read, so it looks again until the time given. Requires t.mu.
func (t *terminal) finishProgramInFrontLocked(run *programRun, until time.Time) {
	run.timer.Stop()
	if t.foregroundGroup() == t.pid {
		t.finishProgramLocked()
		return
	}
	if time.Now().After(until) {
		return
	}
	run.timer = time.AfterFunc(programHookCheck, func() {
		t.mu.Lock()
		defer t.mu.Unlock()
		if t.program == run {
			t.finishProgramInFrontLocked(run, until)
		}
	})
}

// finishProgramLocked ends the run and closes the pane if the command exited with 0.
// Requires t.mu.
func (t *terminal) finishProgramLocked() {
	run := t.program
	t.endProgramLocked()
	// An end with no output start is a line that never ran, such as a parse error.
	if run.state == programRunning && run.closeOnQuit && run.exitCode != nil && *run.exitCode == 0 {
		t.closedByProgram = true
		t.terminate()
	}
}

// Requires t.mu.
func (t *terminal) endProgramLocked() {
	if t.program != nil {
		t.program.timer.Stop()
		t.program = nil
		t.programUnstarted.Store(false)
	}
}

// noteClientInput drops a program the user typed ahead of. Input that signs an SSH
// session in does not count, and once the command runs, input is the command's own.
func (t *terminal) noteClientInput(data []byte) {
	// A terminal with focus reporting on sends these by itself.
	if !t.programUnstarted.Load() || len(data) == 0 || bytes.Equal(data, []byte("\x1b[I")) || bytes.Equal(data, []byte("\x1b[O")) {
		return
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	// The command can have started since the check above.
	if t.program != nil && t.program.state != programRunning && !t.program.signingIn {
		t.endProgramLocked()
	}
}
