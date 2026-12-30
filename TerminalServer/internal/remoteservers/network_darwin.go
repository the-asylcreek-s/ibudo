package remoteservers

import (
	"syscall"

	routesocket "golang.org/x/net/route"
)

// Interface-scoped defaults (bridge, utun) are always present, so only the
// unscoped default says whether the Mac has a network.
func localNetworkUp() bool {
	rib, err := routesocket.FetchRIB(syscall.AF_UNSPEC, routesocket.RIBTypeRoute, 0)
	if err != nil {
		return true
	}
	messages, err := routesocket.ParseRIB(routesocket.RIBTypeRoute, rib)
	if err != nil {
		return true
	}
	for _, message := range messages {
		m, ok := message.(*routesocket.RouteMessage)
		if !ok || len(m.Addrs) <= syscall.RTAX_DST ||
			m.Flags&(syscall.RTF_UP|syscall.RTF_GATEWAY) != syscall.RTF_UP|syscall.RTF_GATEWAY || m.Flags&syscall.RTF_IFSCOPE != 0 {
			continue
		}
		switch dst := m.Addrs[syscall.RTAX_DST].(type) {
		case *routesocket.Inet4Addr:
			if dst.IP == [4]byte{} {
				return true
			}
		case *routesocket.Inet6Addr:
			if dst.IP == [16]byte{} {
				return true
			}
		}
	}
	return false
}
