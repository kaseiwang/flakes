package main

import (
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"syscall"
	"time"
)

const (
	groupLink       = 1 << (syscall.RTNLGRP_LINK - 1)
	groupIPv6Ifaddr = 1 << (syscall.RTNLGRP_IPV6_IFADDR - 1)
	attrIfaFlags    = 8 // IFA_FLAGS, which package syscall does not define
)

// interfaceAddrs dumps the IPv6 addresses of the interface named name. The
// index is looked up on every call because pppd recreates ppp0 on reconnect.
func interfaceAddrs(name string) ([]ifAddr, error) {
	ifi, err := net.InterfaceByName(name)
	if err != nil {
		return nil, err
	}
	rib, err := syscall.NetlinkRIB(syscall.RTM_GETADDR, syscall.AF_INET6)
	if err != nil {
		return nil, fmt.Errorf("dump addresses: %w", err)
	}
	msgs, err := syscall.ParseNetlinkMessage(rib)
	if err != nil {
		return nil, fmt.Errorf("parse address dump: %w", err)
	}
	return parseAddrs(msgs, ifi.Index)
}

func parseAddrs(msgs []syscall.NetlinkMessage, index int) ([]ifAddr, error) {
	var out []ifAddr
	for i := range msgs {
		m := &msgs[i]
		switch m.Header.Type {
		case syscall.NLMSG_DONE:
			return out, nil
		case syscall.NLMSG_ERROR:
			return nil, errors.New("address dump returned an error")
		case syscall.RTM_NEWADDR:
		default:
			continue
		}
		d := m.Data
		if len(d) < syscall.SizeofIfAddrmsg {
			return nil, errors.New("short ifaddrmsg")
		}
		family, flags, scope := d[0], d[2], d[3]
		if family != syscall.AF_INET6 || int(binary.NativeEndian.Uint32(d[4:8])) != index {
			continue
		}
		attrs, err := syscall.ParseNetlinkRouteAttr(m)
		if err != nil {
			return nil, fmt.Errorf("parse address attributes: %w", err)
		}
		a := ifAddr{Scope: scope, Flags: uint32(flags), Preferred: ^uint32(0), Valid: ^uint32(0)}
		var local, address []byte
		for _, at := range attrs {
			switch at.Attr.Type {
			case syscall.IFA_LOCAL:
				local = at.Value
			case syscall.IFA_ADDRESS:
				address = at.Value
			case attrIfaFlags:
				if len(at.Value) >= 4 {
					a.Flags = binary.NativeEndian.Uint32(at.Value)
				}
			case syscall.IFA_CACHEINFO:
				if len(at.Value) >= 8 {
					a.Preferred = binary.NativeEndian.Uint32(at.Value[0:4])
					a.Valid = binary.NativeEndian.Uint32(at.Value[4:8])
				}
			}
		}
		// With a peer (ppp's link-local), IFA_LOCAL is ours and IFA_ADDRESS
		// is the peer's. Without one, only IFA_ADDRESS is sent.
		raw := local
		if raw == nil {
			raw = address
		}
		ip, ok := netip.AddrFromSlice(raw)
		if !ok || !ip.Is6() {
			continue
		}
		a.IP = ip
		out = append(out, a)
	}
	return out, nil
}

// subscribe opens an rtnetlink socket joined to the link and IPv6 address
// groups. Both groups are readable without privileges.
func subscribe() (int, error) {
	fd, err := syscall.Socket(syscall.AF_NETLINK, syscall.SOCK_RAW|syscall.SOCK_CLOEXEC, syscall.NETLINK_ROUTE)
	if err != nil {
		return -1, fmt.Errorf("netlink socket: %w", err)
	}
	// Best effort; the fallback rescan covers overruns either way.
	_ = syscall.SetsockoptInt(fd, syscall.SOL_SOCKET, syscall.SO_RCVBUF, 1<<20)
	sa := &syscall.SockaddrNetlink{Family: syscall.AF_NETLINK, Groups: groupLink | groupIPv6Ifaddr}
	if err := syscall.Bind(fd, sa); err != nil {
		syscall.Close(fd)
		return -1, fmt.Errorf("netlink bind: %w", err)
	}
	return fd, nil
}

// keepWatching keeps an rtnetlink subscription open until ctx ends. Each
// successful subscription, the first included, is followed by a wake:
// changes made while no socket was listening are never delivered, so only a
// rescan can catch them. Failures are retried in process with backoff, and
// the periodic rescan keeps running in the meantime. The backoff resets once
// a subscription has stayed up for maxBackoff, so a socket that fails right
// after every subscribe cannot spin.
func keepWatching(ctx context.Context, subscribe func() (int, error), wake func(), logf func(string, ...any), minBackoff, maxBackoff time.Duration) {
	backoff := minBackoff
	failed := false
	for {
		fd, err := subscribe()
		if err == nil {
			if failed {
				logf("netlink subscription restored; rescanning")
			}
			wake()
			start := time.Now()
			err = watch(fd, wake, logf)
			if time.Since(start) >= maxBackoff {
				backoff = minBackoff
			}
		}
		if ctx.Err() != nil {
			return
		}
		failed = true
		logf("%v; resubscribing in %v (periodic rescans continue)", err, backoff)
		select {
		case <-ctx.Done():
			return
		case <-time.After(backoff):
		}
		backoff = min(backoff*2, maxBackoff)
	}
}

// watch reads notifications until the socket fails. Contents are ignored:
// every batch only wakes the loop, which then rescans. An overrun (ENOBUFS)
// means events were lost, which a rescan also repairs.
func watch(fd int, wake func(), logf func(string, ...any)) error {
	defer syscall.Close(fd)
	buf := make([]byte, 1<<16)
	for {
		n, _, err := syscall.Recvfrom(fd, buf, 0)
		switch {
		case err == nil && n == 0:
			return errors.New("netlink receive: empty read")
		case err == nil:
			wake()
		case errors.Is(err, syscall.EINTR):
		case errors.Is(err, syscall.ENOBUFS):
			logf("netlink receive buffer overrun; rescanning")
			wake()
		default:
			return fmt.Errorf("netlink receive: %w", err)
		}
	}
}
