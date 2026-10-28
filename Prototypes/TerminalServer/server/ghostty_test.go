package main

import (
	"bytes"
	"testing"
)

func TestSnapshotPreservesPrimaryAcrossAlternateReconnect(t *testing.T) {
	source, err := newEmulator(80, 24, -1)
	if err != nil {
		t.Fatal(err)
	}
	defer source.close()
	source.write([]byte("\x1b[20;1HPRIMARY_SENTINEL\r\n\x1b[?1049h\x1b[2J\x1b[HALTERNATE_SENTINEL"))
	data, err := source.snapshot()
	if err != nil {
		t.Fatal(err)
	}
	restored, err := newEmulator(80, 24, -1)
	if err != nil {
		t.Fatal(err)
	}
	defer restored.close()
	restored.write(data)
	active, err := restored.activeText()
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Contains(active, []byte("ALTERNATE_SENTINEL")) {
		t.Fatal("alternate content lost")
	}
	restored.write([]byte("\x1b[?1049l"))
	primary, err := restored.activeText()
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Contains(primary, []byte("PRIMARY_SENTINEL")) {
		t.Fatal("primary screen lost after reconnect then alternate exit")
	}
}
func TestSnapshotContainsParsedStateNotRawTail(t *testing.T) {
	source, err := newEmulator(80, 24, -1)
	if err != nil {
		t.Fatal(err)
	}
	defer source.close()
	source.write([]byte("ERASED_SENTINEL\r\x1b[2K\x1b[31mVISIBLE_SENTINEL\x1b[0m"))
	data, err := source.snapshot()
	if err != nil {
		t.Fatal(err)
	}
	if bytes.Contains(data, []byte("ERASED_SENTINEL")) {
		t.Fatal("snapshot contains erased bytes")
	}
	if !bytes.Contains(data, []byte("VISIBLE_SENTINEL")) {
		t.Fatal("snapshot lost visible content")
	}
}

func TestSnapshotReplaysWindowTitle(t *testing.T) {
	source, err := newEmulator(80, 24, -1)
	if err != nil {
		t.Fatal(err)
	}
	defer source.close()
	source.write([]byte("\x1b]2;project — editor\x07"))
	snapshot, err := source.snapshot()
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Contains(snapshot, []byte("\x1b]2;project — editor\x07")) {
		t.Fatal("snapshot omitted title")
	}
}
