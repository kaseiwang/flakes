// Command ddns keeps a Cloudflare AAAA record pointed at an interface's
// global IPv6 address. rtnetlink events trigger a rescan within about a
// second, and a periodic rescan covers anything the events miss.
package main

import (
	"context"
	"errors"
	"flag"
	"log"
	"os"
	"os/signal"
	"syscall"
	"time"
)

func main() {
	configPath := flag.String("config", "", "flat YAML file with interface, apiurl, apikey and optional proxy")
	record := flag.String("record", "", "DNS record name sent with each update")
	ttl := flag.Int("ttl", 60, "record TTL in seconds")
	poll := flag.Duration("poll", 60*time.Second, "fallback rescan interval")
	settle := flag.Duration("settle", time.Second, "delay between a netlink event and the rescan")
	httpTimeout := flag.Duration("http-timeout", 10*time.Second, "timeout of each API request")
	useNetlink := flag.Bool("netlink", true, "rescan on rtnetlink events (false: poll only)")
	flag.Parse()

	logger := log.New(os.Stderr, "", 0) // journald adds timestamps
	if err := run(*configPath, *record, *ttl, *useNetlink, *httpTimeout, timing{
		poll:       *poll,
		settle:     *settle,
		minBackoff: time.Second,
		maxBackoff: 10 * time.Second,
	}, logger.Printf); err != nil {
		logger.Printf("fatal: %v", err)
		os.Exit(1)
	}
}

func run(configPath, record string, ttl int, useNetlink bool, httpTimeout time.Duration, t timing, logf func(string, ...any)) error {
	if configPath == "" || record == "" {
		return errors.New("-config and -record are required")
	}
	if t.poll <= 0 || t.settle < 0 || ttl <= 0 || httpTimeout <= 0 {
		return errors.New("-poll, -ttl and -http-timeout must be positive")
	}
	f, err := os.Open(configPath)
	if err != nil {
		return err
	}
	cfg, err := parseConfig(f)
	f.Close()
	if err != nil {
		return err
	}
	cf, err := newCloudflare(cfg, record, ttl, httpTimeout)
	if err != nil {
		return err
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer stop()

	d := &daemon{iface: cfg.Interface, addrs: interfaceAddrs, api: cf, logf: logf}
	wake := make(chan struct{}, 1)
	mode := "polling only"
	if useNetlink {
		notify := func() {
			select {
			case wake <- struct{}{}:
			default:
			}
		}
		go keepWatching(ctx, subscribe, notify, logf, t.minBackoff, t.maxBackoff)
		mode = "netlink events"
	}
	logf("watching %s for %s (%s, rescan every %v)", cfg.Interface, record, mode, t.poll)
	d.run(ctx, wake, t)
	return nil
}
