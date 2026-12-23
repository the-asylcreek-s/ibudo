package portscan

import (
	"net/netip"
	"strconv"
	"strings"
)

// parseLsof reads `lsof -Fpcnt` output: p and c describe a process, then each of its files starts
// with f and has a t and an n.
func parseLsof(output []byte) Result {
	found := rows{}
	pid, command, ipv6 := 0, "", false
	for _, line := range strings.Split(string(output), "\n") {
		if line == "" {
			continue
		}
		value := line[1:]
		switch line[0] {
		case 'p':
			pid, _ = strconv.Atoi(value)
			command = ""
		case 'c':
			command = value
		case 'f':
			ipv6 = false
		case 't':
			ipv6 = value == "IPv6"
		case 'n':
			if wildcard, ok := strings.CutPrefix(value, "*:"); ok {
				if port, err := strconv.ParseUint(wildcard, 10, 16); err == nil && port > 0 {
					found.add(int(port), pid, command, Address{Address: "*", IPv6: ipv6})
				}
			} else if endpoint, err := netip.ParseAddrPort(value); err == nil && endpoint.Port() > 0 {
				found.add(int(endpoint.Port()), pid, command, ipAddress(endpoint.Addr()))
			}
		}
	}
	return found.result()
}
