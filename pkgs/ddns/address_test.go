package main

import (
	"net/netip"
	"syscall"
	"testing"
)

const forever = ^uint32(0)

func global(ip string, preferred uint32) ifAddr {
	return ifAddr{IP: netip.MustParseAddr(ip), Preferred: preferred, Valid: forever}
}

func TestUsable(t *testing.T) {
	ok := global("2408:8206:18d0:f06::1", 172559)
	if !usable(ok) {
		t.Fatal("plain SLAAC address must be usable")
	}
	mut := func(f func(*ifAddr)) ifAddr { a := ok; f(&a); return a }
	for name, a := range map[string]ifAddr{
		"link-local":  mut(func(a *ifAddr) { a.IP = netip.MustParseAddr("fe80::1") }),
		"ula":         mut(func(a *ifAddr) { a.IP = netip.MustParseAddr("fdcd:ad38:cdc5:1::2") }),
		"ipv4":        mut(func(a *ifAddr) { a.IP = netip.MustParseAddr("10.0.0.1") }),
		"v4-mapped":   mut(func(a *ifAddr) { a.IP = netip.MustParseAddr("::ffff:1.2.3.4") }),
		"scope link":  mut(func(a *ifAddr) { a.Scope = syscall.RT_SCOPE_LINK }),
		"tentative":   mut(func(a *ifAddr) { a.Flags = syscall.IFA_F_TENTATIVE }),
		"dadfailed":   mut(func(a *ifAddr) { a.Flags = syscall.IFA_F_DADFAILED }),
		"deprecated":  mut(func(a *ifAddr) { a.Flags = syscall.IFA_F_DEPRECATED }),
		"temporary":   mut(func(a *ifAddr) { a.Flags = syscall.IFA_F_TEMPORARY }),
		"preferred 0": mut(func(a *ifAddr) { a.Preferred = 0 }),
	} {
		if usable(a) {
			t.Errorf("%s: must not be usable", name)
		}
	}
	// networkd's SLAAC address carries mngtmpaddr|noprefixroute; both are fine.
	if !usable(mut(func(a *ifAddr) { a.Flags = 0x100 | 0x200 })) {
		t.Error("mngtmpaddr/noprefixroute must stay usable")
	}
}

func TestPickAddress(t *testing.T) {
	old := global("2408:8206:18d0:29d9::1", 1000)
	newer := global("2408:8206:18d0:f06::1", 172559)
	deprecatedOld := old
	deprecatedOld.Flags = syscall.IFA_F_DEPRECATED
	linkLocal := ifAddr{IP: netip.MustParseAddr("fe80::1"), Scope: syscall.RT_SCOPE_LINK, Preferred: forever}

	cases := []struct {
		name      string
		addrs     []ifAddr
		published string
		want      string
	}{
		{"nothing usable", []ifAddr{linkLocal}, "", ""},
		{"empty", nil, "2408:8206:18d0:29d9::1", ""},
		{"single address", []ifAddr{linkLocal, newer}, "", newer.IP.String()},
		{"keeps the published address while usable", []ifAddr{newer, old}, old.IP.String(), old.IP.String()},
		{"moves off a deprecated address", []ifAddr{deprecatedOld, newer}, old.IP.String(), newer.IP.String()},
		{"moves when the published address is gone", []ifAddr{newer}, old.IP.String(), newer.IP.String()},
		{"longest preferred lifetime wins", []ifAddr{old, newer}, "", newer.IP.String()},
		{"tie goes to the lowest address", []ifAddr{global("2001:db8::b", 5), global("2001:db8::a", 5)}, "", "2001:db8::a"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			var pub netip.Addr
			if c.published != "" {
				pub = netip.MustParseAddr(c.published)
			}
			got, ok := pickAddress(c.addrs, pub)
			if c.want == "" {
				if ok {
					t.Fatalf("got %v, want nothing", got)
				}
				return
			}
			if !ok || got.String() != c.want {
				t.Fatalf("got %v (%v), want %v", got, ok, c.want)
			}
		})
	}
}
