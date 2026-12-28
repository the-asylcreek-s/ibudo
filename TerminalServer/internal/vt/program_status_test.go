package vt

import (
	"os"
	"reflect"
	"syscall"
	"testing"
)

func TestProgramStatusEvents(t *testing.T) {
	t.Parallel()
	read, write, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer read.Close()
	defer write.Close()
	if err := syscall.SetNonblock(int(read.Fd()), true); err != nil {
		t.Fatal(err)
	}
	terminal, err := New(80, 24, int(write.Fd()))
	if err != nil {
		t.Fatal(err)
	}
	defer terminal.Close()
	// Feed byte by byte to exercise the persistent OSC parser.
	feed := func(input string) []StatusEvent {
		t.Helper()
		for _, b := range []byte(input) {
			terminal.Write([]byte{b})
		}
		return terminal.TakeStatusEvents()
	}

	// Programs only report after the terminal answers this probe on the PTY.
	if events := feed("\x1b]7501;?\x1b\\"); len(events) != 0 {
		t.Fatalf("probe produced events: %+v", events)
	}
	var buffer [256]byte
	n, _ := syscall.Read(int(read.Fd()), buffer[:])
	const reply = "\x1b]7501;?:states=idle,working,done,blocked,error:kinds=permission,question,auth\x1b\\"
	if string(buffer[:n]) != reply {
		t.Fatalf("probe reply %q, want %q", buffer[:n], reply)
	}

	// "Plan" and "Apply?"
	got := feed("\x1b]7501;state=blocked:kind=permission:progress=40:id=a/b:app=terraform:title=UGxhbg==:msg=QXBwbHk/\a")
	want := []StatusEvent{{Type: StatusReport, State: "blocked", Kind: "permission", Progress: 40,
		ID: "a/b", App: "terraform", Title: "Plan", Message: "Apply?"}}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("report: %+v, want %+v", got, want)
	}
	if events := feed(""); len(events) != 0 {
		t.Fatalf("events were not taken: %+v", events)
	}

	got = feed("\x1b]7501;state=done\x1b\\")
	want = []StatusEvent{{Type: StatusReport, State: "done", Progress: -1}}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("minimal report: %+v, want %+v", got, want)
	}

	got = feed("\x1b]7501;state=clear:id=a\x1b\\")
	want = []StatusEvent{{Type: StatusClear, ID: "a"}}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("clear: %+v, want %+v", got, want)
	}

	got = feed("\x1b]133;A\x1b\\")
	want = []StatusEvent{{Type: StatusPromptStart}}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("prompt start: %+v, want %+v", got, want)
	}
	got = feed("\x1b]133;B\x1b\\\x1b]133;C\x1b\\\x1b]133;D;3\x1b\\\x1b]133;D\x1b\\")
	code := 3
	want = []StatusEvent{{Type: StatusInputStart}, {Type: StatusOutputStart}, {Type: StatusCommandEnd, ExitCode: &code}, {Type: StatusCommandEnd}}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("command marks: %+v, want %+v", got, want)
	}

	// A full reset clears every record.
	got = feed("\x1bc")
	want = []StatusEvent{{Type: StatusClear}}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("reset: %+v, want %+v", got, want)
	}
}
