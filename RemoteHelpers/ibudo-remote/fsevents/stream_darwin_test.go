//go:build darwin && cgo

package fsevents

import (
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func watchRoot(t testing.TB) string {
	t.Helper()
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	return root
}

// IBD-708. With real FSEvents, a burst of file creations arrives with ids that are out of order
// and repeat across batches. A reader that polled during the burst and kept the newest id as its
// cursor skipped some of those events (6 and 11 of about 3,000 paths in two clean runs of the old
// id cursor). A reader by log position must see every one.
func TestWatchReaderSeesEveryEventOfARealBurst(t *testing.T) {
	const directories, perDirectory = 20, 100
	root := watchRoot(t)
	w, code := StartStream(root, 1<<20, 64<<20)
	if code != "" {
		t.Fatal(code)
	}
	defer w.Destroy()

	seen := map[string]bool{}
	stop, finished := make(chan struct{}), make(chan struct{})
	go func() {
		defer close(finished)
		cursor := w.CurrentCursor()
		for {
			result, _ := w.Read(View{Events: true}, cursor)
			for _, event := range result.Events {
				seen[event.Path] = true
			}
			cursor = result.After
			select {
			case <-stop:
				return
			case <-time.After(time.Millisecond):
			}
		}
	}()

	for d := range directories {
		dir := filepath.Join(root, fmt.Sprint("d", d))
		if err := os.Mkdir(dir, 0700); err != nil {
			t.Fatal(err)
		}
		for f := range perDirectory {
			if err := os.WriteFile(filepath.Join(dir, fmt.Sprint("f", f)), []byte("x"), 0600); err != nil {
				t.Fatal(err)
			}
			if f%5 == 4 {
				time.Sleep(3 * time.Millisecond)
			}
		}
	}
	// Wait until the stream logs nothing new for a while.
	for last, quiet := w.CurrentCursor(), 0; quiet < 5; time.Sleep(100 * time.Millisecond) {
		if now := w.CurrentCursor(); now != last {
			last, quiet = now, 0
		} else {
			quiet++
		}
	}
	close(stop)
	<-finished

	w.mu.Lock()
	defer w.mu.Unlock()
	if w.log.poisoned || w.log.evicted > 0 {
		t.Skip("FSEvents dropped events under load; the log asks for a rescan instead")
	}
	missed := 0
	for _, event := range w.log.entries {
		if !seen[event.Path] {
			missed++
		}
	}
	if missed > 0 {
		t.Fatalf("the reader never saw %d of %d logged events", missed, len(w.log.entries))
	}
}
