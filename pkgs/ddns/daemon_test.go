package main

import (
	"context"
	"errors"
	"fmt"
	"net/netip"
	"runtime"
	"sync"
	"testing"
	"time"
)

type fakeAPI struct {
	mu       sync.Mutex
	record   netip.Addr
	getFails int // upcoming Get calls that fail
	putFails int // upcoming Put calls that fail
	gets     int
	attempts []netip.Addr // every Put, failed or not
	times    []time.Time
}

func (f *fakeAPI) Get(context.Context) (netip.Addr, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.gets++
	if f.getFails > 0 {
		f.getFails--
		return netip.Addr{}, errors.New("proxy refused")
	}
	return f.record, nil
}

func (f *fakeAPI) Put(_ context.Context, ip netip.Addr) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.attempts = append(f.attempts, ip)
	f.times = append(f.times, time.Now())
	if f.putFails > 0 {
		f.putFails--
		return errors.New("TLS EOF")
	}
	f.record = ip
	return nil
}

func (f *fakeAPI) snapshot() (record netip.Addr, gets int, attempts []netip.Addr, times []time.Time) {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.record, f.gets, append([]netip.Addr(nil), f.attempts...), append([]time.Time(nil), f.times...)
}

type fakeIface struct {
	mu    sync.Mutex
	addrs []ifAddr
	err   error
	scans int
}

func (f *fakeIface) set(addrs ...ifAddr) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.addrs, f.err = addrs, nil
}

func (f *fakeIface) dump(string) ([]ifAddr, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.scans++
	return append([]ifAddr(nil), f.addrs...), f.err
}

func (f *fakeIface) scanCount() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.scans
}

var (
	addrA = global("2408:8206:18d0:29d9::a", 1000)
	addrB = global("2408:8206:18d0:f06::b", 172559)
	addrC = global("2408:8206:18d1:1::c", 172559)
)

func newTestDaemon(t *testing.T, api *fakeAPI, ifc *fakeIface) *daemon {
	return &daemon{iface: "ppp0", addrs: ifc.dump, api: api, logf: func(f string, a ...any) { t.Logf(f, a...) }}
}

func TestSync(t *testing.T) {
	ctx := context.Background()

	t.Run("stale record is replaced once", func(t *testing.T) {
		api, ifc := &fakeAPI{record: addrA.IP}, &fakeIface{}
		ifc.set(addrB)
		d := newTestDaemon(t, api, ifc)
		for range 3 {
			if err := d.sync(ctx); err != nil {
				t.Fatal(err)
			}
		}
		rec, gets, puts, _ := api.snapshot()
		if rec != addrB.IP || gets != 1 || len(puts) != 1 {
			t.Fatalf("record %v, %d GETs, PUTs %v", rec, gets, puts)
		}
	})
	t.Run("up-to-date record is left alone", func(t *testing.T) {
		api, ifc := &fakeAPI{record: addrB.IP}, &fakeIface{}
		ifc.set(addrB)
		if err := newTestDaemon(t, api, ifc).sync(ctx); err != nil {
			t.Fatal(err)
		}
		if _, _, puts, _ := api.snapshot(); len(puts) != 0 {
			t.Fatalf("unexpected PUTs %v", puts)
		}
	})
	t.Run("record kept while its address is still usable", func(t *testing.T) {
		api, ifc := &fakeAPI{record: addrA.IP}, &fakeIface{}
		ifc.set(addrB, addrA) // B has the longer lifetime, but A is published
		if err := newTestDaemon(t, api, ifc).sync(ctx); err != nil {
			t.Fatal(err)
		}
		if _, _, puts, _ := api.snapshot(); len(puts) != 0 {
			t.Fatalf("unexpected PUTs %v", puts)
		}
	})
	t.Run("no address or no interface means no API calls", func(t *testing.T) {
		api, ifc := &fakeAPI{record: addrA.IP}, &fakeIface{}
		d := newTestDaemon(t, api, ifc)
		if err := d.sync(ctx); err != nil {
			t.Fatal(err)
		}
		ifc.mu.Lock()
		ifc.err = errors.New("route ip+net: no such network interface")
		ifc.mu.Unlock()
		if err := d.sync(ctx); err != nil {
			t.Fatal(err)
		}
		if _, gets, puts, _ := api.snapshot(); gets != 0 || len(puts) != 0 {
			t.Fatalf("%d GETs, PUTs %v", gets, puts)
		}
	})
	t.Run("failed PUT is retried with the newest address", func(t *testing.T) {
		api, ifc := &fakeAPI{record: addrA.IP, putFails: 1}, &fakeIface{}
		ifc.set(addrB)
		d := newTestDaemon(t, api, ifc)
		if err := d.sync(ctx); err == nil {
			t.Fatal("expected an error")
		}
		ifc.set(addrC)
		if err := d.sync(ctx); err != nil {
			t.Fatal(err)
		}
		rec, _, puts, _ := api.snapshot()
		if rec != addrC.IP || fmt.Sprint(puts) != fmt.Sprint([]netip.Addr{addrB.IP, addrC.IP}) {
			t.Fatalf("record %v, PUTs %v", rec, puts)
		}
	})
	t.Run("failed GET is retried", func(t *testing.T) {
		api, ifc := &fakeAPI{record: addrA.IP, getFails: 1}, &fakeIface{}
		ifc.set(addrB)
		d := newTestDaemon(t, api, ifc)
		if err := d.sync(ctx); err == nil {
			t.Fatal("expected an error")
		}
		if err := d.sync(ctx); err != nil {
			t.Fatal(err)
		}
		if rec, gets, _, _ := api.snapshot(); rec != addrB.IP || gets != 2 {
			t.Fatalf("record %v after %d GETs", rec, gets)
		}
	})
}

