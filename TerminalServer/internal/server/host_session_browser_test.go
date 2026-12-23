package server

import (
	"encoding/json"
	"fmt"
	"reflect"
	"strings"
	"testing"
)

func browserCreateArguments(tab, browser string) string {
	arguments := fmt.Sprintf(`{"workspaceTabID":%q,"sourcePaneID":"p1","placement":"sameSlot","kind":"browser"`, tab)
	if browser != "" {
		arguments += `,"browser":` + browser
	}
	return arguments + `}`
}

// browserContextOf is the stored browserContext object of a pane row.
func browserContextOf(t *testing.T, payload string) map[string]any {
	t.Helper()
	var decoded struct {
		BrowserContext map[string]any `json:"browserContext"`
	}
	if err := json.Unmarshal([]byte(payload), &decoded); err != nil {
		t.Fatal(err)
	}
	return decoded.BrowserContext
}

func TestPaneCreateBrowserCreates(t *testing.T) {
	t.Parallel()
	h := paneCreateHost(t, false)
	pinSessionIDs(t, h, "B1", "unused1", "unused2")
	counter := h.sessionCounter

	reply, code := runCommand(h, "c1", "pane.create", browserCreateArguments("t1", `{"url":"https://example.com/a?x=1","profileID":" work "}`))
	if code != "" || reply.Created["paneID"] != "B1" || reply.Created["outcome"] != "created" {
		t.Fatal(reply, code)
	}
	row := paneRowByID(t, h, "B1")
	// The page's title and last committed URL are per Mac, so the shared row has neither.
	if row.Kind != "browser" || fmt.Sprint(browserContextOf(t, row.Payload)) != "map[currentURL:https://example.com/a?x=1 profileID:work]" {
		t.Fatalf("row %+v", row)
	}
	if h.sessionCounter != counter+1 {
		t.Fatal("not one batch")
	}
	layout := storedLayout(t, h, "t1")
	if slot := layout.SlotHolding("B1"); slot == nil || slot.ID != "s1" {
		t.Fatal("the pane is not in the source pane's slot")
	}
}

func TestPaneCreateBrowserEmptyPane(t *testing.T) {
	t.Parallel()
	h := paneCreateHost(t, false)
	pinSessionIDs(t, h, "B1", "B2", "unused")
	for id, arguments := range map[string]string{"B1": browserCreateArguments("t1", ""), "B2": browserCreateArguments("t1", `{}`)} {
		if _, code := runCommand(h, id, "pane.create", arguments); code != "" {
			t.Fatal(code)
		}
	}
	for _, id := range []string{"B1", "B2"} {
		if got := fmt.Sprint(browserContextOf(t, paneRowByID(t, h, id).Payload)); got != "map[profileID:default]" {
			t.Fatal(id, got)
		}
	}
}

func TestPaneCreateBrowserTitleNumbering(t *testing.T) {
	t.Parallel()
	h := paneCreateHost(t, false)
	sessionSQL(t, h, `UPDATE session_pane_tabs SET payload = replace(payload, '"Terminal 1"', '"Terminal 7"') WHERE id = 'p2'`)
	pinSessionIDs(t, h, "B1", "B2")
	for _, id := range []string{"B1", "B2"} {
		if _, code := runCommand(h, id, "pane.create", browserCreateArguments("t1", "")); code != "" {
			t.Fatal(code)
		}
	}
	var first, second struct{ GeneratedTitle string }
	json.Unmarshal([]byte(paneRowByID(t, h, "B1").Payload), &first)
	json.Unmarshal([]byte(paneRowByID(t, h, "B2").Payload), &second)
	if first.GeneratedTitle != "Browser 8" || second.GeneratedTitle != "Browser 9" {
		t.Fatal(first, second)
	}
}

func TestPaneCreateBrowserRefusesBadURL(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct{ name, url string }{
		{"javascript", "javascript:alert(1)"},
		{"whitespace", "https://example.com/a b"},
		{"control character", "https://example.com/\\u0001"},
		{"port too large", "https://example.com:65536/"},
		{"too long", "https://example.com/" + strings.Repeat("a", 2048)},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h := paneCreateHost(t, false)
			assertCreateRefused(t, h, browserCreateArguments("t1", `{"url":"`+tc.url+`"}`), "invalid_url")
		})
	}
	h := paneCreateHost(t, false)
	if _, code := runCommand(h, "ok", "pane.create", browserCreateArguments("t1", `{"url":"http://localhost:65535/"}`)); code != "" {
		t.Fatal("the largest port is refused", code)
	}
}

