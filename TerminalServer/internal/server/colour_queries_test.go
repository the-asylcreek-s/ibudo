package server

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"strings"
	"testing"
	"time"

	"ibudo-terminal-server/internal/vt"
)

const appearanceFixture = "../../testdata/appearance/appearance.json"

func loadAppearance(path string) (*vt.Appearance, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var value vt.Appearance
	if err := json.Unmarshal(data, &value); err != nil {
		return nil, err
	}
	if err := value.Validate(); err != nil {
		return nil, err
	}
	return &value, nil
}

const (
	darkBackground  = "#1d2021"
	lightBackground = "#fbf1c7"
	darkAnswer      = "11;rgb:1d1d/2020/2121"
	lightAnswer     = "11;rgb:fbfb/f1f1/c7c7"
)

func themed(t *testing.T, background string) *vt.Appearance {
	t.Helper()
	a, err := loadAppearance(appearanceFixture)
	if err != nil {
		t.Fatal(err)
	}
	a.Colors["background"] = background
	return a
}

// attachCat attaches to a cat terminal, whose tty echoes the emulator's replies back as output.
func attachCat(t *testing.T, s *server, id string, a *vt.Appearance) *wireClient {
	t.Helper()
	c := connectTest(t, s)
	c.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: id, Cols: 80, Rows: 24, Appearance: a,
		Command: &launchCommand{Kind: "direct", Arguments: []string{"/bin/cat"}}})
	c.kind(t, "snapshot")
	c.kind(t, "status")
	return c
}

func waitViewers(t *testing.T, term *terminal, count int) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for {
		term.mu.Lock()
		n := len(term.viewers)
		term.mu.Unlock()
		if n == count {
			return
		}
		if time.Now().After(deadline) {
			t.Fatalf("viewers = %d, want %d", n, count)
		}
		time.Sleep(2 * time.Millisecond)
	}
}

// colourProbe feeds the emulator program-side queries and reads the replies echoed back.
// Every read ends at a cursor position report unique to it, so output from earlier
// probes cannot satisfy a later one.
type colourProbe struct {
	t    *testing.T
	term *terminal
	seen []byte
	n    int
}

func (p *colourProbe) sync(c *wireClient, query string) string {
	p.t.Helper()
	p.n++
	end := fmt.Sprintf("[%d;%dR", p.n+1, p.n+1)
	p.term.mu.Lock()
	p.term.emu.Write([]byte(query + fmt.Sprintf("\x1b[%d;%dH\x1b[6n", p.n+1, p.n+1)))
	p.term.mu.Unlock()
	p.collect(c, func(event) bool { return bytes.Contains(p.seen, []byte(end)) })
	out := string(p.seen)
	p.seen = nil
	return out
}

func (p *colourProbe) collect(c *wireClient, done func(event) bool) {
	p.t.Helper()
	c.until(p.t, func(e event) bool {
		if e.Type == "output" {
			p.seen = append(p.seen, e.Data...)
		}
		return done(e)
	})
}

// ask returns what the program receives for query, ignoring anything sent before.
func (p *colourProbe) ask(c *wireClient, query string) string {
	p.t.Helper()
	p.sync(c, "")
	return p.sync(c, query)
}

// do sends r and returns once the server has handled it. Replies it caused stay for the next sync.
func (p *colourProbe) do(c *wireClient, r request) {
	p.t.Helper()
	c.send(p.t, r)
	c.send(p.t, request{Op: "snapshot"})
	p.collect(c, func(e event) bool { return e.Type == "snapshot" })
}

func (p *colourProbe) write(s string) {
	p.term.mu.Lock()
	p.term.emu.Write([]byte(s))
	p.term.mu.Unlock()
}

func probeOf(t *testing.T, s *server, id string) *colourProbe {
	t.Helper()
	return &colourProbe{t: t, term: s.terminals[id]}
}

func claim(t *testing.T, c *wireClient) {
	t.Helper()
	c.send(t, request{Op: "resize", Cols: 80, Rows: 24, Claim: true})
	c.until(t, func(e event) bool { return e.Type == "status" && e.SizeOwner != nil && *e.SizeOwner })
}

