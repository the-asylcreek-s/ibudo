package remotetool

import (
	"ibudo-remote/internal/ingress"
	"ibudo-remote/internal/remotecwd"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestChannelFileIsPrivateBoundedAndDiesWithIngress(t *testing.T) {
	s, r := fixture(t)
	_ = r
	s.mu.Lock()
	channel := s.channel
	s.mu.Unlock()
	home := t.TempDir()
	if err := os.Mkdir(filepath.Join(home, ".ibudo"), 0700); err != nil {
		t.Fatal(err)
	}
	base := socketTemp(t)
	entry, err := ingress.Create(base)
	if err != nil {
		t.Fatal(err)
	}
	defer entry.Close()
	publication, err := remotecwd.Publish(remotecwd.DefaultNamespace(home), channel.LocatorHex(), entry.Path)
	if err != nil {
		t.Fatal(err)
	}
	defer publication.Close()
	raw := "v1." + strings.Repeat("A", 43) + "." + strings.Repeat("A", 22)
	derived, _ := DeriveChannel(raw)
	file, err := PublishChannelFile(home, derived)
	if err != nil {
		t.Fatal(err)
	}
	t.Setenv("IBUDO_REMOTE_TOOL_CHANNEL", "")
	t.Setenv("IBUDO_REMOTE_TOOL_CHANNEL_FILE", file)
	if value, err := ChannelFromEnvironment(home); err != nil || value != derived {
		t.Fatal("private channel unavailable")
	}
	os.Chmod(file, 0644)
	if _, err := ChannelFromEnvironment(home); err == nil {
		t.Fatal("permissive channel accepted")
	}
	os.Chmod(file, 0600)
	os.WriteFile(file, []byte(strings.Repeat("x", 100000)), 0600)
	if _, err := ChannelFromEnvironment(home); err == nil {
		t.Fatal("oversized channel accepted")
	}
	if _, err := PublishChannelFile(home, derived); err == nil {
		t.Fatal("oversized channel reused")
	}
	os.Remove(file)
	other := filepath.Join(home, "other")
	os.WriteFile(other, []byte(derived), 0600)
	os.Symlink(other, file)
	if _, err := ChannelFromEnvironment(home); err == nil {
		t.Fatal("symlink channel accepted")
	}
	if err := entry.Close(); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(file); !os.IsNotExist(err) {
		t.Fatal("channel survived teardown")
	}
}