func TestPaneCreateBrowserRefusesBadProfile(t *testing.T) {
	t.Parallel()
	for name, profile := range map[string]string{"blank": `"   "`, "empty": `""`, "too long": `"` + strings.Repeat("a", 129) + `"`} {
		t.Run(name, func(t *testing.T) {
			h := paneCreateHost(t, false)
			assertCreateRefused(t, h, browserCreateArguments("t1", `{"profileID":`+profile+`}`), "invalid_profile")
		})
	}
}

func TestPaneCreateBrowserRefusesLocationAndMisplacedBrowser(t *testing.T) {
	t.Parallel()
	h := paneCreateHost(t, false)
	assertCreateRefused(t, h, `{"workspaceTabID":"t1","sourcePaneID":"p1","placement":"sameSlot","kind":"browser","location":{"path":"/a"}}`, "invalid_request")
	assertCreateRefused(t, h, `{"workspaceTabID":"t1","sourcePaneID":"p1","placement":"sameSlot","kind":"terminal","browser":{}}`, "invalid_request")
}

const browserRowPayload = `{"browserContext":{"currentURL":"https:\/\/a.example\/x","lastCommittedURL":"https:\/\/a.example\/","profileID":"default","title":"T"},` +
	`"generatedTitle":"Browser 1","kind":"browser","paneContentID":"bv","version":1,"workspaceTabID":"t1"}`

func browserSetURLHost(t *testing.T, payload string) *hostServices {
	t.Helper()
	h := paneCreateHost(t, false)
	sessionSQL(t, h, "INSERT INTO session_pane_tabs (id, workspace_tab_id, position, kind, payload, updated_at) VALUES ('bv', 't1', 3, 'browser', ?, 't0')", payload)
	return h
}

func setURLArguments(pane, url string) string {
	data, _ := json.Marshal(browserSetURLArguments{pane, url})
	return string(data)
}

func TestBrowserSetURLWrites(t *testing.T) {
	t.Parallel()
	h := browserSetURLHost(t, browserRowPayload)
	other := paneRowByID(t, h, "p1")
	counter := h.sessionCounter

	if _, code := runCommand(h, "c1", "browser.set_url", setURLArguments("bv", "https://b.example/y?q=<1>")); code != "" {
		t.Fatal(code)
	}
	batch := lastBatch(t, h, counter)
	if len(batch.Upserts.PaneTabs) != 1 || batch.Upserts.PaneTabs[0].ID != "bv" || len(batch.Deletes) != 0 {
		t.Fatalf("batch %+v", batch)
	}
	want := `{"browserContext":{"currentURL":"https://b.example/y?q=<1>","lastCommittedURL":"https:\/\/a.example\/","profileID":"default","title":"T"},` +
		`"generatedTitle":"Browser 1","kind":"browser","paneContentID":"bv","version":1,"workspaceTabID":"t1"}`
	if got := paneRowByID(t, h, "bv").Payload; got != want {
		t.Fatalf("payload\n got %s\nwant %s", got, want)
	}
	if !reflect.DeepEqual(paneRowByID(t, h, "p1"), other) {
		t.Fatal("another pane changed")
	}
}

func TestBrowserSetURLUnchangedWritesNothing(t *testing.T) {
	t.Parallel()
	// Swift writes the dropped flag on every row, false unless a URL was dropped.
	withFlag := strings.Replace(browserRowPayload, `"lastCommittedURL"`, `"droppedCurrentURL":false,"lastCommittedURL"`, 1)
	for _, payload := range []string{browserRowPayload, withFlag} {
		h := browserSetURLHost(t, payload)
		counter, batches := h.sessionCounter, batchCount(t, h)
		// The stored value is Swift-escaped; the same URL arrives unescaped.
		if _, code := runCommand(h, "c1", "browser.set_url", setURLArguments("bv", "https://a.example/x")); code != "" {
			t.Fatal(code)
		}
		if h.sessionCounter != counter || batchCount(t, h) != batches || paneRowByID(t, h, "bv").Payload != payload {
			t.Fatalf("an unchanged URL wrote over %s", payload)
		}
	}
}

