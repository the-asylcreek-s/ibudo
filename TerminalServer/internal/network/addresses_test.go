package network

import (
	"fmt"
	"net"
	"net/netip"
	"slices"
	"testing"

	"ibudo-terminal-server/internal/hostapi"
)

func up(name string, addresses ...string) netInterface {
	entry := netInterface{name: name, flags: net.FlagUp}
	for _, address := range addresses {
		entry.addresses = append(entry.addresses, netip.MustParseAddr(address))
	}
	return entry
}

// A Mac with OrbStack and NetBird.
func meshMac() []netInterface {
	interfaces := []netInterface{
		up("lo0", "127.0.0.1", "::1"),
		up("en0", "10.0.10.10"),
		up("en1", "10.10.10.111", "fd00:1::111", "fe80::111"),
		up("utun100", "100.67.201.66", "fd00:2::66"),
		up("bridge100", "192.168.139.3", "fd00:3::1"),
	}
	for i := 1; i < 9; i++ {
		interfaces = append(interfaces, up(fmt.Sprintf("bridge10%d", i), fmt.Sprintf("192.168.%d.3", 140+i)))
	}
	return interfaces
}

func TestListedAddresses(t *testing.T) {
	t.Parallel()
	down := up("en2", "10.0.0.2")
	down.flags = 0
	lan := func(address string) hostapi.NetworkAddress {
		return hostapi.NetworkAddress{Address: address, Kind: "lan"}
	}
	vpn := func(address string) hostapi.NetworkAddress {
		return hostapi.NetworkAddress{Address: address, Kind: "vpn"}
	}
	for name, test := range map[string]struct {
		interfaces []netInterface
		want       []hostapi.NetworkAddress
	}{
		"OrbStack and NetBird": {meshMac(), []hostapi.NetworkAddress{lan("10.0.10.10"), lan("10.10.10.111"), vpn("100.67.201.66")}},
		"lan first, else the system's order": {
			[]netInterface{up("utun4", "10.9.0.1"), up("en5", "192.168.1.2"), up("wg0", "10.8.0.2"), up("tun1", "10.7.0.2"), up("en0", "172.16.0.2"), up("en7", "100.100.0.1")},
			[]hostapi.NetworkAddress{lan("192.168.1.2"), lan("172.16.0.2"), vpn("10.9.0.1"), vpn("10.8.0.2"), vpn("10.7.0.2"), vpn("100.100.0.1")},
		},
		"nothing to list": {
			[]netInterface{
				down, up("en0", "8.8.8.8", "169.254.3.4", "127.0.0.2"), up("awdl0", "10.0.0.3"), up("llw0", "10.0.0.4"),
				up("anpi0", "10.0.0.5"), up("ap1", "10.0.0.6"), up("vmenet0", "10.0.0.7"), up("enrollment", "10.0.0.8"),
			},
			[]hostapi.NetworkAddress{},
		},
	} {
		// A nil list would be sent as null.
		if got := listedAddresses(test.interfaces); got == nil || !slices.Equal(got, test.want) {
			t.Errorf("%s: %v", name, got)
		}
	}
}

func TestActiveAddress(t *testing.T) {
	t.Parallel()
	for _, test := range []struct {
		interfaces   []netInterface
		active, want string
	}{
		{meshMac(), "en0", "10.0.10.10"},
		{meshMac(), "en1", "10.10.10.111"},
		{meshMac(), "utun100", "100.67.201.66"},
		{meshMac(), "bridge100", "10.0.10.10"},
		{meshMac(), "", "10.0.10.10"},
		{[]netInterface{up("en0", "fd00:1::111")}, "en0", ""},
	} {
		if got := activeAddress(test.interfaces, test.active); got != test.want {
			t.Errorf("%s: %q", test.active, got)
		}
	}
}

func TestInterfaceTo(t *testing.T) {
	for _, target := range []string{"127.0.0.1", "::1"} {
		if got := interfaceTo(target); got != "lo0" {
			t.Errorf("%s leaves by %q", target, got)
		}
	}
}

func TestRoute(t *testing.T) {
	t.Parallel()
	for name, test := range map[string]struct {
		locals []string
		want   string
	}{
		"not connected":          {nil, ""},
		"local network":          {[]string{"10.0.10.10"}, "lan"},
		"VPN":                    {[]string{"100.67.201.66"}, "vpn"},
		"one of each":            {[]string{"100.67.201.66", "10.10.10.111", "100.67.201.66"}, "lan"},
		"IPv4 in IPv6":           {[]string{"::ffff:100.67.201.66"}, "vpn"},
		"IPv6 on a local net":    {[]string{"fd00:1::111"}, "lan"},
		"IPv6 on a tunnel":       {[]string{"fd00:2::66"}, "vpn"},
		"link-local with a zone": {[]string{"fe80::111%en1"}, "lan"},
		"a bridge":               {[]string{"192.168.139.3"}, "lan"},
		"loopback":               {[]string{"127.0.0.1", "::1"}, ""},
		"gone":                   {[]string{"10.0.10.99"}, ""},
	} {
		var locals []netip.Addr
		for _, local := range test.locals {
			locals = append(locals, netip.MustParseAddr(local))
		}
		if got := route(meshMac(), locals); got != test.want {
			t.Errorf("%s: %q", name, got)
		}
	}
}

func TestStatusSaysWhereToConnect(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	writeAccess(t, dir, true)
	server, changes := openTest(t, dir)
	drain := func() {
		for len(changes) > 0 {
			<-changes
		}
	}
	server.interfaces = meshMac
	server.Start()
	drain()
	if got := server.Status(); len(got.Addresses) != 3 || got.Devices[0].Route != "" {
		t.Fatalf("%+v", got)
	}

	// No test can come in on these addresses, so the streams are made up.
	var streams []*Conn
	for _, step := range []struct {
		local, route string
		changed      int
	}{{"100.67.201.66", "vpn", 1}, {"100.67.201.66", "vpn", 0}, {"10.0.10.10", "lan", 1}} {
		conn := &Conn{socket: &fakeConn{local: net.ParseIP(step.local)}}
		streams = append(streams, conn)
		if !server.attach(testDevice, testSecret, conn) {
			t.Fatal("refused")
		}
		if device := server.Status().Devices[0]; device.Route != step.route || len(changes) != step.changed {
			t.Fatalf("%+v, %d changes", device, len(changes))
		}
		drain()
	}
	server.detach(testDevice, streams[0])
	if len(changes) != 0 {
		t.Fatal("one of two VPN streams ended, and the route was reported as changed")
	}
	server.detach(testDevice, streams[2])
	if device := server.Status().Devices[0]; device.Route != "vpn" || len(changes) != 1 {
		t.Fatalf("%+v, %d changes", device, len(changes))
	}

	if err := server.SetEnabled(false); err != nil {
		t.Fatal(err)
	}
	if got := server.Status(); got.Addresses == nil || len(got.Addresses) != 0 || got.Devices[0].Route != "" {
		t.Fatalf("%+v", got)
	}
}
