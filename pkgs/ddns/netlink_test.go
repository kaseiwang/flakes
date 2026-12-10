package main

import (
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"net/netip"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"testing"
	"time"
)

func rtattr(typ uint16, val []byte) []byte {
	n := syscall.SizeofRtAttr + len(val)
	b := make([]byte, (n+3)&^3)
	binary.NativeEndian.PutUint16(b[0:2], uint16(n))
	binary.NativeEndian.PutUint16(b[2:4], typ)
	copy(b[4:], val)
	return b
}

func u32(vs ...uint32) []byte {
	b := make([]byte, 4*len(vs))
	for i, v := range vs {
		binary.NativeEndian.PutUint32(b[4*i:], v)
	}
	return b
}

func addrMsg(family, flags, scope uint8, index uint32, attrs ...[]byte) syscall.NetlinkMessage {
	d := []byte{family, 64, flags, scope}
	d = append(d, u32(index)...)
	for _, a := range attrs {
		d = append(d, a...)
	}
	return syscall.NetlinkMessage{Header: syscall.NlMsghdr{Type: syscall.RTM_NEWADDR}, Data: d}
}

func ip16(s string) []byte { a := netip.MustParseAddr(s).As16(); return a[:] }

func TestParseAddrs(t *testing.T) {
	msgs := []syscall.NetlinkMessage{
		// Global SLAAC address: IFA_ADDRESS only, 32-bit flags in IFA_FLAGS.
		addrMsg(syscall.AF_INET6, 0, syscall.RT_SCOPE_UNIVERSE, 15,
			rtattr(syscall.IFA_ADDRESS, ip16("2408:8206:18d0:f06::1")),
			rtattr(syscall.IFA_CACHEINFO, u32(172559, 258959, 0, 0)),
			rtattr(attrIfaFlags, u32(0x300|syscall.IFA_F_DEPRECATED))),
		// ppp link-local with a peer: IFA_LOCAL is ours, IFA_ADDRESS the peer's.
		addrMsg(syscall.AF_INET6, syscall.IFA_F_NODAD, syscall.RT_SCOPE_LINK, 15,
			rtattr(syscall.IFA_ADDRESS, ip16("fe80::c60d:96ff:fe3f:e93e")),
			rtattr(syscall.IFA_LOCAL, ip16("fe80::f92b:10b1:3700:e5d"))),
		// Another interface: skipped.
		addrMsg(syscall.AF_INET6, 0, syscall.RT_SCOPE_UNIVERSE, 3,
			rtattr(syscall.IFA_ADDRESS, ip16("2001:db8::99"))),
		{Header: syscall.NlMsghdr{Type: syscall.NLMSG_DONE}},
		// After DONE: ignored.
		addrMsg(syscall.AF_INET6, 0, syscall.RT_SCOPE_UNIVERSE, 15,
			rtattr(syscall.IFA_ADDRESS, ip16("2001:db8::98"))),
	}
	got, err := parseAddrs(msgs, 15)
	if err != nil {
		t.Fatal(err)
	}
	if len(got) != 2 {
		t.Fatalf("got %d addresses: %+v", len(got), got)
	}
	g := got[0]
	if g.IP.String() != "2408:8206:18d0:f06::1" || g.Preferred != 172559 || g.Valid != 258959 ||
		g.Flags != 0x300|syscall.IFA_F_DEPRECATED || g.Scope != syscall.RT_SCOPE_UNIVERSE {
		t.Fatalf("global address parsed as %+v", g)
	}
	ll := got[1]
	if ll.IP.String() != "fe80::f92b:10b1:3700:e5d" || ll.Preferred != forever || ll.Flags != syscall.IFA_F_NODAD {
		t.Fatalf("link-local parsed as %+v", ll)
	}
}

func TestParseAddrsError(t *testing.T) {
	if _, err := parseAddrs([]syscall.NetlinkMessage{{Header: syscall.NlMsghdr{Type: syscall.NLMSG_ERROR}}}, 1); err == nil {
		t.Fatal("NLMSG_ERROR must fail the dump")
	}
	short := syscall.NetlinkMessage{Header: syscall.NlMsghdr{Type: syscall.RTM_NEWADDR}, Data: []byte{10}}
	if _, err := parseAddrs([]syscall.NetlinkMessage{short}, 1); err == nil {
		t.Fatal("a short message must fail the dump")
	}
}

