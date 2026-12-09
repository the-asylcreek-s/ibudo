package server

import (
	"bytes"
	"reflect"
	"slices"
	"strings"
	"time"
	"unicode"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/vt"
)

// maxProgramStatusRecords is the most records one terminal keeps. The OSC 7501 spec
// allows 64 to 256.
const maxProgramStatusRecords = 64

// programStatusRecord is one published record of a terminal's program status (OSC 7501).
// The stored App is the raw one; publishing fills it in from an ancestor record.
type programStatusRecord struct {
	ID        string `json:"id"`
	State     string `json:"state"`
	Kind      string `json:"kind,omitempty"`
	Progress  *int   `json:"progress,omitempty"`
	App       string `json:"app,omitempty"`
	Title     string `json:"title,omitempty"`
	Message   string `json:"message,omitempty"`
	UpdatedAt int64  `json:"updatedAt"`
}

type programStatusEntry struct {
	programStatusRecord
	// seq orders records by their last report, for eviction. It is never published.
	seq uint64
}

// programStatusSet is one terminal's records by id; "" is the root record.
type programStatusSet struct {
	records map[string]*programStatusEntry
	seq     uint64
	// lastUpdated keeps updatedAt strictly increasing, so an acknowledgement
	// through one record never covers a later one.
	lastUpdated int64
}

// stripFormatting drops invisible formatting characters such as text direction overrides.
func stripFormatting(s string) string {
	return strings.Map(func(r rune) rune {
		if unicode.Is(unicode.Cf, r) {
			return -1
		}
		return r
	}, s)
}

// apply folds one event into the set and reports whether the published records changed.
func (p *programStatusSet) apply(e vt.StatusEvent, now int64) bool {
	switch e.Type {
	case vt.StatusReport:
		record := programStatusRecord{ID: e.ID, State: e.State, Kind: e.Kind,
			App: stripFormatting(e.App), Title: stripFormatting(e.Title), Message: stripFormatting(e.Message)}
		if e.Progress >= 0 {
			progress := e.Progress
			record.Progress = &progress
		}
		p.seq++
		if old := p.records[e.ID]; old != nil {
			old.seq = p.seq
			record.UpdatedAt = old.UpdatedAt
			if reflect.DeepEqual(record, old.programStatusRecord) {
				return false
			}
		}
		p.lastUpdated = max(now, p.lastUpdated+1)
		record.UpdatedAt = p.lastUpdated
		if p.records == nil {
			p.records = make(map[string]*programStatusEntry)
		}
		p.records[e.ID] = &programStatusEntry{record, p.seq}
		for len(p.records) > maxProgramStatusRecords {
			p.evictOldest()
		}
		return true
	case vt.StatusClear:
		return p.remove(func(r *programStatusEntry) bool {
			return e.ID == "" || r.ID == e.ID || strings.HasPrefix(r.ID, e.ID+"/")
		})
	case vt.StatusPromptStart:
		return p.dropActive()
	}
	return false
}

func (p *programStatusSet) remove(match func(*programStatusEntry) bool) bool {
	removed := false
	for id, r := range p.records {
		if match(r) {
			delete(p.records, id)
			removed = true
		}
	}
	return removed
}

// dropActive removes what a finished program or a new shell prompt leaves stale. Done and
// error records stay until the user has seen them.
func (p *programStatusSet) dropActive() bool {
	return p.remove(func(r *programStatusEntry) bool { return r.State != "done" && r.State != "error" })
}

func (p *programStatusSet) evictOldest() {
	var oldest *programStatusEntry
	for _, r := range p.records {
		if oldest == nil || r.seq < oldest.seq {
			oldest = r
		}
	}
	delete(p.records, oldest.ID)
}

// acknowledge removes done and error records last updated at or before through.
func (p *programStatusSet) acknowledge(through int64) bool {
	return p.remove(func(r *programStatusEntry) bool {
		return (r.State == "done" || r.State == "error") && r.UpdatedAt <= through
	})
}