func TestBrowserSetURLFillsAnEmptyPane(t *testing.T) {
	t.Parallel()
	h := browserSetURLHost(t, `{"browserContext":{"profileID":"default"},"kind":"browser","paneContentID":"bv","version":1,"workspaceTabID":"t1"}`)
	if _, code := runCommand(h, "c1", "browser.set_url", setURLArguments("bv", "https://a.example/")); code != "" {
		t.Fatal(code)
	}
	if got := fmt.Sprint(browserContextOf(t, paneRowByID(t, h, "bv").Payload)); got != "map[currentURL:https://a.example/ profileID:default]" {
		t.Fatal(got)
	}
}

func TestBrowserSetURLClearsDroppedFlag(t *testing.T) {
	t.Parallel()
	h := browserSetURLHost(t, `{"browserContext":{"droppedCurrentURL":true,"profileID":"default"},"kind":"browser","paneContentID":"bv","version":1,"workspaceTabID":"t1"}`)
	if _, code := runCommand(h, "c1", "browser.set_url", setURLArguments("bv", "https://a.example/")); code != "" {
		t.Fatal(code)
	}
	if got := fmt.Sprint(browserContextOf(t, paneRowByID(t, h, "bv").Payload)); got != "map[currentURL:https://a.example/ profileID:default]" {
		t.Fatal(got)
	}
}

func TestBrowserSetURLClearsDroppedFlagWhenURLMatches(t *testing.T) {
	t.Parallel()
	h := browserSetURLHost(t, `{"browserContext":{"currentURL":"https://a.example/","droppedCurrentURL":true,"profileID":"default"},"kind":"browser","paneContentID":"bv","version":1,"workspaceTabID":"t1"}`)
	if _, code := runCommand(h, "c1", "browser.set_url", setURLArguments("bv", "https://a.example/")); code != "" {
		t.Fatal(code)
	}
	if got := fmt.Sprint(browserContextOf(t, paneRowByID(t, h, "bv").Payload)); got != "map[currentURL:https://a.example/ profileID:default]" {
		t.Fatal(got)
	}
}

func TestBrowserSetURLRefusals(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct{ name, arguments, code string }{
		{"unknown field", `{"paneID":"bv","url":"https://a.example/","x":1}`, "invalid_request"},
		{"missing pane id", setURLArguments("", "https://a.example/"), "invalid_request"},
		{"not found", setURLArguments("nope", "https://a.example/"), "pane_not_found"},
		{"not a browser pane", setURLArguments("p1", "https://a.example/"), "not_a_browser_pane"},
		{"empty url", setURLArguments("bv", ""), "invalid_url"},
		{"not http", setURLArguments("bv", "ftp://a.example/"), "invalid_url"},
		{"port zero", setURLArguments("bv", "http://example.com:0/"), "invalid_url"},
		{"empty port", setURLArguments("bv", "https://example.com:/"), "invalid_url"},
		{"port too large", setURLArguments("bv", "https://a.example:99999/"), "invalid_url"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h := browserSetURLHost(t, browserRowPayload)
			before, counter := sessionRead(t, h), h.sessionCounter
			if _, code := runCommand(h, "c1", "browser.set_url", tc.arguments); code != tc.code {
				t.Fatalf("got %q, want %q", code, tc.code)
			}
			if !reflect.DeepEqual(sessionRead(t, h).Snapshot, before.Snapshot) || h.sessionCounter != counter {
				t.Fatal("a refusal wrote")
			}
		})
	}
}

func TestBrowserSetURLRefusesPayloadWithoutBrowserContext(t *testing.T) {
	t.Parallel()
	h := browserSetURLHost(t, `{"kind":"browser","paneContentID":"bv","version":1,"workspaceTabID":"t1"}`)
	if _, code := runCommand(h, "c1", "browser.set_url", setURLArguments("bv", "https://a.example/")); code != "internal_error" {
		t.Fatal(code)
	}
}

func TestBrowserSetURLReceiptReplay(t *testing.T) {
	t.Parallel()
	h := browserSetURLHost(t, browserRowPayload)
	counter := h.sessionCounter
	first, code := runCommand(h, "c1", "browser.set_url", setURLArguments("bv", "https://b.example/"))
	if code != "" {
		t.Fatal(code)
	}
	second, code := runCommand(h, "c1", "browser.set_url", setURLArguments("bv", "https://b.example/"))
	if code != "" || second.Sequence != first.Sequence || h.sessionCounter != counter+1 {
		t.Fatal(second, first, code)
	}
	if _, code := runCommand(h, "c1", "browser.set_url", setURLArguments("bv", "https://c.example/")); code != "command_id_reused" {
		t.Fatal(code)
	}
}

