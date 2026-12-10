package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/netip"
	"net/url"
	"strings"
	"time"
)

// cloudflare talks to one DNS record URL
// (.../zones/{zone}/dns_records/{record}). Errors never include the URL or
// the token.
type cloudflare struct {
	url    string
	token  string
	name   string
	ttl    int
	client *http.Client
}

func newCloudflare(cfg fileConfig, name string, ttl int, timeout time.Duration) (*cloudflare, error) {
	u, err := url.Parse(cfg.APIURL)
	if err != nil || (u.Scheme != "https" && u.Scheme != "http") || u.Host == "" {
		return nil, errors.New("config: apiurl must be an http(s) URL")
	}
	tr := &http.Transport{
		// Only the configured proxy is used, never *_PROXY from the
		// environment. Without one, requests go direct.
		Proxy:               nil,
		DisableKeepAlives:   true, // updates are rare; never reuse a stale proxy connection
		TLSHandshakeTimeout: timeout,
	}
	if cfg.Proxy != "" {
		p := cfg.Proxy
		if !strings.Contains(p, "://") {
			p = "http://" + p
		}
		pu, err := url.Parse(p)
		if err != nil || pu.Host == "" {
			return nil, errors.New("config: proxy must be a URL such as http://127.0.0.1:1080")
		}
		tr.Proxy = http.ProxyURL(pu)
	}
	return &cloudflare{
		url:    cfg.APIURL,
		token:  cfg.APIKey,
		name:   name,
		ttl:    ttl,
		client: &http.Client{Transport: tr, Timeout: timeout},
	}, nil
}

type cfResponse struct {
	Success bool `json:"success"`
	Errors  []struct {
		Code    int    `json:"code"`
		Message string `json:"message"`
	} `json:"errors"`
	Result *struct {
		Content string `json:"content"`
	} `json:"result"`
}

func (c *cloudflare) do(ctx context.Context, method string, body []byte) (*cfResponse, error) {
	var rd io.Reader
	if body != nil {
		rd = bytes.NewReader(body)
	}
	req, err := http.NewRequestWithContext(ctx, method, c.url, rd)
	if err != nil {
		return nil, fmt.Errorf("build %s request", method)
	}
	req.Header.Set("Authorization", "Bearer "+c.token)
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	resp, err := c.client.Do(req)
	if err != nil {
		var ue *url.Error
		if errors.As(err, &ue) {
			err = ue.Err // drop the URL, which carries the zone and record IDs
		}
		return nil, fmt.Errorf("%s: %w", method, err)
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return nil, fmt.Errorf("%s: read response: %w", method, err)
	}
	var r cfResponse
	if err := json.Unmarshal(data, &r); err != nil {
		return nil, fmt.Errorf("%s: HTTP %d with a non-JSON body", method, resp.StatusCode)
	}
	if resp.StatusCode/100 != 2 || !r.Success {
		msgs := make([]string, 0, len(r.Errors))
		for _, e := range r.Errors {
			msgs = append(msgs, fmt.Sprintf("%d %s", e.Code, e.Message))
		}
		return nil, fmt.Errorf("%s: HTTP %d, API errors: [%s]", method, resp.StatusCode, strings.Join(msgs, "; "))
	}
	return &r, nil
}

// Get returns the record's current content. A content that is not an IP
// address yields the zero Addr, so the next sync overwrites it.
func (c *cloudflare) Get(ctx context.Context) (netip.Addr, error) {
	r, err := c.do(ctx, http.MethodGet, nil)
	if err != nil {
		return netip.Addr{}, err
	}
	if r.Result == nil {
		return netip.Addr{}, errors.New("GET: response has no result")
	}
	ip, err := netip.ParseAddr(r.Result.Content)
	if err != nil {
		return netip.Addr{}, nil
	}
	return ip, nil
}

// Put replaces the record with the same payload the Python version sent.
func (c *cloudflare) Put(ctx context.Context, ip netip.Addr) error {
	body, err := json.Marshal(struct {
		Type    string `json:"type"`
		Name    string `json:"name"`
		Content string `json:"content"`
		TTL     int    `json:"ttl"`
		Proxied bool   `json:"proxied"`
	}{"AAAA", c.name, ip.String(), c.ttl, false})
	if err != nil {
		return err
	}
	r, err := c.do(ctx, http.MethodPut, body)
	if err != nil {
		return err
	}
	if r.Result != nil && r.Result.Content != "" {
		if got, err := netip.ParseAddr(r.Result.Content); err != nil || got != ip {
			return fmt.Errorf("PUT: record content is %q after the update", r.Result.Content)
		}
	}
	return nil
}
