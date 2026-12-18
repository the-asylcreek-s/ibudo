package remoteservers

import (
	"syscall"

	"golang.org/x/net/route"
)

// syscall has no RTF_IFSCOPE. Interface-scoped defaults (bridge, utun) are always
// present, so only the unscoped default says whether the Mac has a network.
const rtfIfScope = 0x1000000

func localNetworkUp() bool {
	rib, err := route.FetchRIB(syscall.AF_UNSPEC, route.RIBTypeRoute, 0)
	if err != nil {
		return true
	}
	messages, err := route.ParseRIB(route.RIBTypeRoute, rib)
	if err != nil {
		return true
	}
	for _, message := range messages {
		m, ok := message.(*route.RouteMessage)
		if !ok || len(m.Addrs) <= syscall.RTAX_DST ||
			m.Flags&(syscall.RTF_UP|syscall.RTF_GATEWAY) != syscall.RTF_UP|syscall.RTF_GATEWAY || m.Flags&rtfIfScope != 0 {
			continue
		}
		switch dst := m.Addrs[syscall.RTAX_DST].(type) {
		case *route.Inet4Addr:
			if dst.IP == [4]byte{} {
				return true
			}
		case *route.Inet6Addr:
			if dst.IP == [16]byte{} {
				return true
			}
		}
	}
	return false
}
