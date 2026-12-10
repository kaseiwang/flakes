package main

import (
	"context"
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"strings"
	"sync"
	"testing"
	"time"
)

const (
	fakeRecordURL = "http://cf.invalid/client/v4/zones/zone123/dns_records/rec456"
	fakeToken     = "tok3n-secret"
)

// fakeCF is a Cloudflare record endpoint. It also works as an HTTP proxy:
// requests for fakeRecordURL arrive with an absolute URL.
type fakeCF struct {
	mu       sync.Mutex
	content  string
	fail     string // non-empty: answer success=false with this message
	puts     []map[string]any
	viaProxy int
	t        *testing.T
}

func (f *fakeCF) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if r.URL.Host == "cf.invalid" {
		f.viaProxy++
	}
	if !strings.HasSuffix(r.URL.Path, "/dns_records/rec456") {
		http.NotFound(w, r)
		return
	}
	if r.Header.Get("Authorization") != "Bearer "+fakeToken {
		f.t.Errorf("bad Authorization header %q", r.Header.Get("Authorization"))
	}
	if f.fail != "" {
		w.WriteHeader(http.StatusBadRequest)
		json.NewEncoder(w).Encode(map[string]any{"success": false, "errors": []map[string]any{{"code": 9000, "message": f.fail}}})
		return
	}
	switch r.Method {
	case http.MethodGet:
	case http.MethodPut:
		if r.Header.Get("Content-Type") != "application/json" {
			f.t.Errorf("PUT Content-Type %q", r.Header.Get("Content-Type"))
		}
		var body map[string]any
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
			f.t.Errorf("PUT body: %v", err)
		}
		f.puts = append(f.puts, body)
		f.content, _ = body["content"].(string)
	default:
		f.t.Errorf("unexpected method %s", r.Method)
	}
	json.NewEncoder(w).Encode(map[string]any{"success": true, "result": map[string]any{"content": f.content}})
}

func newFakeCF(t *testing.T, content string) (*fakeCF, *httptest.Server) {
	f := &fakeCF{content: content, t: t}
	srv := httptest.NewServer(f)
	t.Cleanup(srv.Close)
	return f, srv
}

func mustClient(t *testing.T, cfg fileConfig, timeout time.Duration) *cloudflare {
	t.Helper()
	c, err := newCloudflare(cfg, "cmcc.i.kasei.im", 60, timeout)
	if err != nil {
		t.Fatal(err)
	}
	return c
}