func eventually(t *testing.T, what string, cond func() bool) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for !cond() {
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %s", what)
		}
		time.Sleep(5 * time.Millisecond)
	}
}

// startRun runs d in the background; stop cancels it and waits for run to
// return.
func startRun(t *testing.T, d *daemon, wake <-chan struct{}, tm timing) (stop func()) {
	ctx, cancel := context.WithCancel(context.Background())
	finished := make(chan struct{})
	go func() { d.run(ctx, wake, tm); close(finished) }()
	stop = func() {
		cancel()
		<-finished
	}
	t.Cleanup(stop)
	return stop
}

func TestRunDebouncesEventBursts(t *testing.T) {
	api, ifc := &fakeAPI{record: addrA.IP}, &fakeIface{}
	ifc.set(addrA)
	d := newTestDaemon(t, api, ifc)
	wake := make(chan struct{}, 1)
	startRun(t, d, wake, timing{poll: time.Hour, settle: 100 * time.Millisecond, minBackoff: time.Second, maxBackoff: time.Second})
	eventually(t, "initial scan", func() bool { return ifc.scanCount() == 1 })

	ifc.set(addrB)
	for range 20 {
		select {
		case wake <- struct{}{}:
		default:
		}
		runtime.Gosched()
	}
	eventually(t, "update to B", func() bool { rec, _, _, _ := api.snapshot(); return rec == addrB.IP })
	time.Sleep(250 * time.Millisecond)
	if n := ifc.scanCount(); n != 2 {
		t.Fatalf("burst caused %d scans, want 2 in total", n)
	}
}

func TestRunPollOnlyConverges(t *testing.T) {
	api, ifc := &fakeAPI{record: addrA.IP}, &fakeIface{}
	ifc.set(addrA)
	d := newTestDaemon(t, api, ifc)
	startRun(t, d, nil, timing{poll: 50 * time.Millisecond, settle: time.Second, minBackoff: time.Second, maxBackoff: time.Second})
	eventually(t, "initial scan", func() bool { return ifc.scanCount() >= 1 })
	ifc.set(addrB)
	eventually(t, "poll picks up B", func() bool { rec, _, _, _ := api.snapshot(); return rec == addrB.IP })
}

func TestRunBacksOffAndSendsNewestAddress(t *testing.T) {
	api, ifc := &fakeAPI{record: addrA.IP, putFails: 2}, &fakeIface{}
	ifc.set(addrB)
	d := newTestDaemon(t, api, ifc)
	wake := make(chan struct{}, 1)
	tm := timing{poll: 10 * time.Millisecond, settle: time.Millisecond, minBackoff: 300 * time.Millisecond, maxBackoff: 400 * time.Millisecond}
	startRun(t, d, wake, tm)

	eventually(t, "first failed PUT", func() bool { _, _, p, _ := api.snapshot(); return len(p) == 1 })
	ifc.set(addrC) // changes while backing off
	wake <- struct{}{}
	eventually(t, "update to C", func() bool { rec, _, _, _ := api.snapshot(); return rec == addrC.IP })

	_, _, puts, times := api.snapshot()
	if fmt.Sprint(puts) != fmt.Sprint([]netip.Addr{addrB.IP, addrC.IP, addrC.IP}) {
		t.Fatalf("PUT attempts %v; polls or wakes must not bypass the backoff", puts)
	}
	if gap := times[1].Sub(times[0]); gap < 290*time.Millisecond {
		t.Errorf("first retry after %v, want about 300ms", gap)
	}
	if gap := times[2].Sub(times[1]); gap < 390*time.Millisecond {
		t.Errorf("second retry after %v, want about 400ms (doubled, capped)", gap)
	}
}

func TestRunStops(t *testing.T) {
	d := newTestDaemon(t, &fakeAPI{}, &fakeIface{})
	stop := startRun(t, d, nil, timing{poll: time.Hour, settle: time.Second, minBackoff: time.Second, maxBackoff: time.Second})
	stopped := make(chan struct{})
	go func() { stop(); close(stopped) }()
	select {
	case <-stopped:
	case <-time.After(5 * time.Second):
		t.Fatal("run ignored cancellation")
	}
}
