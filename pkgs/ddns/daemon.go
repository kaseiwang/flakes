package main

import (
	"context"
	"fmt"
	"net/netip"
	"time"
)

type recordAPI interface {
	Get(ctx context.Context) (netip.Addr, error)
	Put(ctx context.Context, ip netip.Addr) error
}

type timing struct {
	poll       time.Duration // fallback rescan interval
	settle     time.Duration // wait after an event so a burst becomes one rescan
	minBackoff time.Duration
	maxBackoff time.Duration
}

type daemon struct {
	iface string
	addrs func(iface string) ([]ifAddr, error)
	api   recordAPI
	logf  func(format string, args ...any)

	known     bool       // published holds the record's content
	published netip.Addr // zero if the record holds no IP address
	status    string     // last repeated-state message, logged once per change
}

func (d *daemon) note(format string, args ...any) {
	if s := fmt.Sprintf(format, args...); s != d.status {
		d.status = s
		d.logf("%s", s)
	}
}

// sync makes the record match the interface's current address. Local
// problems only log, since the next event or rescan retries them anyway. An
// API failure is returned so the caller can back off and retry.
func (d *daemon) sync(ctx context.Context) error {
	addrs, err := d.addrs(d.iface)
	if err != nil {
		d.note("cannot read addresses of %s: %v; keeping the record unchanged", d.iface, err)
		return nil
	}
	want, ok := pickAddress(addrs, d.published)
	if !ok {
		d.note("no usable IPv6 address on %s; keeping the record unchanged", d.iface)
		return nil
	}
	if !d.known {
		got, err := d.api.Get(ctx)
		if err != nil {
			return fmt.Errorf("read record: %w", err)
		}
		d.known, d.published = true, got
		d.logf("record currently holds %v", showAddr(got))
		want, _ = pickAddress(addrs, d.published)
	}
	if want == d.published {
		d.note("record is up to date: %v", want)
		return nil
	}
	d.logf("%s has %v, record has %v; updating", d.iface, want, showAddr(d.published))
	if err := d.api.Put(ctx, want); err != nil {
		return fmt.Errorf("update record to %v: %w", want, err)
	}
	d.published = want
	d.note("record is up to date: %v", want)
	return nil
}

func showAddr(a netip.Addr) string {
	if !a.IsValid() {
		return "no IP address"
	}
	return a.String()
}

// run syncs on start, after each netlink wake (debounced by t.settle) and on
// every poll tick. After an API failure it retries with exponential backoff;
// while a retry is pending, wakes and ticks wait for it so the backoff holds.
// Each attempt rescans, so a retry always sends the newest address. run
// returns only when ctx ends.
func (d *daemon) run(ctx context.Context, wake <-chan struct{}, t timing) {
	poll := time.NewTicker(t.poll)
	defer poll.Stop()
	var settle, retry <-chan time.Time
	backoff := t.minBackoff

	attempt := func() {
		err := d.sync(ctx)
		if err == nil {
			backoff = t.minBackoff
			return
		}
		if ctx.Err() != nil {
			return
		}
		d.status = ""
		d.logf("%v; retrying in %v", err, backoff)
		retry = time.After(backoff)
		backoff = min(backoff*2, t.maxBackoff)
	}
	trigger := func() {
		if retry == nil {
			attempt()
		}
	}

	trigger()
	for {
		select {
		case <-ctx.Done():
			return
		case <-wake:
			if settle == nil {
				settle = time.After(t.settle)
			}
		case <-settle:
			settle = nil
			trigger()
		case <-poll.C:
			trigger()
		case <-retry:
			retry = nil
			attempt()
		}
	}
}
