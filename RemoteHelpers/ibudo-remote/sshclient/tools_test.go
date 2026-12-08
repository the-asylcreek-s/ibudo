package sshclient

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"

	"ibudo-remote/internal/toolintegration"
)

func TestToolIntegrationPayloadInstallsBundledPlugins(t *testing.T) {
	t.Parallel()
	payload, err := ToolIntegrationPayload("../../../Ibudo/tool-integrations")
	if err != nil {
		t.Fatal(err)
	}
	home := t.TempDir()
	for _, expected := range []string{"installed", "unchanged"} {
		result, err := toolintegration.Install(bytes.NewReader(payload), home)
		if err != nil || result != expected {
			t.Fatal(result, err)
		}
	}
}

func TestToolIntegrationPayloadRejectsSymlinksAndOversizedContents(t *testing.T) {
	t.Parallel()
	for _, symlink := range []bool{true, false} {
		root := t.TempDir()
		for _, name := range []string{"ibudo.nvim", "ibudo-tmux"} {
			if err := os.Mkdir(filepath.Join(root, name), 0700); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(filepath.Join(root, name, "file"), []byte("content"), 0600); err != nil {
				t.Fatal(err)
			}
		}
		extra := filepath.Join(root, "ibudo.nvim", "extra")
		if symlink {
			if err := os.Symlink("file", extra); err != nil {
				t.Fatal(err)
			}
		} else {
			if err := os.WriteFile(extra, make([]byte, 2*1024*1024), 0600); err != nil {
				t.Fatal(err)
			}
		}
		if _, err := ToolIntegrationPayload(root); err == nil {
			t.Fatal("accepted unsafe payload")
		}
	}
}
