package terminalnotification

import (
	"bytes"
	"reflect"
	"testing"
)

type notification struct{ title, body string }

func consume(chunks ...[]byte) []notification {
	var parser Parser
	var got []notification
	for _, chunk := range chunks {
		parser.Consume(chunk, func(title, body string) { got = append(got, notification{title, body}) })
	}
	return got
}

// Splitting the stream anywhere, including between ESC and the next byte, must not change the result.
func TestConsumeIsChunkIndependent(t *testing.T) {
	stream := []byte("plain\r\n\x1b[31mred\x1b[0m\x1b]9;hello\x07noise\x1b]777;notify;Title;Body\x1b\\tail\x1b]9;4;1;5\x07")
	want := []notification{{"", "hello"}, {"Title", "Body"}}
	if got := consume(stream); !reflect.DeepEqual(got, want) {
		t.Fatalf("whole stream: %v", got)
	}
	for i := 1; i < len(stream); i++ {
		if got := consume(stream[:i], stream[i:]); !reflect.DeepEqual(got, want) {
			t.Fatalf("split at %d: %v", i, got)
		}
	}
	var bytewise [][]byte
	for i := range stream {
		bytewise = append(bytewise, stream[i:i+1])
	}
	if got := consume(bytewise...); !reflect.DeepEqual(got, want) {
		t.Fatalf("bytewise: %v", got)
	}
}

func BenchmarkConsumePlainOutput(b *testing.B) {
	chunk := bytes.Repeat([]byte("the quick brown fox jumps over the lazy dog 0123456789\r\n"), 600)
	var parser Parser
	b.SetBytes(int64(len(chunk)))
	b.ReportAllocs()
	for b.Loop() {
		parser.Consume(chunk, func(string, string) {})
	}
}

func TestTmuxParserReportsCommandFinishedAcrossChunksAndPassthrough(t *testing.T) {
	stream := []byte("\x1b]133;A\x07$ ls\x1b]133;C\x07out\x1b]133;D;0\x07\x1b]133;D\x1b\\\x1bPtmux;\x1b\x1b]133;D;2\x07\x1b\\\x1b]133;Dx\x07")
	for i := 0; i <= len(stream); i++ {
		finished := 0
		parser := NewTmuxParser(func() { finished++ })
		parser.Consume(stream[:i], func(string, string) {})
		parser.Consume(stream[i:], func(string, string) {})
		if finished != 3 {
			t.Fatalf("split at %d: %d command-finished marks, want 3", i, finished)
		}
	}
}
