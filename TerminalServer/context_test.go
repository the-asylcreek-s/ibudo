package main

import (
	"strings"
	"testing"
)

func TestContextObservesCanonicalStateThroughSocket(t *testing.T) {
	s := testServer(t)
	client := connectTest(t, s)
	client.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "context", Cols: 80, Rows: 24})
	attached := client.kind(t, "snapshot")
	client.send(t, request{Op: "input", Data: []byte("printf '\\033]2;reported title\\007\\033]7;file://host/reported\\007\\033[2J\\033[HCONTEXT_MARK\\033]133;A\\007'\r")})
	client.output(t, "\x1b]133;A\x07")
	client.send(t, request{Op: "context"})
	observed := client.kind(t, "context")
	c := observed.Context
	if c == nil || c.Title != "reported title" || c.PWD != "file://host/reported" ||
		c.Screen != "primary" || !c.AtPrompt || !strings.Contains(c.Text, "CONTEXT_MARK") ||
		observed.TerminalID != attached.TerminalID || observed.PID != attached.PID {
		t.Fatalf("incorrect terminal context: event=%+v context=%+v", observed, c)
	}
	client.send(t, request{Op: "input", Data: []byte("printf '\\033[?1049h\\033[2J\\033[HALT_CONTEXT'\r")})
	client.output(t, "\x1b[HALT_CONTEXT")
	client.send(t, request{Op: "context"})
	alternate := client.kind(t, "context")
	if alternate.Context.Screen != "alternate" || alternate.Context.AtPrompt ||
		strings.Contains(alternate.Context.Text, "CONTEXT_MARK") || !strings.Contains(alternate.Context.Text, "ALT_CONTEXT") ||
		alternate.Sequence <= observed.Sequence {
		t.Fatalf("incorrect alternate context: %+v", alternate.Context)
	}
	if !strings.Contains(c.Text, "CONTEXT_MARK") || c.Screen != "primary" {
		t.Fatal("later output mutated an earlier context")
	}
}

func TestUnattachedContextRequiresTerminalIDAndEmulator(t *testing.T) {
	client := connectTest(t, testServer(t))
	client.send(t, request{Op: "context"})
	var response event
	if err := client.decoder.Decode(&response); err != nil {
		t.Fatal(err)
	}
	if response.Type != "error" || response.Message != "invalid terminalID" {
		t.Fatalf("%+v", response)
	}
	var emu *emulator
	if _, err := emu.context(); err == nil {
		t.Fatal("missing emulator accepted")
	}
}
