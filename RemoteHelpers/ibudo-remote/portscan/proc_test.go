package portscan

import (
	"net/netip"
	"testing"
)

// The rows are as a little-endian Linux host prints them.
func TestProcTCPRowsDecode(t *testing.T) {
	const tail = " 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 4242 1 0000000000000000"
	const tail6 = " 00000000000000000000000000000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 4242 1"
	for _, tc := range []struct{ name, row, address string }{
		{"IPv4", "  0: 0100007F:0BB8" + tail, "127.0.0.1"},
		{"IPv4 wildcard", "  1: 00000000:0BB8" + tail, "0.0.0.0"},
		{"IPv6", "  2: 00000000000000000000000001000000:0BB8" + tail6, "::1"},
		{"IPv6 wildcard", "  3: 00000000000000000000000000000000:0BB8" + tail6, "::"},
		{"IPv4-mapped", "  4: 0000000000000000FFFF00000100007F:0BB8" + tail6, "::ffff:127.0.0.1"},
	} {
		got, ok := parseProcTCPRow(tc.row)
		want := procSocket{port: 3000, address: netip.MustParseAddr(tc.address), uid: 1000, inode: 4242}
		if !ok || got != want {
			t.Errorf("%s: got %+v, %v", tc.name, got, ok)
		}
	}
	for name, row := range map[string]string{
		"header":      "  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode",
		"established": "  5: 0100007F:0BB8 0100007F:D000 01 00000000:00000000 00:00000000 00000000  1000        0 4243 1",
	} {
		if got, ok := parseProcTCPRow(row); ok {
			t.Errorf("%s: parsed %+v", name, got)
		}
	}
}
