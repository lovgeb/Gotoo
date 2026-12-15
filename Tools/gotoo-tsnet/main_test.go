package main

import (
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

func TestDaemonWatchOptValid(t *testing.T) {
	if err := ipn.ValidateNotifyWatchOpt(daemonWatchOpt); err != nil {
		t.Fatalf("expected daemonWatchOpt to be valid, got %v", err)
	}
	if daemonWatchOpt&ipn.NotifyInitialState == 0 {
		t.Fatalf("expected daemonWatchOpt to include NotifyInitialState")
	}
}
