package server

import (
	"strings"
	"testing"
)

func TestStatsLineCountsTerminalsAndViewers(t *testing.T) {
	t.Parallel()
	first := &terminal{viewers: map[*viewer]bool{{}: true, {}: true}}
	second := &terminal{viewers: map[*viewer]bool{{}: true}}
	s := &server{terminals: map[string]*terminal{"a": first, "b": second}}

	line := s.statsLine()
	for _, want := range []string{"terminals=2", "viewers=3", "connections=0"} {
		if !strings.Contains(line, want) {
			t.Errorf("statsLine() = %q, missing %q", line, want)
		}
	}
	if !strings.HasPrefix(line, "stats goroutines=") || !strings.Contains(line, " fds=") || !strings.Contains(line, " heap_inuse=") {
		t.Errorf("statsLine() = %q, unexpected format", line)
	}
}
