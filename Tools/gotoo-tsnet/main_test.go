package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"io"
	"math"
	"net"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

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
	if resp.ProxyUsername != "" || resp.ProxyPassword != "" {
		t.Fatalf("expected empty proxy credentials when stopped")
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

func TestProxyCredentialsGenerationAndMatching(t *testing.T) {
	c1, err := generateProxyCredentials()
	if err != nil {
		t.Fatalf("generateProxyCredentials: %v", err)
	}
	c2, err := generateProxyCredentials()
	if err != nil {
		t.Fatalf("generateProxyCredentials second call: %v", err)
	}
	if len(c1.username) != 24 || len(c1.password) != 64 {
		t.Fatalf("unexpected credential lengths: user=%d pass=%d", len(c1.username), len(c1.password))
	}
	if c1.username == c2.username || c1.password == c2.password {
		t.Fatalf("expected distinct random credentials across sessions")
	}
	if !c1.matches(c1.username, c1.password) {
		t.Fatalf("expected exact credentials to match")
	}
	if c1.matches(c1.username, "wrong") || c1.matches("wrong", c1.password) || c1.matches("", "") {
		t.Fatalf("expected mismatched credentials to be rejected")
	}
	var empty proxyCredentials
	if empty.matches("", "") {
		t.Fatalf("expected empty credentials to never match")
	}
}

func startTestEchoServer(t *testing.T) (string, int) {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen echo: %v", err)
	}
	t.Cleanup(func() { _ = ln.Close() })
	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			go func(conn net.Conn) {
				defer func() { _ = conn.Close() }()
				_, _ = io.Copy(conn, conn)
			}(c)
		}
	}()
	addr := ln.Addr().(*net.TCPAddr)
	return addr.IP.String(), addr.Port
}

func buildSOCKS5AuthFrame(t *testing.T, username, password string) []byte {
	t.Helper()
	uLen := len(username)
	if uLen < 0 || uLen > math.MaxUint8 {
		t.Fatalf("username exceeds RFC 1929 max length: %d", uLen)
		return nil
	}
	pLen := len(password)
	if pLen < 0 || pLen > math.MaxUint8 {
		t.Fatalf("password exceeds RFC 1929 max length: %d", pLen)
		return nil
	}
	var authFrame bytes.Buffer
	authFrame.WriteByte(0x01)
	authFrame.WriteByte(uint8(uLen))
	authFrame.WriteString(username)
	authFrame.WriteByte(uint8(pLen))
	authFrame.WriteString(password)
	return authFrame.Bytes()
}

