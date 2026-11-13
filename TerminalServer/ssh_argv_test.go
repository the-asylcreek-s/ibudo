package main

import (
	"encoding/json"
	"os"
	"reflect"
	"testing"
)

func TestSSHArgumentsMatchNativeBuilder(t *testing.T) {
	path := os.Getenv("IBUDO_STORAGE_INTEROP_FIXTURE")
	if path == "" {
		t.Skip("requires native launch fixtures")
	}
	data, err := os.ReadFile(path + ".launches.json")
	if err != nil {
		t.Fatal(err)
	}
	var fixtures []struct {
		Profile   sshProfile `json:"profile"`
		Arguments []string   `json:"arguments"`
	}
	if err = json.Unmarshal(data, &fixtures); err != nil {
		t.Fatal(err)
	}
	for _, fixture := range fixtures {
		args, err := sshProfileArguments(fixture.Profile)
		if err != nil {
			t.Fatal(err)
		}
		if !reflect.DeepEqual(args, fixture.Arguments) {
			t.Fatalf("argv mismatch\n got %#v\nwant %#v", args, fixture.Arguments)
		}
	}
}

func TestSSHArgumentsRejectOptionLikeHost(t *testing.T) {
	for _, address := range []string{"", "-F", " host", "host\x00", "\u200bhost", "host\u200b"} {
		if _, err := sshProfileArguments(sshProfile{Address: address}); err == nil {
			t.Fatal("accepted invalid address")
		}
	}
}
