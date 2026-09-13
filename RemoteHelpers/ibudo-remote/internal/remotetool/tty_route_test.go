package remotetool

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"ibudo-remote/internal/ingress"
	"ibudo-remote/internal/remotecwd"
)

func TestTTYRouteRejectsStaleProcessInsecureFilesAndClosedIngress(t *testing.T) {
	t.Setenv("LC_ALL", "C")
	home := t.TempDir()
	raw := "v1." + strings.Repeat("A", 43) + "." + strings.Repeat("A", 22)
	channel, _ := DeriveChannel(raw)
	parsed, _ := remotecwd.ParseChannel(channel)
	entry, err := ingress.Create(socketTemp(t))
	if err != nil {
		t.Fatal(err)
	}
	defer entry.Close()
	os.Mkdir(filepath.Join(home, ".ibudo"), 0700)
	publication, err := remotecwd.Publish(remotecwd.DefaultNamespace(home), parsed.LocatorHex(), entry.Path)
	if err != nil {
		t.Fatal(err)
	}
	defer publication.Close()
	tty := "/dev/null"
	if err := PublishTTYRoute(home, channel, tty, os.Getpid()); err != nil {
		t.Fatal(err)
	}
	t.Setenv("LC_ALL", "en_GB.UTF-8")
	if got, err := channelForTTY(home, tty, os.Getpid()); err != nil || got != channel {
		t.Fatalf("published route unavailable: %v", err)
	}
	path := routePath(home, tty)
	original, _ := os.ReadFile(path)
	var route ttyRoute
	json.Unmarshal(original, &route)
	route.ShellStart = "stale"
	stale, _ := json.Marshal(route)
	os.WriteFile(path, stale, 0600)
	if _, err := channelForTTY(home, tty, os.Getpid()); err == nil {
		t.Fatal("stale process accepted")
	}
	os.WriteFile(path, original, 0600)
	if _, err := channelForTTY(home, tty, 1); err == nil {
		t.Fatal("unrelated client accepted")
	}
	os.Chmod(path, 0644)
	if _, err := channelForTTY(home, tty, os.Getpid()); err == nil {
		t.Fatal("permissive route accepted")
	}
	os.Chmod(path, 0600)
	other := filepath.Join(home, "other")
	os.WriteFile(other, original, 0600)
	os.Remove(path)
	os.Symlink(other, path)
	if _, err := channelForTTY(home, tty, os.Getpid()); err == nil {
		t.Fatal("symlink route accepted")
	}
	os.Remove(path)
	os.WriteFile(path, original, 0600)
	publication.Close()
	if _, err := channelForTTY(home, tty, os.Getpid()); err == nil {
		t.Fatal("closed ingress accepted")
	}
}

func TestProcessStartIsIndependentOfLocale(t *testing.T) {
	t.Setenv("LC_ALL", "C")
	baseline, err := processStart(os.Getpid())
	if err != nil {
		t.Fatal(err)
	}
	t.Setenv("LC_ALL", "en_GB.UTF-8")
	current, err := processStart(os.Getpid())
	if err != nil {
		t.Fatal(err)
	}
	if current != baseline {
		t.Fatalf("process identity changed with locale: %q != %q", current, baseline)
	}
}
