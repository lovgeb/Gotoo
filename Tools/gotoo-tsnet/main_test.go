package main

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"

	"tailscale.com/ipn"
)

func TestValidateDNSLabel(t *testing.T) {
	valid := []string{"a", "my-mac", "studio01", strings.Repeat("a", 63)}
	for _, v := range valid {
		if err := validateDNSLabel(v); err != nil {
			t.Fatalf("expected %q to be valid, got %v", v, err)
		}
	}

	invalid := []string{"", "-bad", "bad-", "bad_label", "bad.label", strings.Repeat("a", 64)}
	for _, iv := range invalid {
		if err := validateDNSLabel(iv); err == nil {
			t.Fatalf("expected %q to be invalid", iv)
		}
	}
}

func TestStateDirPerControlURL(t *testing.T) {
	root := "/tmp/ts-root"
	d1 := stateDirForControlURL(root, "")
	d2 := stateDirForControlURL(root, "https://headscale.example.com/")
	d3 := stateDirForControlURL(root, "https://headscale.example.com")
	if d1 == d2 {
		t.Fatalf("expected different state dirs for official vs custom control URL")
	}
	if d2 != d3 {
		t.Fatalf("expected normalized trailing slash to share same state dir: %s vs %s", d2, d3)
	}
	if filepath.Dir(filepath.Dir(d1)) != root {
		t.Fatalf("unexpected state root hierarchy: %s", d1)
	}
}

func TestDaemonStatusOffState(t *testing.T) {
	tmp := t.TempDir()
	d := NewDaemon(filepath.Join(tmp, "daemon.sock"), tmp)
	req := httptest.NewRequest(http.MethodGet, "/v1/status", nil)
	rec := httptest.NewRecorder()
	d.handleHTTP().ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d", rec.Code)
	}
	var resp StatusResponse
	if err := json.Unmarshal(rec.Body.Bytes(), &resp); err != nil {
		t.Fatalf("decode status json: %v", err)
	}
	if resp.Enabled {
		t.Fatalf("expected disabled by default")
	}
	if resp.BackendState != "Stopped" {
		t.Fatalf("expected Stopped backendState, got %q", resp.BackendState)
	}
}

func TestRunDialValidation(t *testing.T) {
	if code := runDial([]string{"--socket", "/tmp/none.sock", "hostonly"}); code != 2 {
		t.Fatalf("expected exit code 2 for missing port, got %d", code)
	}
	if code := runDial([]string{"--socket", "/tmp/none.sock", "example.com", "99999"}); code != 2 {
		t.Fatalf("expected exit code 2 for out-of-range port, got %d", code)
	}
}

func TestSanitizeAuthURL(t *testing.T) {
	tests := []struct {
		name       string
		raw        string
		controlURL string
		want       string
	}{
		{
			name:       "standard https login URL",
			raw:        "https://login.tailscale.com/a/abc123",
			controlURL: "",
			want:       "https://login.tailscale.com/a/abc123",
		},
		{
			name:       "uppercase HTTPS scheme with surrounding whitespace",
			raw:        "  HTTPS://login.tailscale.com/a/abc123  ",
			controlURL: "",
			want:       "HTTPS://login.tailscale.com/a/abc123",
		},
		{
			name:       "http rejected when controlURL is empty",
			raw:        "http://headscale.local:8080/register/abc",
			controlURL: "",
			want:       "",
		},
		{
			name:       "http rejected when controlURL is https",
			raw:        "http://headscale.local:8080/register/abc",
			controlURL: "https://headscale.example.com",
			want:       "",
		},
		{
			name:       "http rejected when controlURL has empty host",
			raw:        "http://headscale.local:8080/register/abc",
			controlURL: "http://",
			want:       "",
		},
		{
			name:       "http allowed when controlURL explicitly uses http",
			raw:        "http://headscale.local:8080/register/abc",
			controlURL: "http://headscale.local:8080",
			want:       "http://headscale.local:8080/register/abc",
		},
		{
			name:       "uppercase HTTP allowed when controlURL explicitly uses HTTP",
			raw:        "HTTP://headscale.local:8080/register/abc",
			controlURL: "HTTP://headscale.local:8080",
			want:       "HTTP://headscale.local:8080/register/abc",
		},
		{
			name:       "file scheme rejected",
			raw:        "file:///Applications/Calculator.app",
			controlURL: "http://headscale.local:8080",
			want:       "",
		},
		{
			name:       "smb scheme rejected",
			raw:        "smb://evil.example/share",
			controlURL: "http://headscale.local:8080",
			want:       "",
		},
		{
			name:       "javascript scheme rejected",
			raw:        "javascript:alert(1)",
			controlURL: "http://headscale.local:8080",
			want:       "",
		},
		{
			name:       "custom scheme rejected",
			raw:        "gotoo://open?path=/etc/passwd",
			controlURL: "",
			want:       "",
		},
		{
			name:       "https with missing host rejected",
			raw:        "https:///path/only",
			controlURL: "",
			want:       "",
		},
		{
			name:       "https with port only rejected",
			raw:        "https://:8080/path",
			controlURL: "",
			want:       "",
		},
		{
			name:       "empty string rejected",
			raw:        "   ",
			controlURL: "",
			want:       "",
		},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			got := sanitizeAuthURL(tc.raw, tc.controlURL)
			if got != tc.want {
				t.Fatalf("sanitizeAuthURL(%q, %q) = %q, want %q", tc.raw, tc.controlURL, got, tc.want)
			}
		})
	}
}

func TestDaemonStatusSanitizesAuthURL(t *testing.T) {
	tmp := t.TempDir()
	d := NewDaemon(filepath.Join(tmp, "daemon.sock"), tmp)

	d.mu.Lock()
	d.authURL = "file:///etc/passwd"
	d.controlURL = ""
	d.mu.Unlock()

	resp := d.Status(context.Background())
	if resp.AuthURL != "" {
		t.Fatalf("expected unsafe authURL to be stripped, got %q", resp.AuthURL)
	}

	d.mu.Lock()
	d.authURL = "http://headscale.local:8080/register/node"
	d.controlURL = "http://headscale.local:8080"
	d.mu.Unlock()

	resp = d.Status(context.Background())
	if resp.AuthURL != "http://headscale.local:8080/register/node" {
		t.Fatalf("expected http authURL with http controlURL to be preserved, got %q", resp.AuthURL)
	}
}

func TestDaemonWatchOptValid(t *testing.T) {
	if err := ipn.ValidateNotifyWatchOpt(daemonWatchOpt); err != nil {
		t.Fatalf("expected daemonWatchOpt to be valid, got %v", err)
	}
	if daemonWatchOpt&ipn.NotifyInitialState == 0 {
		t.Fatalf("expected daemonWatchOpt to include NotifyInitialState")
	}
}