func TestSizeOwnerAppearanceAnswersColourQueries(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	owner := attachCat(t, s, "owner", themed(t, lightBackground))
	p := probeOf(t, s, "owner")
	if got := p.ask(owner, "\x1b]11;?\a"); !strings.Contains(got, lightAnswer) {
		t.Fatalf("OSC 11 reply = %q, want the owner's light background", got)
	}
	if got := p.ask(owner, "\x1b]4;1;?\a"); !strings.Contains(got, "4;1;rgb:cccc/2424/1d1d") {
		t.Fatalf("OSC 4 reply = %q, want the owner's palette", got)
	}
}

func TestNonOwnerAppearanceIsStoredNotApplied(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	owner := attachCat(t, s, "shared", themed(t, darkBackground))
	other := attachCat(t, s, "shared", themed(t, lightBackground))
	p := probeOf(t, s, "shared")
	p.write("\x1b[?2031h")
	if got := p.ask(owner, "\x1b]11;?\a"); !strings.Contains(got, darkAnswer) {
		t.Fatalf("a non-owner attach recoloured the emulator: %q", got)
	}
	p.do(other, request{Op: "appearance", Appearance: themed(t, "#ffffff")})
	got := p.sync(owner, "\x1b]11;?\a")
	if !strings.Contains(got, darkAnswer) || strings.Contains(got, "?997") {
		t.Fatalf("a non-owner update reached the emulator: %q", got)
	}
	other.conn.Close()
	waitViewers(t, s.terminals["shared"], 1)
	if got := p.ask(owner, "\x1b]11;?\a"); !strings.Contains(got, darkAnswer) {
		t.Fatalf("a non-owner detach recoloured the emulator: %q", got)
	}
}

func TestSizeOwnerChangeSwitchesColourAnswer(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	first := attachCat(t, s, "shared", themed(t, darkBackground))
	second := attachCat(t, s, "shared", themed(t, lightBackground))
	p := probeOf(t, s, "shared")
	claim(t, second)
	if got := p.ask(second, "\x1b]11;?\a"); !strings.Contains(got, lightAnswer) {
		t.Fatalf("after the claim OSC 11 reply = %q, want the new owner's light background", got)
	}
	claim(t, first)
	if got := p.ask(first, "\x1b]11;?\a"); !strings.Contains(got, darkAnswer) {
		t.Fatalf("after claiming back OSC 11 reply = %q, want dark", got)
	}
}

func TestOwnerDetachAppliesLoneViewerAppearance(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	owner := attachCat(t, s, "shared", themed(t, darkBackground))
	remaining := attachCat(t, s, "shared", themed(t, lightBackground))
	owner.conn.Close()
	waitViewers(t, s.terminals["shared"], 1)
	p := probeOf(t, s, "shared")
	if got := p.ask(remaining, "\x1b]11;?\a"); !strings.Contains(got, lightAnswer) {
		t.Fatalf("OSC 11 reply = %q, want the remaining viewer's light background", got)
	}
}

func TestOwnerDetachWithSeveralViewersKeepsColours(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	owner := attachCat(t, s, "shared", themed(t, darkBackground))
	attachCat(t, s, "shared", themed(t, lightBackground))
	third := attachCat(t, s, "shared", themed(t, lightBackground))
	owner.conn.Close()
	waitViewers(t, s.terminals["shared"], 2)
	p := probeOf(t, s, "shared")
	if got := p.ask(third, "\x1b]11;?\a"); !strings.Contains(got, darkAnswer) {
		t.Fatalf("OSC 11 reply = %q, want the last applied dark background", got)
	}
}

func TestLastAppliedAppearanceSurvivesWithoutViewers(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	first := attachCat(t, s, "lonely", themed(t, lightBackground))
	first.conn.Close()
	waitViewers(t, s.terminals["lonely"], 0)
	again := attachCat(t, s, "lonely", nil)
	p := probeOf(t, s, "lonely")
	if got := p.ask(again, "\x1b]11;?\a"); !strings.Contains(got, lightAnswer) {
		t.Fatalf("OSC 11 reply = %q, want the last applied light background", got)
	}
}

