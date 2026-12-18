package sshprofile

import (
	"context"
	"os"
	"path/filepath"
	"reflect"
	"strconv"
	"strings"
	"testing"
)

func writeImportFile(t *testing.T, path, text string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(text), 0600); err != nil {
		t.Fatal(err)
	}
}

func TestSSHImportPreviewListsConcreteAliases(t *testing.T) {
	t.Parallel()
	home := t.TempDir()
	ssh := filepath.Join(home, ".ssh")
	writeImportFile(t, filepath.Join(ssh, "config"), `Include conf.d/*
Include extra.conf
Include $HOME/skipped

Host web1 WEB1
  HostName 10.0.0.1
  User=asyl
  Port 2222
  IdentityFile ~/.ssh/one
  IdentityFile ~/.ssh/two
Host coder.* *.coder
  ProxyCommand coder ssh --stdio %h
Match host db*
  Hostname hidden
  # Host hidden
  Include inside-match
Host db ci
  ProxyJump web1
Host *
  ServerAliveInterval 30
  Include star.conf
Host !bad good
Host Web1
  User later
`)
	writeImportFile(t, filepath.Join(ssh, "conf.d", "10-a.conf"), "Host nested\n  Include deeper.conf\n")
	writeImportFile(t, filepath.Join(ssh, "deeper.conf"), "Host deep\n")
	writeImportFile(t, filepath.Join(ssh, "star.conf"), "Host star\n")
	writeImportFile(t, filepath.Join(ssh, "extra.conf"), "Host extra\n")
	writeImportFile(t, filepath.Join(ssh, "inside-match"), "Host leaked\n")

	preview := PreviewImport(context.Background(), home, map[string]bool{"db": true})
	if preview.RootFailure != "" {
		t.Fatal(preview.RootFailure)
	}
	root := filepath.Join(ssh, "config")
	want := []ImportAlias{
		{Alias: "nested", SourceFile: filepath.Join(ssh, "conf.d", "10-a.conf"), Line: 1},
		{Alias: "extra", SourceFile: filepath.Join(ssh, "extra.conf"), Line: 1},
		{Alias: "web1", SourceFile: root, Line: 5, HostName: "10.0.0.1", User: "asyl", Port: "2222", IdentityFile: "~/.ssh/one"},
		{Alias: "db", SourceFile: root, Line: 17, AlreadyImported: true, ProxyJump: "web1"},
		{Alias: "ci", SourceFile: root, Line: 17, ProxyJump: "web1"},
		{Alias: "star", SourceFile: filepath.Join(ssh, "star.conf"), Line: 1},
		{Alias: "good", SourceFile: root, Line: 22},
	}
	if !reflect.DeepEqual(preview.Aliases, want) {
		t.Fatalf("aliases\n got %+v\nwant %+v", preview.Aliases, want)
	}
}

func TestSSHImportPreviewMissingConfigIsEmpty(t *testing.T) {
	t.Parallel()
	preview := PreviewImport(context.Background(), t.TempDir(), nil)
	if preview.RootFailure != "" || preview.Aliases == nil || len(preview.Aliases) != 0 {
		t.Fatalf("%+v", preview)
	}
}

func TestSSHImportPreviewCapsAliases(t *testing.T) {
	t.Parallel()
	home := t.TempDir()
	var text strings.Builder
	for i := range importMaxAliases + 1 {
		text.WriteString("Host alias-" + strconv.Itoa(i) + "\n")
	}
	writeImportFile(t, filepath.Join(home, ".ssh", "config"), text.String())
	preview := PreviewImport(context.Background(), home, nil)
	if preview.RootFailure != "resource_limit_exceeded" || len(preview.Aliases) != 0 {
		t.Fatalf("%d aliases, failure %q", len(preview.Aliases), preview.RootFailure)
	}
}

func TestSSHImportPreviewRejectsOversizedRootAndCancelsWithoutPartialPreview(t *testing.T) {
	t.Parallel()
	home := t.TempDir()
	path := filepath.Join(home, ".ssh", "config")
	writeImportFile(t, path, "")
	if err := os.Truncate(path, 8*1024*1024+1); err != nil {
		t.Fatal(err)
	}
	preview := PreviewImport(context.Background(), home, nil)
	if preview.RootFailure != "resource_limit_exceeded" || len(preview.Aliases) != 0 {
		t.Fatal("oversized root was partially imported")
	}
	writeImportFile(t, path, "Host accepted\n")
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	preview = PreviewImport(ctx, home, nil)
	if preview.RootFailure != "" || len(preview.Aliases) != 0 {
		t.Fatal("cancelled preview retained results")
	}
}