// pairSource stands in for subscribe with SOCK_SEQPACKET socketpairs, so
// the real watch runs on a real fd. Writing to a peer end delivers an
// "event"; closing it makes the watcher read 0 bytes, a socket failure.
type pairSource struct {
	mu      sync.Mutex
	fails   int  // upcoming subscribe calls that fail
	failAll bool // fail every subscription right away
	peers   []int
	calls   []time.Time
}

func (p *pairSource) subscribe() (int, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.calls = append(p.calls, time.Now())
	if p.fails > 0 {
		p.fails--
		return -1, errors.New("netlink bind: operation not permitted")
	}
	fds, err := syscall.Socketpair(syscall.AF_UNIX, syscall.SOCK_SEQPACKET|syscall.SOCK_CLOEXEC, 0)
	if err != nil {
		return -1, err
	}
	if p.failAll {
		syscall.Close(fds[1])
	} else {
		p.peers = append(p.peers, fds[1])
	}
	return fds[0], nil
}

// closePeer closes peer i once; a closed fd number may be reused at once,
// so it must never be closed twice.
func (p *pairSource) closePeer(i int) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.peers[i] >= 0 {
		syscall.Close(p.peers[i])
		p.peers[i] = -1
	}
}

func (p *pairSource) state() (calls []time.Time, peers []int) {
	p.mu.Lock()
	defer p.mu.Unlock()
	return append([]time.Time(nil), p.calls...), append([]int(nil), p.peers...)
}

type logSink struct {
	mu    sync.Mutex
	lines []string
	t     *testing.T
}

func (l *logSink) logf(format string, args ...any) {
	s := fmt.Sprintf(format, args...)
	l.t.Log(s)
	l.mu.Lock()
	defer l.mu.Unlock()
	l.lines = append(l.lines, s)
}

func (l *logSink) contains(sub string) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	for _, s := range l.lines {
		if strings.Contains(s, sub) {
			return true
		}
	}
	return false
}

// startWatching runs keepWatching until the test ends. Cleanup cancels it
// and closes the peers so a blocked read returns.
func startWatching(t *testing.T, src *pairSource, logs *logSink, minB, maxB time.Duration) *atomic.Int32 {
	var wakes atomic.Int32
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() {
		keepWatching(ctx, src.subscribe, func() { wakes.Add(1) }, logs.logf, minB, maxB)
		close(done)
	}()
	t.Cleanup(func() {
		cancel()
		_, peers := src.state()
		for i := range peers {
			src.closePeer(i)
		}
		select {
		case <-done:
		case <-time.After(5 * time.Second):
			t.Error("keepWatching did not stop")
		}
	})
	return &wakes
}

func TestKeepWatchingRecovers(t *testing.T) {
	src := &pairSource{fails: 2}
	logs := &logSink{t: t}
	wakes := startWatching(t, src, logs, 50*time.Millisecond, 120*time.Millisecond)

	// Two failed subscribes, retried after 50ms and then 100ms.
	eventually(t, "first subscription", func() bool { _, p := src.state(); return len(p) == 1 })
	calls, peers := src.state()
	if gap := calls[1].Sub(calls[0]); gap < 50*time.Millisecond {
		t.Errorf("first retry after %v, want >= 50ms", gap)
	}
	if gap := calls[2].Sub(calls[1]); gap < 100*time.Millisecond {
		t.Errorf("second retry after %v, want >= 100ms", gap)
	}
	eventually(t, "wake after subscribing", func() bool { return wakes.Load() == 1 })

	if _, err := syscall.Write(peers[0], []byte("event")); err != nil {
		t.Fatal(err)
	}
	eventually(t, "wake for an event", func() bool { return wakes.Load() == 2 })

	// The socket fails: resubscribe in process, then rescan.
	src.closePeer(0)
	eventually(t, "resubscription", func() bool { _, p := src.state(); return len(p) == 2 })
	eventually(t, "wake after resubscribing", func() bool { return wakes.Load() == 3 })
	if !logs.contains("netlink receive: empty read; resubscribing") || !logs.contains("netlink subscription restored") {
		t.Fatal("failure or recovery not logged")
	}
}

func TestKeepWatchingDoesNotSpin(t *testing.T) {
	src := &pairSource{failAll: true} // every socket fails at once
	startWatching(t, src, &logSink{t: t}, 50*time.Millisecond, 100*time.Millisecond)
	time.Sleep(500 * time.Millisecond)
	// Waits of 50, 100, 100, ... ms allow about 6 subscribes in 500ms.
	if calls, _ := src.state(); len(calls) > 8 {
		t.Fatalf("%d subscribes in 500ms; the backoff is not holding", len(calls))
	}
}
