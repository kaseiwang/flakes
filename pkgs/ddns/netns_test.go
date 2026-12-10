//go:build netns

// End-to-end tests against real rtnetlink:
//
//	go test -tags netns -run Netns -v .
//
// Each test re-executes itself in new user and network namespaces, and only
// that child changes interfaces, so the host's network is never touched,
// whoever runs the tests and with whatever privileges. The child refuses to
// run unless its network namespace differs from the parent's and holds only
// lo. Without user namespace support the tests skip.
//
// Inside, the daemon runs with every capability dropped, like the
// DynamicUser service.
package main

import (
	"bytes"
	"errors"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"
)

const (
	envParentNetns = "DDNS_NETNS_PARENT" // parent's /proc/self/ns/net link
	envDaemonBin   = "DDNS_NETNS_BIN"
)

// isolated is set once this process has proven it is in a private, fresh
// network namespace. sh refuses to run ip until then.
var isolated bool

// runIsolated reports whether the caller should run the test body. In the
// parent it builds the daemon, reruns this test in new user and network
// namespaces, relays the result and returns false. In that child it
// verifies the isolation and returns true.
func runIsolated(t *testing.T) bool {
	t.Helper()
	if parent := os.Getenv(envParentNetns); parent != "" {
		requireFreshNetns(t, parent)
		return true
	}

	self, err := os.Readlink("/proc/self/ns/net")
	if err != nil {
		t.Skipf("cannot read the network namespace: %v", err)
	}
	bin := filepath.Join(t.TempDir(), "ddns")
	if out, err := exec.Command("go", "build", "-o", bin, ".").CombinedOutput(); err != nil {
		t.Fatalf("go build: %v\n%s", err, out)
	}
	cmd := exec.Command(os.Args[0], "-test.run=^"+t.Name()+"$", "-test.v", "-test.count=1")
	cmd.Env = append(os.Environ(), envParentNetns+"="+self, envDaemonBin+"="+bin)
	cmd.SysProcAttr = &syscall.SysProcAttr{
		Cloneflags:  syscall.CLONE_NEWUSER | syscall.CLONE_NEWNET,
		UidMappings: []syscall.SysProcIDMap{{ContainerID: 0, HostID: os.Getuid(), Size: 1}},
		GidMappings: []syscall.SysProcIDMap{{ContainerID: 0, HostID: os.Getgid(), Size: 1}},
	}
	var out bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &out
	if err := cmd.Start(); err != nil {
		t.Skipf("cannot create user and network namespaces: %v", err)
	}
	err = cmd.Wait()
	t.Logf("isolated run:\n%s", out.String())
	var exit *exec.ExitError
	switch {
	case errors.As(err, &exit):
		t.Fatalf("isolated run failed: %v", err)
	case err != nil:
		t.Fatal(err)
	case !strings.Contains(out.String(), "--- PASS: "+t.Name()):
		t.Fatal("isolated run did not pass")
	}
	return false
}

func requireFreshNetns(t *testing.T, parent string) {
	t.Helper()
	self, err := os.Readlink("/proc/self/ns/net")
	if err != nil || self == parent {
		t.Fatalf("refusing to change interfaces: not in a private network namespace (%s, %v)", self, err)
	}
	ifs, err := net.Interfaces()
	if err != nil || len(ifs) != 1 || ifs[0].Name != "lo" {
		t.Fatalf("refusing to change interfaces: the namespace is not fresh (%d interfaces, %v)", len(ifs), err)
	}
	isolated = true
}

func sh(t *testing.T, args ...string) {
	t.Helper()
	if !isolated {
		t.Fatalf("refusing to run ip %s outside the isolated namespace", strings.Join(args, " "))
	}
	if out, err := exec.Command("ip", args...).CombinedOutput(); err != nil {
		t.Fatalf("ip %s: %v\n%s", strings.Join(args, " "), err, out)
	}
}

type lockedBuffer struct {
	mu sync.Mutex
	b  bytes.Buffer
}

func (l *lockedBuffer) Write(p []byte) (int, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.b.Write(p)
}

func (l *lockedBuffer) String() string {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.b.String()
}

