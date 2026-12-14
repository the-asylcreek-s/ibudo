package sshprofile

import (
	"context"
	"database/sql"
	"encoding/json"
	"os"
	"testing"
)

func TestSSHProfileFingerprintMatchesNative(t *testing.T) {
	data, err := os.ReadFile(fixturePath(t, "fingerprints.json"))
	if err != nil {
		t.Fatal(err)
	}
	var expected map[string]string
	if err = json.Unmarshal(data, &expected); err != nil {
		t.Fatal(err)
	}
	db, err := sql.Open("sqlite3", "file:"+fixturePath(t, "server.v12.sqlite")+"?mode=ro")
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
		actual, err := ExactFingerprint(context.Background(), tx, id)
		if err != nil {
			t.Fatal(err)
		}
		if actual == nil || *actual != want {
			t.Fatalf("native fingerprint mismatch for %s", id)
		}
	}
}