func TestSOCKS5ProxyAuthentication(t *testing.T) {
	echoHost, echoPort := startTestEchoServer(t)
	creds, err := generateProxyCredentials()
	if err != nil {
		t.Fatalf("generate creds: %v", err)
	}

	var dialCount atomic.Int32
	dialer := func(ctx context.Context, network, addr string) (net.Conn, error) {
		dialCount.Add(1)
		var d net.Dialer
		return d.DialContext(ctx, network, addr)
	}

	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen socks5: %v", err)
	}
	t.Cleanup(func() { _ = ln.Close() })
	go serveSOCKS5(ln, dialer, creds)

	// 1. Unauthenticated NO_AUTH (0x00) must be rejected with 0x05 0xFF.
	t.Run("rejects_no_auth", func(t *testing.T) {
		conn, err := net.DialTimeout("tcp", ln.Addr().String(), 2*time.Second)
		if err != nil {
			t.Fatalf("dial socks5: %v", err)
		}
		defer func() { _ = conn.Close() }()
		_ = conn.SetDeadline(time.Now().Add(2 * time.Second))

		if _, err := conn.Write([]byte{0x05, 0x01, 0x00}); err != nil {
			t.Fatalf("write greeting: %v", err)
		}
		var reply [2]byte
		if _, err := io.ReadFull(conn, reply[:]); err != nil {
			t.Fatalf("read reply: %v", err)
		}
		if reply != [2]byte{0x05, 0xFF} {
			t.Fatalf("expected 05ff, got %x", reply)
		}
	})

	// 2. Wrong RFC 1929 credentials must return 0x01 0x01 and close before CONNECT.
	t.Run("rejects_wrong_credentials", func(t *testing.T) {
		conn, err := net.DialTimeout("tcp", ln.Addr().String(), 2*time.Second)
		if err != nil {
			t.Fatalf("dial socks5: %v", err)
		}
		defer func() { _ = conn.Close() }()
		_ = conn.SetDeadline(time.Now().Add(2 * time.Second))

		if _, err := conn.Write([]byte{0x05, 0x02, 0x00, 0x02}); err != nil {
			t.Fatalf("write greeting: %v", err)
		}
		var methodReply [2]byte
		if _, err := io.ReadFull(conn, methodReply[:]); err != nil {
			t.Fatalf("read method reply: %v", err)
		}
		if methodReply != [2]byte{0x05, 0x02} {
			t.Fatalf("expected 0502, got %x", methodReply)
		}

		if _, err := conn.Write(buildSOCKS5AuthFrame(t, creds.username, "wrong-token")); err != nil {
			t.Fatalf("write auth frame: %v", err)
		}

		var authReply [2]byte
		if _, err := io.ReadFull(conn, authReply[:]); err != nil {
			t.Fatalf("read auth reply: %v", err)
		}
		if authReply != [2]byte{0x01, 0x01} {
			t.Fatalf("expected 0101, got %x", authReply)
		}
		var eofBuf [1]byte
		if n, err := conn.Read(eofBuf[:]); n != 0 || err == nil {
			t.Fatalf("expected closed connection after auth failure, got n=%d err=%v", n, err)
		}
		if dialCount.Load() != 0 {
			t.Fatalf("expected zero upstream dials on failed auth, got %d", dialCount.Load())
		}
	})

	// 3. Invalid RFC 1929 version must return 0x01 0x01.
	t.Run("rejects_bad_subnegotiation_version", func(t *testing.T) {
		conn, err := net.DialTimeout("tcp", ln.Addr().String(), 2*time.Second)
		if err != nil {
			t.Fatalf("dial socks5: %v", err)
		}
		defer func() { _ = conn.Close() }()
		_ = conn.SetDeadline(time.Now().Add(2 * time.Second))

		if _, err := conn.Write([]byte{0x05, 0x01, 0x02}); err != nil {
			t.Fatalf("write greeting: %v", err)
		}
		var methodReply [2]byte
		if _, err := io.ReadFull(conn, methodReply[:]); err != nil {
			t.Fatalf("read method reply: %v", err)
		}
		if _, err := conn.Write([]byte{0x02, 0x01, 'a'}); err != nil {
			t.Fatalf("write bad auth version: %v", err)
		}
		var authReply [2]byte
		if _, err := io.ReadFull(conn, authReply[:]); err != nil {
			t.Fatalf("read auth reply: %v", err)
		}
		if authReply != [2]byte{0x01, 0x01} {
			t.Fatalf("expected 0101, got %x", authReply)
		}
	})

	// 4. Valid RFC 1929 credentials succeed and tunnel traffic.
	t.Run("accepts_valid_credentials", func(t *testing.T) {
		conn, err := net.DialTimeout("tcp", ln.Addr().String(), 2*time.Second)
		if err != nil {
			t.Fatalf("dial socks5: %v", err)
		}
		defer func() { _ = conn.Close() }()
		_ = conn.SetDeadline(time.Now().Add(2 * time.Second))

		if _, err := conn.Write([]byte{0x05, 0x02, 0x00, 0x02}); err != nil {
			t.Fatalf("write greeting: %v", err)
		}
		var methodReply [2]byte
		if _, err := io.ReadFull(conn, methodReply[:]); err != nil {
			t.Fatalf("read method reply: %v", err)
		}
		if methodReply != [2]byte{0x05, 0x02} {
			t.Fatalf("expected 0502, got %x", methodReply)
		}

		if _, err := conn.Write(buildSOCKS5AuthFrame(t, creds.username, creds.password)); err != nil {
			t.Fatalf("write auth frame: %v", err)
		}
		var authReply [2]byte
		if _, err := io.ReadFull(conn, authReply[:]); err != nil {
			t.Fatalf("read auth reply: %v", err)
		}
		if authReply != [2]byte{0x01, 0x00} {
			t.Fatalf("expected 0100, got %x", authReply)
		}

		ip4 := net.ParseIP(echoHost).To4()
		var connectReq bytes.Buffer
		connectReq.Write([]byte{0x05, 0x01, 0x00, 0x01})
		connectReq.Write(ip4)
		if echoPort < 0 || echoPort > math.MaxUint16 {
			t.Fatalf("unexpected echo port: %d", echoPort)
			return
		}
		var portBuf [2]byte
		binary.BigEndian.PutUint16(portBuf[:], uint16(echoPort))
		connectReq.Write(portBuf[:])
		if _, err := conn.Write(connectReq.Bytes()); err != nil {
			t.Fatalf("write connect: %v", err)
		}

		var connectReply [10]byte
		if _, err := io.ReadFull(conn, connectReply[:]); err != nil {
			t.Fatalf("read connect reply: %v", err)
		}
		if connectReply[0] != 0x05 || connectReply[1] != 0x00 {
			t.Fatalf("expected socks5 connect success, got %x", connectReply[:2])
		}

		msg := []byte("hello-tailnet")
		if _, err := conn.Write(msg); err != nil {
			t.Fatalf("write echo payload: %v", err)
		}
		got := make([]byte, len(msg))
		if _, err := io.ReadFull(conn, got); err != nil {
			t.Fatalf("read echo payload: %v", err)
		}
		if !bytes.Equal(got, msg) {
			t.Fatalf("expected %q, got %q", msg, got)
		}
	})
}

