package vt

import (
	"bytes"
	"testing"
)

// A PTY read can end at any byte, including inside UTF-8 or an escape sequence.
func TestSnapshotContinuesPartialInput(t *testing.T) {
	for _, input := range []string{
		"hello 界🙂 tail",
		"\x1b[38;2;17;34;51mCOLOR\x1b[0m",
		"\x1b]2;partial title\x1b\\TITLE",
		// An explicit ID makes hyperlink serialization stable across reconstruction.
		"\x1b]8;id=link;https://example.test\x1b\\LINK\x1b]8;;\x1b\\",
		"PRIMARY\x1b[?1049hALTERNATE\x1b[?1049lTAIL",
	} {
		for split := 1; split < len(input); split++ {
			source, err := New(80, 24, -1)
			if err != nil {
				t.Fatal(err)
			}
			restored, err := New(80, 24, -1)
			if err != nil {
				source.Close()
				t.Fatal(err)
			}
			source.Write([]byte(input[:split]))
			snapshot, err := source.Snapshot()
			if err != nil {
				t.Fatal(err)
			}
			restored.Write(snapshot)
			source.Write([]byte(input[split:]))
			restored.Write([]byte(input[split:]))
			expected, err := source.Snapshot()
			if err != nil {
				t.Fatal(err)
			}
			actual, err := restored.Snapshot()
			if err != nil {
				t.Fatal(err)
			}
			source.Close()
			restored.Close()
			if !bytes.Equal(expected, actual) {
				t.Fatalf("reconnect inside %q at byte %d changed state", input, split)
			}
		}
	}
}

func TestSnapshotRejectsUnavailableContinuationAndRecovers(t *testing.T) {
	source, err := New(80, 24, -1)
	if err != nil {
		t.Fatal(err)
	}
	defer source.Close()
	// A bounded tracker cannot reconstruct this unfinished OSC payload.
	source.Write(append([]byte("\x1b]2;"), bytes.Repeat([]byte("x"), 1024*1024+1)...))
	if _, err := source.Snapshot(); err == nil {
		t.Fatal("incomplete overlimit sequence was silently lost")
	}
	source.Write([]byte("\x07\x1b]2;recovered\x07"))
	if _, err := source.Snapshot(); err != nil {
		t.Fatalf("ground state did not recover: %v", err)
	}
}