func TestCloudflareViaConfiguredProxyOnly(t *testing.T) {
	// Environment proxies must be ignored, as with the Python version.
	t.Setenv("HTTP_PROXY", "http://127.0.0.1:1")
	t.Setenv("HTTPS_PROXY", "http://127.0.0.1:1")
	f, srv := newFakeCF(t, "2408:8206:18d0:29d9::1")
	c := mustClient(t, fileConfig{APIURL: fakeRecordURL, APIKey: fakeToken, Proxy: srv.URL}, time.Second)
	ctx := context.Background()

	got, err := c.Get(ctx)
	if err != nil || got.String() != "2408:8206:18d0:29d9::1" {
		t.Fatalf("Get = %v, %v", got, err)
	}
	ip := netip.MustParseAddr("2408:8206:18d0:f06::1")
	if err := c.Put(ctx, ip); err != nil {
		t.Fatal(err)
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.viaProxy != 2 {
		t.Fatalf("%d of 2 requests went through the proxy", f.viaProxy)
	}
	want := map[string]any{"type": "AAAA", "name": "cmcc.i.kasei.im", "content": ip.String(), "ttl": float64(60), "proxied": false}
	if len(f.puts) != 1 || len(f.puts[0]) != len(want) {
		t.Fatalf("PUT payloads %v", f.puts)
	}
	for k, v := range want {
		if f.puts[0][k] != v {
			t.Errorf("PUT %s = %v, want %v", k, f.puts[0][k], v)
		}
	}
}

func TestCloudflareDirectAndSchemelessProxy(t *testing.T) {
	_, srv := newFakeCF(t, "not-an-ip")
	c := mustClient(t, fileConfig{APIURL: srv.URL + "/client/v4/zones/zone123/dns_records/rec456", APIKey: fakeToken}, time.Second)
	got, err := c.Get(context.Background())
	if err != nil || got.IsValid() {
		t.Fatalf("Get = %v, %v; want zero Addr for non-IP content", got, err)
	}
	if _, err := newCloudflare(fileConfig{APIURL: fakeRecordURL, Proxy: "127.0.0.1:1080"}, "n", 60, time.Second); err != nil {
		t.Fatalf("scheme-less proxy rejected: %v", err)
	}
	if _, err := newCloudflare(fileConfig{APIURL: "ftp://x/y"}, "n", 60, time.Second); err == nil {
		t.Fatal("non-http apiurl accepted")
	}
}

func assertNoLeak(t *testing.T, err error) {
	t.Helper()
	if err == nil {
		t.Fatal("expected an error")
	}
	for _, s := range []string{"zone123", "rec456", fakeToken} {
		if strings.Contains(err.Error(), s) {
			t.Fatalf("error leaks %q: %v", s, err)
		}
	}
}

func TestCloudflareErrors(t *testing.T) {
	ip := netip.MustParseAddr("2001:db8::1")
	ctx := context.Background()

	t.Run("success false", func(t *testing.T) {
		f, srv := newFakeCF(t, "")
		f.fail = "Invalid request headers"
		err := mustClient(t, fileConfig{APIURL: fakeRecordURL, APIKey: fakeToken, Proxy: srv.URL}, time.Second).Put(ctx, ip)
		assertNoLeak(t, err)
		if !strings.Contains(err.Error(), "Invalid request headers") {
			t.Fatalf("API message missing: %v", err)
		}
	})
	t.Run("non-JSON body", func(t *testing.T) {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			http.Error(w, "bad gateway", http.StatusBadGateway)
		}))
		defer srv.Close()
		assertNoLeak(t, mustClient(t, fileConfig{APIURL: fakeRecordURL, APIKey: fakeToken, Proxy: srv.URL}, time.Second).Put(ctx, ip))
	})
	t.Run("timeout", func(t *testing.T) {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			select {
			case <-r.Context().Done():
			case <-time.After(5 * time.Second):
			}
		}))
		defer srv.Close()
		start := time.Now()
		_, err := mustClient(t, fileConfig{APIURL: fakeRecordURL, APIKey: fakeToken, Proxy: srv.URL}, 50*time.Millisecond).Get(ctx)
		assertNoLeak(t, err)
		if time.Since(start) > 2*time.Second {
			t.Fatalf("timeout not enforced: %v", time.Since(start))
		}
	})
	t.Run("proxy refuses connections", func(t *testing.T) {
		l, err := net.Listen("tcp", "127.0.0.1:0")
		if err != nil {
			t.Fatal(err)
		}
		addr := l.Addr().String()
		l.Close()
		_, err = mustClient(t, fileConfig{APIURL: fakeRecordURL, APIKey: fakeToken, Proxy: "http://" + addr}, time.Second).Get(ctx)
		assertNoLeak(t, err)
	})
	t.Run("proxy drops the connection", func(t *testing.T) {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			conn, _, _ := w.(http.Hijacker).Hijack()
			conn.Close()
		}))
		defer srv.Close()
		_, err := mustClient(t, fileConfig{APIURL: fakeRecordURL, APIKey: fakeToken, Proxy: srv.URL}, time.Second).Get(ctx)
		assertNoLeak(t, err)
	})
	t.Run("content mismatch after PUT", func(t *testing.T) {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			json.NewEncoder(w).Encode(map[string]any{"success": true, "result": map[string]any{"content": "2001:db8::2"}})
		}))
		defer srv.Close()
		if err := mustClient(t, fileConfig{APIURL: fakeRecordURL, APIKey: fakeToken, Proxy: srv.URL}, time.Second).Put(ctx, ip); err == nil {
			t.Fatal("mismatched content accepted")
		}
	})
}
