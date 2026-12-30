package network

import (
	"context"
	"net"
	"net/netip"
	"os/exec"
	"regexp"
	"slices"
	"strings"
	"time"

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

// activeAddress is the listed address of the interface called active, else the first listed
// one, else "".
func activeAddress(interfaces []netInterface, active string) string {
	chosen := slices.DeleteFunc(slices.Clone(interfaces), func(entry netInterface) bool { return entry.name != active })
	listed := append(listedAddresses(chosen), listedAddresses(interfaces)...)
	if len(listed) == 0 {
		return ""
	}
	return listed[0].Address
}

// interfaceTo is the interface that traffic to target leaves by, or "". target is an IP or "default".
func interfaceTo(target string) string {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	arguments := []string{"-n", "get", target}
	if strings.Contains(target, ":") {
		arguments = []string{"-n", "get", "-inet6", target}
	}
	output, _ := exec.CommandContext(ctx, "/sbin/route", arguments...).Output()
	_, after, _ := strings.Cut(string(output), "interface: ")
	name, _, _ := strings.Cut(after, "\n")
	return name
}

// Tunnelled reports whether this machine reaches address through a VPN, which can also carry
// the addresses of a home network.
func Tunnelled(address netip.Addr) bool {
	return tunnelName.MatchString(interfaceTo(address.String()))
}

func addressKind(name string, address netip.Addr) string {
	if tunnelName.MatchString(name) || sharedRange.Contains(address) {
		return "vpn"
	}
	return "lan"
}

// AddressKind is the kind of an address of another machine, about which no interface name is known.
func AddressKind(address netip.Addr) string {
	return addressKind("", address.Unmap())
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