// published is the records sorted by id, each with the app of its nearest ancestor when it has none.
func (p *programStatusSet) published() []programStatusRecord {
	out := make([]programStatusRecord, 0, len(p.records))
	for _, r := range p.records {
		record := r.programStatusRecord
		record.App = p.resolvedApp(r.ID)
		out = append(out, record)
	}
	slices.SortFunc(out, func(a, b programStatusRecord) int { return strings.Compare(a.ID, b.ID) })
	return out
}

func (p *programStatusSet) resolvedApp(id string) string {
	for {
		if r := p.records[id]; r != nil && r.App != "" {
			return r.App
		}
		cut := strings.LastIndexByte(id, '/')
		switch {
		case cut >= 0:
			id = id[:cut]
		case id != "":
			id = ""
		default:
			return ""
		}
	}
}

// recordProgramStatus applies the events a read chunk produced.
func (s *server) recordProgramStatus(t *terminal, events []vt.StatusEvent) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.terminals[t.id] != t {
		return
	}
	set := s.programStatus[t.id]
	if set == nil {
		set = &programStatusSet{}
		if s.programStatus == nil {
			s.programStatus = make(map[string]*programStatusSet)
		}
		s.programStatus[t.id] = set
	}
	now := time.Now().UnixMilli()
	changed := false
	for _, e := range events {
		changed = set.apply(e, now) || changed
	}
	if changed {
		s.host.invalidate(hostapi.DomainSession)
	}
}

// dropActiveStatusLocked is the program's exit. Requires s.mu.
func (s *server) dropActiveStatusLocked(id string) {
	if set := s.programStatus[id]; set != nil && set.dropActive() && s.host != nil {
		s.host.invalidate(hostapi.DomainSession)
	}
}

// carryProgramStatusLocked moves the records the user has not seen from a replaced ssh
// terminal to its successor. Requires s.mu.
func (s *server) carryProgramStatusLocked(from, to string) {
	old := s.programStatus[from]
	if old == nil {
		return
	}
	carried := &programStatusSet{seq: old.seq, lastUpdated: old.lastUpdated, records: make(map[string]*programStatusEntry)}
	for id, r := range old.records {
		if r.State == "done" || r.State == "error" {
			entry := *r
			carried.records[id] = &entry
		}
	}
	if s.programStatus == nil {
		s.programStatus = make(map[string]*programStatusSet)
	}
	s.programStatus[to] = carried
}

// programStatusSnapshotLocked is every terminal's published records, by terminal id. Requires s.mu.
func (s *server) programStatusSnapshotLocked() map[string][]programStatusRecord {
	out := make(map[string][]programStatusRecord, len(s.programStatus))
	for id, set := range s.programStatus {
		if len(set.records) != 0 {
			out[id] = set.published()
		}
	}
	return out
}

type programStatusAcknowledgement struct {
	Panes []struct {
		PaneID           string `json:"paneID"`
		ThroughUpdatedAt int64  `json:"throughUpdatedAt"`
	} `json:"panes"`
}

// acknowledgeProgramStatusLocked removes the seen done and error records and reports
// whether any was removed. Requires s.mu.
func (s *server) acknowledgeProgramStatusLocked(request programStatusAcknowledgement) bool {
	changed := false
	for _, pane := range request.Panes {
		id := pane.PaneID
		if c := s.sshConnectionForPaneLocked(id); c != nil {
			id = c.snapshot.Resource.TerminalID
		}
		if set := s.programStatus[id]; set != nil {
			changed = set.acknowledge(pane.ThroughUpdatedAt) || changed
		}
	}
	return changed
}

// acknowledgeProgramStatus handles terminal.acknowledge_program_status.
func (h *hostServices) acknowledgeProgramStatus(payload []byte) (changed bool, code string) {
	if h.owner == nil {
		return false, "unavailable"
	}
	request := decodeSessionRequest[programStatusAcknowledgement](bytes.NewReader(payload))
	if request == nil {
		return false, "invalid_request"
	}
	h.owner.mu.Lock()
	defer h.owner.mu.Unlock()
	return h.owner.acknowledgeProgramStatusLocked(*request), ""
}
