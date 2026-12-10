package main

import (
	"bufio"
	"fmt"
	"io"
	"strings"
)

// fileConfig holds the keys of the existing sops secret.
type fileConfig struct {
	Interface string
	APIURL    string
	APIKey    string
	Proxy     string
}

// parseConfig reads the secret's flat "key: value" YAML subset. Anything
// richer (nesting, block scalars, escapes, inline comments) is rejected so a
// format change fails at startup instead of being misread. Errors name lines
// and keys only, never values.
func parseConfig(r io.Reader) (fileConfig, error) {
	var c fileConfig
	seen := map[string]bool{}
	sc := bufio.NewScanner(r)
	for n := 1; sc.Scan(); n++ {
		line := strings.TrimRight(sc.Text(), " \t\r")
		if line == "" || line == "---" || strings.HasPrefix(line, "#") {
			continue
		}
		if line[0] == ' ' || line[0] == '\t' {
			return c, fmt.Errorf("config line %d: indented lines are not supported", n)
		}
		key, raw, ok := strings.Cut(line, ":")
		if !ok {
			return c, fmt.Errorf("config line %d: expected \"key: value\"", n)
		}
		key = strings.TrimSpace(key)
		if seen[key] {
			return c, fmt.Errorf("config line %d: duplicate key %q", n, key)
		}
		seen[key] = true
		val, err := scalar(strings.TrimSpace(raw))
		if err != nil {
			return c, fmt.Errorf("config line %d (%s): %w", n, key, err)
		}
		switch key {
		case "interface":
			c.Interface = val
		case "apiurl":
			c.APIURL = val
		case "apikey":
			c.APIKey = val
		case "proxy":
			c.Proxy = val
		default:
			return c, fmt.Errorf("config line %d: unknown key %q", n, key)
		}
	}
	if err := sc.Err(); err != nil {
		return c, fmt.Errorf("read config: %w", err)
	}
	for _, req := range []struct{ key, val string }{
		{"interface", c.Interface},
		{"apiurl", c.APIURL},
		{"apikey", c.APIKey},
	} {
		if req.val == "" {
			return c, fmt.Errorf("config: %q is required", req.key)
		}
	}
	return c, nil
}

func scalar(v string) (string, error) {
	if v == "" || v == "~" || v == "null" {
		return "", nil
	}
	switch q := v[0]; q {
	case '"', '\'':
		if len(v) < 2 || v[len(v)-1] != q {
			return "", fmt.Errorf("unterminated quoted value")
		}
		inner := v[1 : len(v)-1]
		if strings.ContainsRune(inner, rune(q)) || strings.ContainsRune(inner, '\\') {
			return "", fmt.Errorf("escape sequences are not supported")
		}
		return inner, nil
	case '|', '>', '[', '{', '&', '*', '!', '%', '@', '`':
		return "", fmt.Errorf("only plain or quoted scalars are supported")
	}
	if strings.Contains(v, " #") {
		return "", fmt.Errorf("inline comments are not supported")
	}
	return v, nil
}
