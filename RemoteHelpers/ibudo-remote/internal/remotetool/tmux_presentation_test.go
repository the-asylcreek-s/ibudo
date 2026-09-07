package remotetool

import (
	"strings"
	"testing"
)

func TestTmuxTargetsMatchLocalScopeAndTwoLineLabels(t *testing.T) {
	rows := strings.Join([]string{
		"$2\t@8\t%9\tother\tforeign\t0\t0\tForeign title",
		"$1\t@1\t%1\twork\teditor\t0\t0\tEditor title",
		"$1\t@1\t%2\twork\teditor\t0\t1\t",
		"$1\t@2\t%3\twork\tlogs\t1\t0\tHidden pane",
	}, "\n")
	targets := tmuxTargets(rows, &Tmux{SessionID: "$1", WindowID: "@1", PaneID: "%1"})
	want := []Target{
		{Kind: "session", ID: "$2", Name: "other", Subtitle: "Session"},
		{Kind: "session", ID: "$1", Name: "work", Subtitle: "Current session"},
		{Kind: "window", ID: "@1", Name: "editor", Subtitle: "Current window"},
		{Kind: "window", ID: "@2", Name: "logs", Subtitle: "Window 1"},
		{Kind: "pane", ID: "%1", Name: "Editor title", Subtitle: "Current pane in editor"},
		{Kind: "pane", ID: "%2", Name: "Pane 1", Subtitle: "Pane 1 in editor"},
	}
	if len(targets) != len(want) {
		t.Fatalf("got %d targets, want %d", len(targets), len(want))
	}
	for i := range want {
		if targets[i] != want[i] {
			t.Errorf("target %d: got %#v want %#v", i, targets[i], want[i])
		}
	}
}

func TestTmuxTargetLabelsTrimFallbackAndStayBounded(t *testing.T) {
	rows := "$1\t@1\t%1\t work \t \t2\t3\t \n$1\t@1\t%2\t work \t \t2\t4\t" + strings.Repeat("界", 100)
	targets := tmuxTargets(rows, &Tmux{SessionID: "$1", WindowID: "@1", PaneID: "%1"})
	if targets[0].Name != "work" || targets[1].Name != "Window 2" || targets[2].Name != "Pane 3" {
		t.Fatalf("unexpected fallback labels: %#v", targets)
	}
	if targets[2].Subtitle != "Current pane" {
		t.Fatalf("empty window name leaked into subtitle: %q", targets[2].Subtitle)
	}
	for _, target := range targets {
		if !text(target.Name) || !text(target.Subtitle) || len(target.Name) > 64 {
			t.Fatalf("invalid label: %#v", target)
		}
	}
}

func TestTmuxTargetSubtitleValidationRejectsControlsAndOverflow(t *testing.T) {
	for _, subtitle := range []string{"bad\nsubtitle", strings.Repeat("x", 257)} {
		r := Request{Address: Address{ToolKind: "tmux"}, Tmux: &Tmux{ServerID: "server", SessionID: "$1", WindowID: "@1", PaneID: "%1",
			Targets: []Target{{Kind: "pane", ID: "%1", Name: "Editor", Subtitle: subtitle}}}}
		if validateContext(r) == nil {
			t.Fatalf("accepted invalid subtitle")
		}
	}
}