func TestOwnerUpdateReportsSchemeWhenMode2031IsSet(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	owner := attachCat(t, s, "owner", themed(t, darkBackground))
	p := probeOf(t, s, "owner")
	p.write("\x1b[?2031h")
	p.sync(owner, "")

	light := themed(t, lightBackground)
	p.do(owner, request{Op: "appearance", Appearance: light})
	if got := p.sync(owner, "\x1b]11;?\a"); !strings.Contains(got, "?997;2n") || !strings.Contains(got, lightAnswer) {
		t.Fatalf("light update replies = %q", got)
	}
	// nvim re-queries on every report, so a palette change within a scheme reports too.
	changed := themed(t, lightBackground)
	changed.Palette["1"] = "#123456"
	p.do(owner, request{Op: "appearance", Appearance: changed})
	if got := p.sync(owner, "\x1b]4;1;?\a"); !strings.Contains(got, "?997;2n") || !strings.Contains(got, "4;1;rgb:1212/3434/5656") {
		t.Fatalf("palette-only update replies = %q", got)
	}
	p.do(owner, request{Op: "appearance", Appearance: changed})
	if got := p.sync(owner, ""); strings.Contains(got, "?997") {
		t.Fatalf("an identical update reported again: %q", got)
	}
	p.do(owner, request{Op: "appearance", Appearance: themed(t, darkBackground)})
	if got := p.sync(owner, ""); !strings.Contains(got, "?997;1n") {
		t.Fatalf("dark update replies = %q", got)
	}
}

func TestColorSchemeQueryAnswersFromAppearance(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	light := attachCat(t, s, "light", themed(t, lightBackground))
	if got := probeOf(t, s, "light").ask(light, "\x1b[?996n"); !strings.Contains(got, "?997;2n") {
		t.Fatalf("light reply = %q", got)
	}
	dark := attachCat(t, s, "dark", themed(t, darkBackground))
	if got := probeOf(t, s, "dark").ask(dark, "\x1b[?996n"); !strings.Contains(got, "?997;1n") {
		t.Fatalf("dark reply = %q", got)
	}
}

func TestAttachWithoutAppearanceKeepsDefaults(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	c := attachCat(t, s, "plain", nil)
	p := probeOf(t, s, "plain")
	got := p.ask(c, "\x1b]11;?\a\x1b[?996n")
	if !strings.Contains(got, "11;rgb:1414/1818/2020") || !strings.Contains(got, "?997;1n") {
		t.Fatalf("default replies = %q", got)
	}
}

func TestInvalidAttachAppearanceCreatesNothing(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	c := connectTest(t, s)
	c.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "invalid", Cols: 80, Rows: 24, Appearance: &vt.Appearance{}})
	var reply event
	c.conn.SetReadDeadline(time.Now().Add(5 * time.Second))
	if err := c.decoder.Decode(&reply); err != nil || reply.Type != "error" {
		t.Fatalf("reply = %+v, %v", reply, err)
	}
	s.mu.Lock()
	created := len(s.terminals)
	s.mu.Unlock()
	if created != 0 {
		t.Fatalf("an invalid appearance created %d terminals", created)
	}
}

func TestAppearanceOpRejectsMissingAndInvalid(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	c := attachCat(t, s, "ops", nil)
	for _, a := range []*vt.Appearance{nil, {}} {
		c.send(t, request{Op: "appearance", Appearance: a})
		var reply event
		c.conn.SetReadDeadline(time.Now().Add(5 * time.Second))
		for reply.Type != "error" {
			if err := c.decoder.Decode(&reply); err != nil {
				t.Fatal(err)
			}
		}
	}
}

// A terminal-policy.json written before the policy lost its appearance still loads.
func TestStalePolicyAppearanceIsIgnored(t *testing.T) {
	t.Parallel()
	if _, err := decodeTerminalPolicy([]byte(`{"version":1,"appearance":{}}`)); err != nil {
		t.Fatal(err)
	}
}
