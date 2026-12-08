package files

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestHostFilesWatchReplaysBetweenConnections(t *testing.T) {
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	value, code := Wait(context.Background(), root, 0)
	if code != "" {
		t.Fatal(code)
	}
	data, _ := json.Marshal(value)
	var baseline struct{ After uint64 }
	_ = json.Unmarshal(data, &baseline)
	if baseline.After == 0 {
		t.Fatal("missing OS cursor")
	}
	for {
		ctx, cancel := context.WithTimeout(t.Context(), 500*time.Millisecond)
		value, code := Wait(ctx, root, baseline.After)
		cancel()
		if code == "cancelled" {
			break
		}
		data, _ := json.Marshal(value)
		var next struct{ After uint64 }
		if err := json.Unmarshal(data, &next); code != "" || err != nil || next.After <= baseline.After {
			t.Fatalf("drain: %s %s (%v)", data, code, err)
		}
		baseline.After = next.After
	}
	if err := os.WriteFile(filepath.Join(root, "changed"), []byte("change"), 0600); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	value, code = Wait(ctx, root, baseline.After)
	if code != "" {
		t.Fatal(code)
	}
	data, _ = json.Marshal(value)
	var next struct {
		After       uint64
		Changed     bool
		Directories []string
	}
	_ = json.Unmarshal(data, &next)
	if !next.Changed || next.After < baseline.After {
		t.Fatalf("%s", data)
	}
	if next.Directories != nil {
		t.Fatalf("git watch does not need listing directories: %s", data)
	}
}
