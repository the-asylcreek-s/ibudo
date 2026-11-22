package main

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"reflect"
	"testing"
	"time"
)

func TestEventWriterRoundTrip(t *testing.T) {
	for _, size := range []int{0, 65535, 65536, 65537, 65538, 65539, 1 << 20} {
		t.Run(fmt.Sprint(size), func(t *testing.T) {
			payload := make([]byte, size)
			for i := range payload {
				payload[i] = byte(i)
			}
			original := event{Type: "snapshot", Data: payload, TerminalID: "quote\"newline\n<>&", Backend: "ghostty", Sequence: 42, Cols: 80, Rows: 24, Busy: true}
			if size == 0 {
				original.Data = nil
			}
			var output bytes.Buffer
			if err := writeEvent(&output, original); err != nil {
				t.Fatal(err)
			}
			frame := output.Bytes()
			if bytes.Count(frame, []byte{'\n'}) != 1 || frame[len(frame)-1] != '\n' {
				t.Fatal("event must occupy exactly one newline-terminated frame")
			}
			var decoded event
			if err := json.Unmarshal(frame, &decoded); err != nil {
				t.Fatal(err)
			}
			if !reflect.DeepEqual(decoded, original) {
				t.Fatal("event metadata or payload changed")
			}
		})
	}
}

type boundedEventWriter struct{ maximum int }

func (w boundedEventWriter) Write(data []byte) (int, error) {
	if len(data) > w.maximum {
		return 0, fmt.Errorf("unbounded event write: %d bytes, limit %d", len(data), w.maximum)
	}
	return len(data), nil
}

func TestLargeEventWriterBoundsEncodingBuffer(t *testing.T) {
	if err := writeEvent(boundedEventWriter{maximum: 32 << 10}, event{Type: "snapshot", Data: make([]byte, 4<<20)}); err != nil {
		t.Fatal(err)
	}
}

type failingEventWriter struct {
	remaining int
	err       error
}

func (w *failingEventWriter) Write(data []byte) (int, error) {
	n := min(len(data), w.remaining)
	w.remaining -= n
	if n < len(data) {
		return n, w.err
	}
	return n, nil
}

func TestEventWriterPropagatesWriteFailures(t *testing.T) {
	payload := make([]byte, 65537)
	e := event{Type: "snapshot", Data: payload}
	var expected bytes.Buffer
	if err := json.NewEncoder(&expected).Encode(e); err != nil {
		t.Fatal(err)
	}
	// Fail both inside a full chunk and on the final buffered write.
	for _, after := range []int{0, 32 << 10, expected.Len() - 1} {
		t.Run(fmt.Sprint(after), func(t *testing.T) {
			want := errors.New("fixture write failure")
			w := &failingEventWriter{remaining: after, err: want}
			if err := writeEvent(w, e); !errors.Is(err, want) {
				t.Fatalf("write error = %v, want %v", err, want)
			}
		})
	}
}

func TestLargeEventWriterHonorsConnectionDeadline(t *testing.T) {
	writer, reader := net.Pipe()
	defer writer.Close()
	defer reader.Close()
	if err := writer.SetWriteDeadline(time.Now().Add(50 * time.Millisecond)); err != nil {
		t.Fatal(err)
	}
	done := make(chan error, 1)
	go func() { done <- writeEvent(writer, event{Type: "snapshot", Data: make([]byte, 1<<20)}) }()
	select {
	case err := <-done:
		var timeout net.Error
		if !errors.As(err, &timeout) || !timeout.Timeout() {
			t.Fatalf("stalled writer error = %v, want timeout", err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("stalled writer ignored the connection deadline")
	}
}

func BenchmarkLargeEventWriter(b *testing.B) {
	e := event{Type: "snapshot", Data: make([]byte, 4<<20)}
	b.SetBytes(int64(base64.StdEncoding.EncodedLen(len(e.Data))))
	b.ReportAllocs()
	b.ResetTimer()
	for b.Loop() {
		if err := writeEvent(io.Discard, e); err != nil {
			b.Fatal(err)
		}
	}
}
