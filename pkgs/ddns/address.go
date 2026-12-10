package main

import (
	"net/netip"
	"syscall"
)

// ifAddr is one IPv6 address as reported by an RTM_GETADDR dump.
type ifAddr struct {
	IP        netip.Addr
	Scope     uint8
	Flags     uint32
	Preferred uint32 // seconds left; 0xffffffff means forever
	Valid     uint32
}

const unusableFlags = syscall.IFA_F_TENTATIVE | syscall.IFA_F_DADFAILED |
	syscall.IFA_F_DEPRECATED | syscall.IFA_F_TEMPORARY

// usable reports whether a is a stable, global, currently preferred address.
func usable(a ifAddr) bool {
	ip := a.IP
	return ip.Is6() && !ip.Is4In6() && ip.IsGlobalUnicast() && !ip.IsPrivate() &&
		a.Scope == syscall.RT_SCOPE_UNIVERSE &&
		a.Flags&unusableFlags == 0 && a.Preferred > 0
}

// pickAddress returns the address the record should point to.
//
// The published address is kept while it is still usable, so two valid
// addresses never make the record flap. Otherwise the address with the
// longest preferred lifetime wins, with the lowest address breaking ties.
func pickAddress(addrs []ifAddr, published netip.Addr) (netip.Addr, bool) {
	var best ifAddr
	found := false
	for _, a := range addrs {
		if !usable(a) {
			continue
		}
		if published.IsValid() && a.IP == published {
			return a.IP, true
		}
		if !found || a.Preferred > best.Preferred ||
			(a.Preferred == best.Preferred && a.IP.Less(best.IP)) {
			best, found = a, true
		}
	}
	return best.IP, found
}
