package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"os"
	"reflect"
	"strings"
	"testing"

	"ibudo-terminal-server/internal/hostapi"
)

func TestSSHProfileReadsMatchNativeCodec(t *testing.T) {
	path := os.Getenv("IBUDO_STORAGE_INTEROP_FIXTURE")
	if path == "" {
		t.Skip("requires native profile fixture")
	}
	data, err := os.ReadFile(path + ".profiles.json")
	if err != nil {
		t.Fatal(err)
	}
	var expected []sshProfileReadResult
	if err = json.Unmarshal(data, &expected); err != nil {
		t.Fatal(err)
	}
	db, err := sql.Open("sqlite3", "file:"+path+"?mode=rw")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	actual, err := listSSHProfiles(context.Background(), db)
	if err != nil {
		t.Fatal(err)
	}
	if len(actual) != len(expected) {
		t.Fatalf("profile count: got %d want %d", len(actual), len(expected))
	}
	for index := range actual {
		if !reflect.DeepEqual(actual[index], expected[index]) {
			actualJSON, _ := json.Marshal(actual[index])
			expectedJSON, _ := json.Marshal(expected[index])
			t.Errorf("native codec row %d differs\nactual %s\nexpected %s", index, actualJSON, expectedJSON)
		}
	}
}

func TestSSHProfileNativeUnicodeSemantics(t *testing.T) {
	// Checked against Foundation CharacterSet and Swift Character on the host.
	for _, value := range []struct {
		r              rune
		control, space bool
	}{
		{'\u0085', true, true}, {'\u00a0', false, true}, {'\u180e', true, false},
		{'\u200b', true, true}, {'\u200c', true, false}, {'\u200d', true, false},
		{'\u2028', false, true}, {'\u2029', false, true}, {'\ufeff', true, false},
	} {
		if sshControl(value.r) != value.control || sshWhitespace(value.r) != value.space {
			t.Fatalf("Foundation mismatch U+%04X", value.r)
		}
	}
	for _, name := range []string{"e\u0301", "é", "漢", "a١", "a1\ufe0f\u20e3"} {
		if reason := validateSSHOptions(sshProfileOptions{SetEnv: []sshEnvironmentAssignment{{name, "value"}}}); reason != "" {
			t.Fatal(name, reason)
		}
	}
	if !sshText(strings.Repeat("e\u0301", 256), 256) {
		t.Fatal("counted scalars instead of graphemes")
	}
}

func TestSSHUUIDRejectsExtraSeparatorsLikeNative(t *testing.T) {
	id := "--111111-2222-3333-4444-555555555555"
	if hostapi.ValidUUID(id) {
		t.Fatal("accepted malformed native UUID")
	}
	result := invalidSSHProfile(id, "invalid_source_identity")
	if result.Invalid == nil || result.Invalid.Value.ProfileID != nil {
		t.Fatal("malformed ID must remain unaddressable")
	}
}

func TestSSHIndividualProfileReadsMatchNativeCodec(t *testing.T) {
	path := os.Getenv("IBUDO_STORAGE_INTEROP_FIXTURE")
	if path == "" {
		t.Skip("requires native individual profile fixture")
	}
	data, err := os.ReadFile(path + ".individual-profiles.json")
	if err != nil {
		t.Fatal(err)
	}
	var expected map[string]sshProfileReadResult
	if err = json.Unmarshal(data, &expected); err != nil {
		t.Fatal(err)
	}
	db, err := sql.Open("sqlite3", "file:"+path+"?mode=ro")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	tx, err := db.BeginTx(context.Background(), &sql.TxOptions{ReadOnly: true})
	if err != nil {
		t.Fatal(err)
	}
	defer tx.Rollback()
	for id, want := range expected {
		actual, err := readSSHProfile(context.Background(), tx, id)
		if err != nil {
			t.Fatal(err)
		}
		if actual == nil || !reflect.DeepEqual(*actual, want) {
			actualJSON, _ := json.Marshal(actual)
			expectedJSON, _ := json.Marshal(want)
			t.Errorf("native individual codec %s differs\nactual %s\nexpected %s", id, actualJSON, expectedJSON)
		}
	}
}
