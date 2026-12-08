package server

import (
	"bytes"
	"encoding/json"
	"os"
	"testing"

	"ibudo-terminal-server/internal/vt"
)

func TestConfigureUpdatesAttachedCursorWithoutReplacingProcess(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	a, err := loadAppearance("../../testdata/appearance/appearance.json")
	if err != nil {
		t.Fatal(err)
	}
	first, second := connectTest(t, s), connectTest(t, s)
	attach := request{Op: "attach", Backend: "ghostty", TerminalID: "cursor", Appearance: a}
	first.send(t, attach)
	before := first.kind(t, "snapshot")
	second.send(t, attach)
	second.kind(t, "snapshot")
	a.Colors["cursor-color"] = "cell-foreground"
	first.send(t, request{Op: "configure", Appearance: a})
	for _, c := range []*wireClient{first, second} {
		update := c.until(t, func(e event) bool { return e.Type == "output" && bytes.Contains(e.Data, []byte("\x1b]112\a")) })
		if update.PID != before.PID || update.Sequence <= before.Sequence {
			t.Fatalf("configuration update lost identity/order: %+v", update)
		}
	}
}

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
