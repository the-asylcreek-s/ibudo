package server

import (
	"io"
	"time"
)

const (
	ptyBatchBytes  = 64 * 1024
	ptyBatchWindow = 3 * time.Millisecond
	ptyIdleGap     = time.Millisecond
)

// readPTYOutput calls emit with borrowed bytes and flushes before returning
// the final read error.
func readPTYOutput(r io.Reader, emit func([]byte)) error {
	chunks := make(chan []byte)
	var readErr error
	go func() {
		defer close(chunks)
		// The next unbuffered handoff confirms the consumer has finished
		// with the previous buffer, so two buffers suffice.
		var buffers [2][32 * 1024]byte
		for i := 0; ; {
			n, err := r.Read(buffers[i][:])
			if n > 0 {
				chunks <- buffers[i][:n]
				i = 1 - i
			}
			if err != nil {
				readErr = err
				return
			}
		}
	}()

	batch := make([]byte, 0, ptyBatchBytes)
	timer := time.NewTimer(ptyBatchWindow)
	timer.Stop()
	defer timer.Stop()
	var deadline <-chan time.Time
	var lastRead time.Time
	flush := func() {
		emit(batch)
		batch = batch[:0]
		timer.Stop()
		deadline = nil
	}
	for {
		select {
		case <-deadline:
			flush()
		case chunk, ok := <-chunks:
			if !ok {
				if len(batch) > 0 {
					flush()
				}
				return readErr
			}
			now := time.Now()
			idle := now.Sub(lastRead) >= ptyIdleGap
			lastRead = now
			// A read after a quiet gap is likely interactive echo; don't hold
			// it behind the tail of an earlier burst.
			if idle {
				if len(batch) > 0 {
					flush()
				}
				emit(chunk)
				continue
			}
			n := min(cap(batch)-len(batch), len(chunk))
			batch = append(batch, chunk[:n]...)
			if len(batch) == cap(batch) {
				flush()
				batch = append(batch, chunk[n:]...)
			}
			if len(batch) > 0 && deadline == nil {
				timer.Reset(ptyBatchWindow)
				deadline = timer.C
			}
		}
	}
}