// startDaemon runs the daemon without capabilities against a fake
// Cloudflare endpoint whose record starts at initial. Call it only from the
// isolated child; the namespace and everything in it vanish with the child.
func startDaemon(t *testing.T, initial string, extraArgs ...string) (*fakeCF, *lockedBuffer, *exec.Cmd) {
	t.Helper()
	sh(t, "link", "set", "lo", "up")
	sh(t, "link", "add", "ppp0", "type", "dummy")
	sh(t, "link", "set", "ppp0", "up")

	f, srv := newFakeCF(t, initial)
	cfg := filepath.Join(t.TempDir(), "config")
	content := fmt.Sprintf("interface: ppp0\napiurl: %s/client/v4/zones/zone123/dns_records/rec456\napikey: %s", srv.URL, fakeToken)
	if err := os.WriteFile(cfg, []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}
	bin := os.Getenv(envDaemonBin)
	args := append([]string{
		"--bounding-set=-all", "--inh-caps=-all", "--ambient-caps=-all",
		"--securebits=+noroot,+noroot_locked,+no_setuid_fixup,+no_setuid_fixup_locked",
		"--", bin, "-config", cfg, "-record", "cmcc.i.kasei.im", "-settle", "200ms", "-http-timeout", "2s",
	}, extraArgs...)
	cmd := exec.Command("setpriv", args...)
	logs := &lockedBuffer{}
	cmd.Stdout, cmd.Stderr = logs, logs
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		cmd.Process.Kill()
		cmd.Wait()
		t.Logf("daemon log:\n%s", logs.String())
	})

	// setpriv execs in place, so the pid is the daemon's.
	eventually(t, "daemon exec", func() bool {
		exe, _ := os.Readlink(fmt.Sprintf("/proc/%d/exe", cmd.Process.Pid))
		return exe == bin
	})
	status, err := os.ReadFile(fmt.Sprintf("/proc/%d/status", cmd.Process.Pid))
	if err != nil {
		t.Fatal(err)
	}
	for _, field := range []string{"CapEff", "CapPrm", "CapBnd"} {
		if !strings.Contains(string(status), field+":\t0000000000000000") {
			t.Fatalf("daemon still has capabilities:\n%s", status)
		}
	}
	return f, logs, cmd
}

func record(f *fakeCF) string {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.content
}

func waitRecord(t *testing.T, f *fakeCF, want string) time.Duration {
	t.Helper()
	start := time.Now()
	eventually(t, "record "+want, func() bool { return record(f) == want })
	return time.Since(start)
}

func TestNetnsEvents(t *testing.T) {
	if !runIsolated(t) {
		return
	}
	f, logs, cmd := startDaemon(t, "2001:db8:ffff::1", "-poll", "1h") // events only

	time.Sleep(300 * time.Millisecond)
	if got := record(f); got != "2001:db8:ffff::1" {
		t.Fatalf("record changed to %s without a usable address", got)
	}

	sh(t, "-6", "addr", "add", "2001:db8:1::1/64", "dev", "ppp0", "nodad")
	t.Logf("new address -> record updated in %v", waitRecord(t, f, "2001:db8:1::1"))

	// A second, longer-lived address must not displace the published one.
	sh(t, "-6", "addr", "add", "2001:db8:2::1/64", "dev", "ppp0", "nodad", "preferred_lft", "3000", "valid_lft", "6000")
	time.Sleep(time.Second)
	if got := record(f); got != "2001:db8:1::1" {
		t.Fatalf("record flapped to %s", got)
	}

	// Deprecating the published address moves the record.
	sh(t, "-6", "addr", "change", "2001:db8:1::1/64", "dev", "ppp0", "nodad", "preferred_lft", "0")
	t.Logf("deprecated -> record updated in %v", waitRecord(t, f, "2001:db8:2::1"))

	// A PPP reconnect recreates the interface under a new index.
	sh(t, "link", "del", "ppp0")
	time.Sleep(500 * time.Millisecond)
	if got := record(f); got != "2001:db8:2::1" {
		t.Fatalf("record changed to %s while ppp0 was gone", got)
	}
	sh(t, "link", "add", "ppp0", "type", "dummy")
	sh(t, "link", "set", "ppp0", "up")
	sh(t, "-6", "addr", "add", "2001:db8:3::1/64", "dev", "ppp0", "nodad")
	t.Logf("recreated link -> record updated in %v", waitRecord(t, f, "2001:db8:3::1"))

	f.mu.Lock()
	puts := len(f.puts)
	f.mu.Unlock()
	if puts != 3 {
		t.Fatalf("%d PUTs, want 3", puts)
	}

	cmd.Process.Signal(syscall.SIGTERM)
	done := make(chan error, 1)
	go func() { done <- cmd.Wait() }()
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("exit after SIGTERM: %v", err)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("no exit after SIGTERM")
	}
	if strings.Contains(logs.String(), "fatal") {
		t.Fatal("daemon logged a fatal error")
	}
}

func TestNetnsPollOnly(t *testing.T) {
	if !runIsolated(t) {
		return
	}
	f, _, _ := startDaemon(t, "2001:db8:ffff::1", "-netlink=false", "-poll", "300ms")
	sh(t, "-6", "addr", "add", "2001:db8:4::1/64", "dev", "ppp0", "nodad")
	t.Logf("poll only -> record updated in %v", waitRecord(t, f, "2001:db8:4::1"))
}