func TestHTTPProxyAuthentication(t *testing.T) {
	echoHost, echoPort := startTestEchoServer(t)
	echoAddr := (&net.TCPAddr{IP: net.ParseIP(echoHost), Port: echoPort}).String()

	var leakedProxyAuth atomic.Bool
	origin := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Proxy-Authorization") != "" {
			leakedProxyAuth.Store(true)
		}
		w.Header().Set("X-Origin", "ok")
		_, _ = io.WriteString(w, "origin-body")
	}))
	t.Cleanup(origin.Close)

	creds, err := generateProxyCredentials()
	if err != nil {
		t.Fatalf("generate creds: %v", err)
	}
	dialer := func(ctx context.Context, network, addr string) (net.Conn, error) {
		var d net.Dialer
		return d.DialContext(ctx, network, addr)
	}

	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen http proxy: %v", err)
	}
	t.Cleanup(func() { _ = ln.Close() })
	go serveHTTPProxy(ln, dialer, creds)

	validHeader := "Basic " + base64.StdEncoding.EncodeToString([]byte(creds.username+":"+creds.password))
	wrongHeader := "Basic " + base64.StdEncoding.EncodeToString([]byte(creds.username+":wrong-token"))

	sendRawHTTP := func(t *testing.T, raw string) (string, string) {
		t.Helper()
		conn, err := net.DialTimeout("tcp", ln.Addr().String(), 2*time.Second)
		if err != nil {
			t.Fatalf("dial http proxy: %v", err)
		}
		defer func() { _ = conn.Close() }()
		_ = conn.SetDeadline(time.Now().Add(2 * time.Second))
		if _, err := io.WriteString(conn, raw); err != nil {
			t.Fatalf("write http request: %v", err)
		}
		br := bufio.NewReader(conn)
		statusLine, err := br.ReadString('\n')
		if err != nil {
			t.Fatalf("read status line: %v", err)
		}
		var hdrs strings.Builder
		for {
			line, err := br.ReadString('\n')
			if err != nil {
				break
			}
			if line == "\r\n" || line == "\n" {
				break
			}
			hdrs.WriteString(line)
		}
		return statusLine, hdrs.String()
	}

	t.Run("connect_without_auth_returns_407", func(t *testing.T) {
		status, hdrs := sendRawHTTP(t, "CONNECT "+echoAddr+" HTTP/1.1\r\nHost: "+echoAddr+"\r\n\r\n")
		if !strings.Contains(status, " 407 ") {
			t.Fatalf("expected 407, got %q", status)
		}
		if !strings.Contains(hdrs, `Proxy-Authenticate: Basic realm="gotoo-tsnet"`) {
			t.Fatalf("missing Proxy-Authenticate header: %q", hdrs)
		}
	})

	t.Run("connect_wrong_auth_returns_407", func(t *testing.T) {
		status, _ := sendRawHTTP(t, "CONNECT "+echoAddr+" HTTP/1.1\r\nHost: "+echoAddr+"\r\nProxy-Authorization: "+wrongHeader+"\r\n\r\n")
		if !strings.Contains(status, " 407 ") {
			t.Fatalf("expected 407, got %q", status)
		}
	})

	t.Run("connect_valid_auth_tunnels", func(t *testing.T) {
		conn, err := net.DialTimeout("tcp", ln.Addr().String(), 2*time.Second)
		if err != nil {
			t.Fatalf("dial http proxy: %v", err)
		}
		defer func() { _ = conn.Close() }()
		_ = conn.SetDeadline(time.Now().Add(2 * time.Second))

		req := "CONNECT " + echoAddr + " HTTP/1.1\r\nHost: " + echoAddr + "\r\nProxy-Authorization: " + validHeader + "\r\n\r\n"
		if _, err := io.WriteString(conn, req); err != nil {
			t.Fatalf("write connect: %v", err)
		}
		br := bufio.NewReader(conn)
		status, err := br.ReadString('\n')
		if err != nil || !strings.Contains(status, " 200 ") {
			t.Fatalf("expected 200 Connection Established, got %q (err=%v)", status, err)
		}
		for {
			line, err := br.ReadString('\n')
			if err != nil || line == "\r\n" {
				break
			}
		}

		payload := []byte("connect-tunnel-ok")
		if _, err := conn.Write(payload); err != nil {
			t.Fatalf("write tunnel payload: %v", err)
		}
		got := make([]byte, len(payload))
		if _, err := io.ReadFull(br, got); err != nil {
			t.Fatalf("read tunnel payload: %v", err)
		}
		if !bytes.Equal(got, payload) {
			t.Fatalf("expected %q, got %q", payload, got)
		}
	})

	t.Run("forward_without_auth_returns_407", func(t *testing.T) {
		status, hdrs := sendRawHTTP(t, "GET "+origin.URL+"/ HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n")
		if !strings.Contains(status, " 407 ") {
			t.Fatalf("expected 407, got %q", status)
		}
		if !strings.Contains(hdrs, `Proxy-Authenticate: Basic realm="gotoo-tsnet"`) {
			t.Fatalf("missing Proxy-Authenticate header: %q", hdrs)
		}
	})

	t.Run("forward_wrong_auth_returns_407", func(t *testing.T) {
		status, _ := sendRawHTTP(t, "GET "+origin.URL+"/ HTTP/1.1\r\nHost: 127.0.0.1\r\nProxy-Authorization: "+wrongHeader+"\r\nConnection: close\r\n\r\n")
		if !strings.Contains(status, " 407 ") {
			t.Fatalf("expected 407, got %q", status)
		}
	})

	t.Run("forward_valid_auth_strips_proxy_header", func(t *testing.T) {
		conn, err := net.DialTimeout("tcp", ln.Addr().String(), 2*time.Second)
		if err != nil {
			t.Fatalf("dial http proxy: %v", err)
		}
		defer func() { _ = conn.Close() }()
		_ = conn.SetDeadline(time.Now().Add(2 * time.Second))

		req := "GET " + origin.URL + "/ HTTP/1.1\r\nHost: 127.0.0.1\r\nProxy-Authorization: " + validHeader + "\r\nConnection: close\r\n\r\n"
		if _, err := io.WriteString(conn, req); err != nil {
			t.Fatalf("write forward req: %v", err)
		}
		respBytes, err := io.ReadAll(conn)
		if err != nil {
			t.Fatalf("read forward resp: %v", err)
		}
		respStr := string(respBytes)
		if !strings.Contains(respStr, " 200 ") || !strings.Contains(respStr, "origin-body") {
			t.Fatalf("expected 200 with origin-body, got %q", respStr)
		}
		if leakedProxyAuth.Load() {
			t.Fatalf("Proxy-Authorization header leaked to upstream origin server")
		}
	})
}

