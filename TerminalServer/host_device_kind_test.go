package main

import "testing"

func TestDeviceKindForProductName(t *testing.T) {
	for name, want := range map[string]string{
		"MacBook Air (M3)": "laptop",
		"MacBook Pro":      "laptop",
		"iMac Pro":         "desktop",
		"Mac mini (2024)":  "mini",
		"Mac Studio":       "studio",
		"Mac Pro":          "pro",
		"VirtualMac":       "server",
		"":                 "server",
	} {
		if got := deviceKindForProductName(name); got != want {
			t.Errorf("%q: got %q, want %q", name, got, want)
		}
	}
}
