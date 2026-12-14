package server

import (
	"fmt"
	"log"
	"os"
	"runtime"
)

// statsLine is the one-line server health sample written on SIGUSR1 for
// scripts/measure-ibudo.py.
func (s *server) statsLine() string {
	s.mu.Lock()
	connections := len(s.connections)
	terminals := len(s.terminals)
	viewers := 0
	for _, t := range s.terminals {
		t.mu.Lock()
		viewers += len(t.viewers)
		t.mu.Unlock()
	}
	s.mu.Unlock()

	var mem runtime.MemStats
	runtime.ReadMemStats(&mem)
	return fmt.Sprintf("stats goroutines=%d connections=%d viewers=%d terminals=%d fds=%d heap_inuse=%d",
		runtime.NumGoroutine(), connections, viewers, terminals, openFDCount(), mem.HeapInuse)
}

func (s *server) logStats() {
	log.Print(s.statsLine())
}

// openFDCount excludes the descriptor ReadDir itself holds open.
func openFDCount() int {
	entries, err := os.ReadDir("/dev/fd")
	if err != nil {
		return -1
	}
	return len(entries) - 1
}