func TestDaemonProxyCredentialLifecycleAndRotation(t *testing.T) {
	tmp := t.TempDir()
	d := NewDaemon(filepath.Join(tmp, "daemon.sock"), tmp)
	t.Cleanup(func() { d.Down() })

	dialer := func(ctx context.Context, network, addr string) (net.Conn, error) {
		var nd net.Dialer
		return nd.DialContext(ctx, network, addr)
	}

	d.mu.Lock()
	if err := d.ensureProxiesWithDialerLocked(dialer); err != nil {
		d.mu.Unlock()
		t.Fatalf("ensureProxiesWithDialerLocked: %v", err)
	}
	d.mu.Unlock()

	st1 := d.Status(context.Background())
	if st1.SocksAddr == "" || st1.HTTPProxyAddr == "" {
		t.Fatalf("expected proxy addresses in status, got socks=%q http=%q", st1.SocksAddr, st1.HTTPProxyAddr)
	}
	if st1.ProxyUsername == "" || st1.ProxyPassword == "" {
		t.Fatalf("expected proxy credentials in status")
	}

	// Down() must close proxies and clear credentials.
	stDown := d.Down()
	if stDown.SocksAddr != "" || stDown.HTTPProxyAddr != "" || stDown.ProxyUsername != "" || stDown.ProxyPassword != "" {
		t.Fatalf("expected proxies and credentials cleared after Down(), got %+v", stDown)
	}

	// Restarting proxies must rotate credentials.
	d.mu.Lock()
	if err := d.ensureProxiesWithDialerLocked(dialer); err != nil {
		d.mu.Unlock()
		t.Fatalf("ensureProxiesWithDialerLocked restart: %v", err)
	}
	d.mu.Unlock()

	st2 := d.Status(context.Background())
	if st2.ProxyUsername == "" || st2.ProxyPassword == "" {
		t.Fatalf("expected rotated proxy credentials after restart")
	}
	if st2.ProxyUsername == st1.ProxyUsername || st2.ProxyPassword == st1.ProxyPassword {
		t.Fatalf("expected proxy credentials to rotate across proxy restarts")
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
