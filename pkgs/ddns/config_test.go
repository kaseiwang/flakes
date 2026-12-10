package main

import (
	"strings"
	"testing"
)

func TestParseConfigCurrentSecretShape(t *testing.T) {
	// Same shape as nas0's secret: four flat keys, no trailing newline.
	in := "interface: ppp0\napiurl: https://api.example/client/v4/zones/z/dns_records/r\napikey: tok3n\nproxy: http://127.0.0.1:1080"
	c, err := parseConfig(strings.NewReader(in))
	if err != nil {
		t.Fatal(err)
	}
	want := fileConfig{"ppp0", "https://api.example/client/v4/zones/z/dns_records/r", "tok3n", "http://127.0.0.1:1080"}
	if c != want {
		t.Fatalf("got %+v, want %+v", c, want)
	}
}

func TestParseConfigQuotedAndOptional(t *testing.T) {
	in := "---\n# comment\ninterface: 'ppp0'\napiurl: \"https://x/y\"\napikey: k\nproxy: ~\n"
	c, err := parseConfig(strings.NewReader(in))
	if err != nil {
		t.Fatal(err)
	}
	if c.Interface != "ppp0" || c.APIURL != "https://x/y" || c.Proxy != "" {
		t.Fatalf("got %+v", c)
	}
}

func TestParseConfigRejects(t *testing.T) {
	base := "interface: ppp0\napiurl: https://x/y\n"
	for name, in := range map[string]string{
		"missing key":    base,
		"unknown key":    base + "apikey: k\nzone: z\n",
		"duplicate":      base + "apikey: k\napikey: k2\n",
		"indented":       base + "apikey:\n  nested: s3cr3t\n",
		"block scalar":   base + "apikey: |\n",
		"inline comment": base + "apikey: s3cr3t # old\n",
		"escape":         base + "apikey: \"s3\\tcr3t\"\n",
		"unterminated":   base + "apikey: \"s3cr3t\n",
		"no colon":       base + "apikey s3cr3t\n",
	} {
		t.Run(name, func(t *testing.T) {
			_, err := parseConfig(strings.NewReader(in))
			if err == nil {
				t.Fatal("expected an error")
			}
			if strings.Contains(err.Error(), "s3") {
				t.Fatalf("error leaks the value: %v", err)
			}
		})
	}
}
