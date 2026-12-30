package network

import (
	"net"
	"net/netip"
	"regexp"
	"slices"
	"strings"

	"ibudo-terminal-server/internal/hostapi"
)

// An allow list, so that bridges and virtual machine networks need not be named.
var (
	hardwareName = regexp.MustCompile(`^en[0-9]+$`)
	tunnelName   = regexp.MustCompile(`^(utun|tun|wg)[0-9]+$`)
)

type netInterface struct {
	name      string
	flags     net.Flags
	addresses []netip.Addr
}

func systemInterfaces() []netInterface {
	// What cannot be read is not listed.
	found, _ := net.Interfaces()
	interfaces := make([]netInterface, len(found))
	for i, entry := range found {
		interfaces[i] = netInterface{name: entry.Name, flags: entry.Flags}
		addresses, _ := entry.Addrs()
		for _, address := range addresses {
			if prefix, ok := address.(*net.IPNet); ok {
				if ip, ok := netip.AddrFromSlice(prefix.IP); ok {
					interfaces[i].addresses = append(interfaces[i].addresses, ip.Unmap())
				}
			}
		}
	}
	return interfaces
}

// listedAddresses is where other devices can reach this machine.
func listedAddresses(interfaces []netInterface) []hostapi.NetworkAddress {
	listed := []hostapi.NetworkAddress{}
	for _, entry := range interfaces {
		if entry.flags&net.FlagUp == 0 || !hardwareName.MatchString(entry.name) && !tunnelName.MatchString(entry.name) {
			continue
		}
		for _, address := range entry.addresses {
			// No IPv6: these Macs have private IPv4 wherever they have private IPv6, and macOS changes some IPv6 addresses often.
			if address.Is4() && !address.IsLoopback() && PrivateAddress(address) {
				listed = append(listed, hostapi.NetworkAddress{Address: address.String(), Kind: addressKind(entry.name, address)})
			}
		}
	}
	// "lan" sorts before "vpn", and each kind keeps the system's order.
	slices.SortStableFunc(listed, func(a, b hostapi.NetworkAddress) int { return strings.Compare(a.Kind, b.Kind) })
	return listed
}

func addressKind(name string, address netip.Addr) string {
	if tunnelName.MatchString(name) || sharedRange.Contains(address) {
		return "vpn"
	}
	return "lan"
}

// route is the kind of the local addresses that streams came in on: "lan" if any is, and ""
// if none is on an interface other than loopback.
func route(interfaces []netInterface, locals []netip.Addr) string {
	found := ""
	for _, local := range locals {
		// Interface addresses carry neither the IPv4-in-IPv6 form nor a zone.
		local = local.Unmap().WithZone("")
		if local.IsLoopback() {
			continue
		}
		for _, entry := range interfaces {
			if slices.Contains(entry.addresses, local) {
				if found = addressKind(entry.name, local); found == "lan" {
					return found
				}
			}
		}
	}
	return found
}