func TestPaneCreateBrowserSSHPaneIDRoundTripsAndSurvivesSetURL(t *testing.T) {
	t.Parallel()
	h := paneCreateHost(t, false)
	pinSessionIDs(t, h, "B1")

	reply, code := runCommand(h, "c1", "pane.create", browserCreateArguments("t1", `{"url":"http://localhost:3000/","sshPaneID":"ssh1"}`))
	if code != "" || reply.Created["paneID"] != "B1" {
		t.Fatal(reply, code)
	}
	if got := fmt.Sprint(browserContextOf(t, paneRowByID(t, h, "B1").Payload)); got != "map[currentURL:http://localhost:3000/ profileID:default sshPaneID:ssh1]" {
		t.Fatalf("after create: %s", got)
	}
	if _, code := runCommand(h, "c2", "browser.set_url", setURLArguments("B1", "http://localhost:3000/next")); code != "" {
		t.Fatal(code)
	}
	if got := fmt.Sprint(browserContextOf(t, paneRowByID(t, h, "B1").Payload)); got != "map[currentURL:http://localhost:3000/next profileID:default sshPaneID:ssh1]" {
		t.Fatalf("after set_url: %s", got)
	}
}

func TestBrowserUnbindSSH(t *testing.T) {
	t.Parallel()
	h := paneCreateHost(t, false)
	pinSessionIDs(t, h, "B1")
	if _, code := runCommand(h, "c1", "pane.create", browserCreateArguments("t1", `{"url":"http://localhost:3000/","sshPaneID":"ssh1"}`)); code != "" {
		t.Fatal(code)
	}
	unbind := func(id, paneID, want string) {
		t.Helper()
		if _, code := runCommand(h, id, "browser.unbind_ssh", fmt.Sprintf(`{"paneID":%q}`, paneID)); code != want {
			t.Fatalf("%s: got %q, want %q", id, code, want)
		}
	}
	bound := paneRowByID(t, h, "B1")
	counter := h.sessionCounter
	unbind("live", "B1", "")
	if h.sessionCounter != counter || paneRowByID(t, h, "B1").Payload != bound.Payload {
		t.Fatal("a live SSH pane was unbound")
	}

	sessionSQL(t, h, "DELETE FROM session_pane_tabs WHERE id = 'ssh1'")
	unbind("gone", "B1", "")
	batch := lastBatch(t, h, counter)
	if len(batch.Upserts.PaneTabs) != 1 || batch.Upserts.PaneTabs[0].ID != "B1" {
		t.Fatalf("batch %+v", batch)
	}
	// The page goes with the pane, or another Mac would read it as this server's own port.
	want := strings.NewReplacer(`,"sshPaneID":"ssh1"`, "", `"currentURL":"http://localhost:3000/",`, "").Replace(bound.Payload)
	if paneRowByID(t, h, "B1").Payload != want {
		t.Fatalf("payload %s", paneRowByID(t, h, "B1").Payload)
	}
	counter = h.sessionCounter
	unbind("again", "B1", "")
	if h.sessionCounter != counter {
		t.Fatal("unbinding an unbound pane wrote")
	}
	unbind("terminal", "p1", "not_a_browser_pane")
}

func TestPaneCreateBrowserRefusesBadSSHPaneID(t *testing.T) {
	t.Parallel()
	h := paneCreateHost(t, false)
	sessionSQL(t, h, "INSERT INTO session_workspace_tabs (id, window_id, position, payload, updated_at, workspace_id) VALUES ('t-other', 'w1', 1, '{}', 't0', 'ws-other')")
	otherSSH := pcSSHRow("ssh-other", "t-other", 0)
	sessionSQL(t, h, "INSERT INTO session_pane_tabs (id, workspace_tab_id, position, kind, payload, updated_at) VALUES (?, ?, ?, ?, ?, 't0')",
		otherSSH.ID, otherSSH.WorkspaceTabID, *otherSSH.Position, otherSSH.Kind, otherSSH.Payload)

	for _, tc := range []struct{ name, sshPaneID string }{
		{"missing pane", "nope"},
		{"not an ssh pane", "p1"},
		{"other workspace", "ssh-other"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			assertCreateRefused(t, h, browserCreateArguments("t1", `{"url":"http://localhost:3000/","sshPaneID":"`+tc.sshPaneID+`"}`), "invalid_request")
		})
	}
}
