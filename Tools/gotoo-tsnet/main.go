package main

import (
	"bufio"
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"os"
	"os/signal"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"tailscale.com/client/local"
	"tailscale.com/ipn"
	"tailscale.com/ipn/ipnstate"
	"tailscale.com/tailcfg"
	"tailscale.com/tsnet"
)

const helperVersion = "1.0.0"

const daemonWatchOpt = ipn.NotifyInitialState

var dnsLabelRegex = regexp.MustCompile(`^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$`)

type NodeSnapshot struct {
	ID           string   `json:"ID"`
	HostName     string   `json:"HostName"`
	DNSName      string   `json:"DNSName"`
	TailscaleIPs []string `json:"TailscaleIPs"`
	OS           string   `json:"OS"`
	Online       bool     `json:"Online"`
	Active       bool     `json:"Active"`
	ExitNode     bool     `json:"ExitNode"`
	SSHHostKeys  []string `json:"SSHHostKeys"`
	Tags         []string `json:"Tags"`
	LastSeen     string   `json:"LastSeen,omitempty"`
	CurAddr      string   `json:"CurAddr,omitempty"`
}

type StatusResponse struct {
	Enabled         bool           `json:"enabled"`
	BackendState    string         `json:"backendState"`
	AuthURL         string         `json:"authURL,omitempty"`
	Hostname        string         `json:"hostname"`
	ControlURL      string         `json:"controlURL,omitempty"`
	Tags            []string       `json:"tags,omitempty"`
	OutboundEnabled bool           `json:"outboundEnabled"`
	SocksAddr       string         `json:"socksAddr,omitempty"`
	HTTPProxyAddr   string         `json:"httpProxyAddr,omitempty"`
	ProxyUsername   string         `json:"proxyUsername,omitempty"`
	ProxyPassword   string         `json:"proxyPassword,omitempty"`
	TailnetName     string         `json:"tailnetName,omitempty"`
	MagicDNSSuffix  string         `json:"magicDNSSuffix,omitempty"`
	Self            *NodeSnapshot  `json:"self,omitempty"`
	Peers           []NodeSnapshot `json:"peers"`
	LastError       string         `json:"lastError,omitempty"`
}

type UpRequest struct {
	Hostname       string   `json:"hostname"`
	ControlURL     string   `json:"controlURL"`
	AuthKey        string   `json:"authKey,omitempty"`
	Tags           []string `json:"tags,omitempty"`
	EnableOutbound bool     `json:"enableOutbound"`
}

type RenameRequest struct {
	Hostname string `json:"hostname"`
}

type PingRequest struct {
	Target string `json:"target"`
}

type PingResponse struct {
	OK         bool    `json:"ok"`
	LatencyMs  float64 `json:"latencyMs,omitempty"`
	Endpoint   string  `json:"endpoint,omitempty"`
	DERPRegion string  `json:"derpRegion,omitempty"`
	Error      string  `json:"error,omitempty"`
}

type proxyCredentials struct {
	username string
	password string
}

func generateProxyCredentials() (proxyCredentials, error) {
	var userBytes [12]byte
	if _, err := rand.Read(userBytes[:]); err != nil {
		return proxyCredentials{}, fmt.Errorf("generate proxy username: %w", err)
	}
	var passBytes [32]byte
	if _, err := rand.Read(passBytes[:]); err != nil {
		return proxyCredentials{}, fmt.Errorf("generate proxy token: %w", err)
	}
	return proxyCredentials{
		username: hex.EncodeToString(userBytes[:]),
		password: hex.EncodeToString(passBytes[:]),
	}, nil
}

func (c proxyCredentials) valid() bool {
	return c.username != "" && c.password != ""
}

func (c proxyCredentials) matches(username, password string) bool {
	if !c.valid() {
		return false
	}
	userOK := subtle.ConstantTimeCompare([]byte(username), []byte(c.username))
	passOK := subtle.ConstantTimeCompare([]byte(password), []byte(c.password))
	return (userOK & passOK) == 1
}

type proxyDialFunc func(ctx context.Context, network, addr string) (net.Conn, error)

type Daemon struct {
	stateRoot string
	sockPath  string

	mu              sync.Mutex
	server          *tsnet.Server
	localClient     *local.Client
	watchCancel     context.CancelFunc
	enabled         bool
	backendState    string
	authURL         string
	hostname        string
	controlURL      string
	tags            []string
	outboundEnabled bool
	lastError       string
	socksListener   net.Listener
	httpListener    net.Listener
	socksAddr       string
	httpProxyAddr   string
	proxyCreds      proxyCredentials
	notifyCh        chan struct{}
}

func NewDaemon(sockPath, stateRoot string) *Daemon {
	return &Daemon{
		sockPath:     sockPath,
		stateRoot:    stateRoot,
		backendState: "Stopped",
		hostname:     defaultHostname(),
		notifyCh:     make(chan struct{}),
	}
}

func defaultHostname() string {
	host, err := os.Hostname()
	if err != nil {
		return "gotoo-mac"
	}
	if idx := strings.IndexByte(host, '.'); idx > 0 {
		host = host[:idx]
	}
	sanitized := sanitizeDNSLabel(host)
	if sanitized == "" {
		return "gotoo-mac"
	}
	candidate := sanitized + "-gotoo"
	if len(candidate) > 63 {
		candidate = strings.TrimRight(candidate[:63], "-")
	}
	if err := validateDNSLabel(candidate); err == nil {
		return candidate
	}
	return sanitized
}

func sanitizeDNSLabel(raw string) string {
	var b strings.Builder
	for _, r := range strings.ToLower(strings.TrimSpace(raw)) {
		if (r >= 'a' && r <= 'z') || (r >= '0' && r <= '9') || r == '-' {
			b.WriteRune(r)
		} else if r == '_' || r == ' ' {
			b.WriteByte('-')
		}
	}
	s := strings.Trim(b.String(), "-")
	for strings.Contains(s, "--") {
		s = strings.ReplaceAll(s, "--", "-")
	}
	if len(s) > 63 {
		s = strings.TrimRight(s[:63], "-")
	}
	return s
}

func validateDNSLabel(label string) error {
	trimmed := strings.TrimSpace(label)
	if trimmed == "" {
		return errors.New("hostname cannot be empty")
	}
	if len(trimmed) > 63 {
		return errors.New("hostname must be 63 characters or fewer")
	}
	if !dnsLabelRegex.MatchString(trimmed) {
		return errors.New("hostname must use ASCII letters, digits, or hyphens with no leading/trailing hyphen")
	}
	return nil
}

func normalizeControlURL(raw string) string {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return ""
	}
	return strings.TrimRight(trimmed, "/")
}

func allowsPlaintextHTTPControlURL(controlURL string) bool {
	trimmed := strings.TrimSpace(controlURL)
	if trimmed == "" {
		return false
	}
	u, err := url.Parse(trimmed)
	if err != nil || u.Hostname() == "" {
		return false
	}
	return strings.ToLower(u.Scheme) == "http"
}

func sanitizeAuthURL(raw, controlURL string) string {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return ""
	}
	u, err := url.Parse(trimmed)
	if err != nil || u.Hostname() == "" {
		return ""
	}
	scheme := strings.ToLower(u.Scheme)
	if scheme == "https" {
		return trimmed
	}
	if scheme == "http" && allowsPlaintextHTTPControlURL(controlURL) {
		return trimmed
	}
	return ""
}

func stateDirForControlURL(stateRoot, controlURL string) string {
	norm := normalizeControlURL(controlURL)
	if norm == "" {
		norm = "https://controlplane.tailscale.com"
	}
	sum := sha256.Sum256([]byte(norm))
	return filepath.Join(stateRoot, "profiles", hex.EncodeToString(sum[:8]))
}

func normalizeTags(tags []string) []string {
	seen := make(map[string]struct{})
	var out []string
	for _, t := range tags {
		trimmed := strings.TrimSpace(t)
		if trimmed == "" {
			continue
		}
		if !strings.HasPrefix(trimmed, "tag:") {
			trimmed = "tag:" + trimmed
		}
		if _, ok := seen[trimmed]; !ok {
			seen[trimmed] = struct{}{}
			out = append(out, trimmed)
		}
	}
	return out
}

func (d *Daemon) signalChangeLocked() {
	close(d.notifyCh)
	d.notifyCh = make(chan struct{})
}

func (d *Daemon) waitChange(timeout time.Duration, pred func(*Daemon) bool) {
	deadline := time.Now().Add(timeout)
	for {
		d.mu.Lock()
		done := pred(d)
		ch := d.notifyCh
		d.mu.Unlock()
		if done {
			return
		}
		rem := time.Until(deadline)
		if rem <= 0 {
			return
		}
		select {
		case <-ch:
		case <-time.After(rem):
			return
		}
	}
}

func (d *Daemon) closeProxiesLocked() {
	if d.socksListener != nil {
		_ = d.socksListener.Close()
		d.socksListener = nil
	}
	if d.httpListener != nil {
		_ = d.httpListener.Close()
		d.httpListener = nil
	}
	d.socksAddr = ""
	d.httpProxyAddr = ""
	d.proxyCreds = proxyCredentials{}
}

func (d *Daemon) stopServerLocked() {
	if d.watchCancel != nil {
		d.watchCancel()
		d.watchCancel = nil
	}
	d.closeProxiesLocked()
	if d.server != nil {
		_ = d.server.Close()
		d.server = nil
	}
	d.localClient = nil
	d.enabled = false
	d.authURL = ""
	d.backendState = "Stopped"
	d.signalChangeLocked()
}

func (d *Daemon) ensureProxiesLocked(ts *tsnet.Server) error {
	return d.ensureProxiesWithDialerLocked(ts.Dial)
}

func (d *Daemon) ensureProxiesWithDialerLocked(dial proxyDialFunc) error {
	if !d.proxyCreds.valid() {
		creds, err := generateProxyCredentials()
		if err != nil {
			return err
		}
		d.proxyCreds = creds
	}
	creds := d.proxyCreds
	socksStarted := false
	if d.socksListener == nil {
		ln, err := net.Listen("tcp", "127.0.0.1:0")
		if err != nil {
			if d.httpListener == nil {
				d.proxyCreds = proxyCredentials{}
			}
			return fmt.Errorf("listen socks5: %w", err)
		}
		d.socksListener = ln
		d.socksAddr = ln.Addr().String()
		socksStarted = true
		go serveSOCKS5(ln, dial, creds)
	}
	if d.httpListener == nil {
		ln, err := net.Listen("tcp", "127.0.0.1:0")
		if err != nil {
			if socksStarted {
				d.closeProxiesLocked()
			}
			return fmt.Errorf("listen http proxy: %w", err)
		}
		d.httpListener = ln
		d.httpProxyAddr = ln.Addr().String()
		go serveHTTPProxy(ln, dial, creds)
	}
	return nil
}

func (d *Daemon) Up(req UpRequest) (StatusResponse, error) {
	hostname := strings.TrimSpace(req.Hostname)
	if hostname == "" {
		hostname = defaultHostname()
	}
	if err := validateDNSLabel(hostname); err != nil {
		return StatusResponse{}, err
	}
	controlURL := normalizeControlURL(req.ControlURL)
	if controlURL != "" {
		u, err := url.Parse(controlURL)
		if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" {
			return StatusResponse{}, errors.New("controlURL must be a valid http:// or https:// URL")
		}
	}
	tags := normalizeTags(req.Tags)
	profileDir := stateDirForControlURL(d.stateRoot, controlURL)
	if err := os.MkdirAll(profileDir, 0o700); err != nil {
		return StatusResponse{}, fmt.Errorf("create state dir: %w", err)
	}

	d.mu.Lock()
	alreadySame := d.server != nil && d.enabled &&
		d.hostname == hostname &&
		d.controlURL == controlURL &&
		slicesEqual(d.tags, tags) &&
		req.AuthKey == ""
	if alreadySame {
		if req.EnableOutbound && !d.outboundEnabled {
			if err := d.ensureProxiesLocked(d.server); err != nil {
				d.lastError = err.Error()
			} else {
				d.outboundEnabled = true
			}
		} else if !req.EnableOutbound && d.outboundEnabled {
			d.closeProxiesLocked()
			d.outboundEnabled = false
		}
		d.mu.Unlock()
		return d.Status(context.Background()), nil
	}

	d.stopServerLocked()
	d.hostname = hostname
	d.controlURL = controlURL
	d.tags = tags
	d.outboundEnabled = req.EnableOutbound
	d.enabled = true
	d.backendState = "Starting"
	d.authURL = ""
	d.lastError = ""

	ts := &tsnet.Server{
		Dir:        profileDir,
		Hostname:   hostname,
		ControlURL: controlURL,
		AuthKey:    strings.TrimSpace(req.AuthKey),
		Logf:       func(string, ...any) {},
	}
	d.server = ts
	d.signalChangeLocked()
	d.mu.Unlock()

	go d.startAndWatch(ts, tags, req.EnableOutbound)

	d.waitChange(2800*time.Millisecond, func(dm *Daemon) bool {
		return !dm.enabled || dm.backendState == "Running" || dm.authURL != "" || dm.backendState == "NeedsMachineAuth" || dm.lastError != ""
	})
	return d.Status(context.Background()), nil
}

func (d *Daemon) startAndWatch(ts *tsnet.Server, tags []string, enableOutbound bool) {
	if err := ts.Start(); err != nil {
		d.mu.Lock()
		if d.server == ts {
			d.lastError = err.Error()
			d.backendState = "Error"
			d.signalChangeLocked()
		}
		d.mu.Unlock()
		return
	}

	lc, err := ts.LocalClient()
	if err != nil {
		d.mu.Lock()
		if d.server == ts {
			d.lastError = err.Error()
			d.backendState = "Error"
			d.signalChangeLocked()
		}
		d.mu.Unlock()
		return
	}

	d.mu.Lock()
	if d.server != ts {
		d.mu.Unlock()
		_ = ts.Close()
		return
	}
	d.localClient = lc
	if enableOutbound {
		if pErr := d.ensureProxiesLocked(ts); pErr != nil {
			d.lastError = pErr.Error()
		}
	}
	watchCtx, cancel := context.WithCancel(context.Background())
	d.watchCancel = cancel
	d.mu.Unlock()

	if len(tags) > 0 {
		if _, err := lc.EditPrefs(watchCtx, &ipn.MaskedPrefs{
			Prefs: ipn.Prefs{
				AdvertiseTags: tags,
			},
			AdvertiseTagsSet: true,
		}); err != nil {
			fmt.Fprintf(os.Stderr, "update advertise tags: %v\n", err)
			d.mu.Lock()
			if d.server == ts {
				d.lastError = err.Error()
				d.signalChangeLocked()
			}
			d.mu.Unlock()
		}
	}

	watcher, err := lc.WatchIPNBus(watchCtx, daemonWatchOpt)
	if err != nil {
		d.mu.Lock()
		if d.server == ts {
			d.lastError = err.Error()
			d.backendState = "Error"
			d.signalChangeLocked()
		}
		d.mu.Unlock()
		return
	}
	defer func() {
		if closeErr := watcher.Close(); closeErr != nil {
			fmt.Fprintf(os.Stderr, "close IPN watcher: %v\n", closeErr)
		}
	}()

	for {
		n, err := watcher.Next()
		if err != nil {
			return
		}
		d.mu.Lock()
		if d.server != ts {
			d.mu.Unlock()
			return
		}
		changed := false
		if n.State != nil {
			newState := n.State.String()
			if d.backendState != newState {
				d.backendState = newState
				changed = true
			}
			if *n.State == ipn.Running {
				d.authURL = ""
				d.lastError = ""
				changed = true
			}
		}
		if n.BrowseToURL != nil {
			sanitized := sanitizeAuthURL(*n.BrowseToURL, d.controlURL)
			if d.authURL != sanitized {
				d.authURL = sanitized
				changed = true
			}
		}
		if n.ErrMessage != nil && *n.ErrMessage != "" {
			d.lastError = *n.ErrMessage
			changed = true
		}
		if changed {
			d.signalChangeLocked()
		}
		d.mu.Unlock()
	}
}

func (d *Daemon) Down() StatusResponse {
	d.mu.Lock()
	d.stopServerLocked()
	d.mu.Unlock()
	return d.Status(context.Background())
}

func (d *Daemon) RequestLogin(ctx context.Context) (StatusResponse, error) {
	d.mu.Lock()
	lc := d.localClient
	enabled := d.enabled
	d.mu.Unlock()
	if !enabled || lc == nil {
		return StatusResponse{}, errors.New("embedded Tailscale is not running")
	}
	callCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	if err := lc.StartLoginInteractive(callCtx); err != nil {
		return StatusResponse{}, err
	}
	d.waitChange(3000*time.Millisecond, func(dm *Daemon) bool {
		return dm.authURL != "" || dm.backendState == "Running"
	})
	return d.Status(ctx), nil
}

func (d *Daemon) Logout(ctx context.Context) (StatusResponse, error) {
	d.mu.Lock()
	lc := d.localClient
	controlURL := d.controlURL
	d.mu.Unlock()

	if lc != nil {
		callCtx, cancel := context.WithTimeout(ctx, 6*time.Second)
		if err := lc.Logout(callCtx); err != nil {
			fmt.Fprintf(os.Stderr, "tailscale logout: %v\n", err)
		}
		cancel()
	}

	d.mu.Lock()
	d.stopServerLocked()
	d.mu.Unlock()

	profileDir := stateDirForControlURL(d.stateRoot, controlURL)
	if err := os.RemoveAll(profileDir); err != nil {
		return d.Status(ctx), fmt.Errorf("remove state dir: %w", err)
	}
	return d.Status(ctx), nil
}

func (d *Daemon) Rename(ctx context.Context, newName string) (StatusResponse, error) {
	trimmed := strings.TrimSpace(newName)
	if err := validateDNSLabel(trimmed); err != nil {
		return StatusResponse{}, err
	}
	d.mu.Lock()
	lc := d.localClient
	d.hostname = trimmed
	d.mu.Unlock()

	if lc != nil {
		callCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
		defer cancel()
		_, err := lc.EditPrefs(callCtx, &ipn.MaskedPrefs{
			Prefs: ipn.Prefs{
				Hostname: trimmed,
			},
			HostnameSet: true,
		})
		if err != nil {
			return StatusResponse{}, err
		}
	}
	return d.Status(ctx), nil
}

func (d *Daemon) Ping(ctx context.Context, target string) PingResponse {
	d.mu.Lock()
	lc := d.localClient
	enabled := d.enabled
	d.mu.Unlock()
	if !enabled || lc == nil {
		return PingResponse{OK: false, Error: "embedded Tailscale is not running"}
	}
	addr, err := netip.ParseAddr(strings.TrimSpace(target))
	if err != nil {
		return PingResponse{OK: false, Error: "invalid Tailscale IP address"}
	}
	callCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	pr, err := lc.Ping(callCtx, addr, tailcfg.PingDisco)
	if err != nil {
		return PingResponse{OK: false, Error: err.Error()}
	}
	if pr.Err != "" {
		return PingResponse{OK: false, Error: pr.Err}
	}
	return PingResponse{
		OK:         true,
		LatencyMs:  pr.LatencySeconds * 1000.0,
		Endpoint:   pr.Endpoint,
		DERPRegion: pr.DERPRegionCode,
	}
}

func (d *Daemon) Status(ctx context.Context) StatusResponse {
	d.mu.Lock()
	resp := StatusResponse{
		Enabled:         d.enabled,
		BackendState:    d.backendState,
		AuthURL:         sanitizeAuthURL(d.authURL, d.controlURL),
		Hostname:        d.hostname,
		ControlURL:      d.controlURL,
		Tags:            append([]string(nil), d.tags...),
		OutboundEnabled: d.outboundEnabled,
		SocksAddr:       d.socksAddr,
		HTTPProxyAddr:   d.httpProxyAddr,
		ProxyUsername:   d.proxyCreds.username,
		ProxyPassword:   d.proxyCreds.password,
		Peers:           []NodeSnapshot{},
		LastError:       d.lastError,
	}
	lc := d.localClient
	d.mu.Unlock()

	if !resp.Enabled || lc == nil {
		return resp
	}

	callCtx, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	st, err := lc.Status(callCtx)
	if err != nil || st == nil {
		return resp
	}

	if st.BackendState != "" {
		resp.BackendState = st.BackendState
	}
	if st.AuthURL != "" {
		resp.AuthURL = sanitizeAuthURL(st.AuthURL, resp.ControlURL)
	}
	if st.CurrentTailnet != nil {
		resp.TailnetName = st.CurrentTailnet.Name
		resp.MagicDNSSuffix = strings.Trim(st.CurrentTailnet.MagicDNSSuffix, ".")
	}
	if st.Self != nil {
		self := convertPeerStatus(st.Self)
		resp.Self = &self
	}
	peers := make([]NodeSnapshot, 0, len(st.Peer))
	for _, p := range st.Peer {
		if p == nil {
			continue
		}
		peers = append(peers, convertPeerStatus(p))
	}
	sort.Slice(peers, func(i, j int) bool {
		if peers[i].Online != peers[j].Online {
			return peers[i].Online
		}
		if peers[i].Active != peers[j].Active {
			return peers[i].Active
		}
		return strings.ToLower(peers[i].HostName) < strings.ToLower(peers[j].HostName)
	})
	resp.Peers = peers
	return resp
}

func convertPeerStatus(p *ipnstate.PeerStatus) NodeSnapshot {
	ips := make([]string, 0, len(p.TailscaleIPs))
	for _, ip := range p.TailscaleIPs {
		ips = append(ips, ip.String())
	}
	var sshKeys []string
	if len(p.SSH_HostKeys) > 0 {
		sshKeys = make([]string, 0, len(p.SSH_HostKeys))
		sshKeys = append(sshKeys, p.SSH_HostKeys...)
	}
	var tags []string
	if p.Tags != nil && p.Tags.Len() > 0 {
		for i := 0; i < p.Tags.Len(); i++ {
			tags = append(tags, p.Tags.At(i))
		}
	}
	var lastSeen string
	if !p.LastSeen.IsZero() {
		lastSeen = p.LastSeen.UTC().Format(time.RFC3339)
	}
	return NodeSnapshot{
		ID:           string(p.ID),
		HostName:     p.HostName,
		DNSName:      p.DNSName,
		TailscaleIPs: ips,
		OS:           p.OS,
		Online:       p.Online,
		Active:       p.Active,
		ExitNode:     p.ExitNode,
		SSHHostKeys:  sshKeys,
		Tags:         tags,
		LastSeen:     lastSeen,
		CurAddr:      p.CurAddr,
	}
}

func (d *Daemon) handleHTTP() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/v1/status", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		writeJSON(w, http.StatusOK, d.Status(r.Context()))
	})
	mux.HandleFunc("/v1/up", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		var req UpRequest
		if err := json.NewDecoder(io.LimitReader(r.Body, 1<<20)).Decode(&req); err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
		resp, err := d.Up(req)
		if err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, resp)
	})
	mux.HandleFunc("/v1/down", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		writeJSON(w, http.StatusOK, d.Down())
	})
	mux.HandleFunc("/v1/login", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		resp, err := d.RequestLogin(r.Context())
		if err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, resp)
	})
	mux.HandleFunc("/v1/logout", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		resp, err := d.Logout(r.Context())
		if err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, resp)
	})
	mux.HandleFunc("/v1/rename", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		var req RenameRequest
		if err := json.NewDecoder(io.LimitReader(r.Body, 64<<10)).Decode(&req); err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
		resp, err := d.Rename(r.Context(), req.Hostname)
		if err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, resp)
	})
	mux.HandleFunc("/v1/ping", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		var req PingRequest
		if err := json.NewDecoder(io.LimitReader(r.Body, 64<<10)).Decode(&req); err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, d.Ping(r.Context(), req.Target))
	})
	mux.HandleFunc("/v1/dial", d.handleDial)
	return mux
}

func (d *Daemon) handleDial(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	host := strings.TrimSpace(r.URL.Query().Get("host"))
	portStr := strings.TrimSpace(r.URL.Query().Get("port"))
	port, err := strconv.Atoi(portStr)
	if host == "" || err != nil || port < 1 || port > 65535 {
		http.Error(w, "invalid host or port", http.StatusBadRequest)
		return
	}

	d.mu.Lock()
	ts := d.server
	enabled := d.enabled
	outbound := d.outboundEnabled
	d.mu.Unlock()
	if !enabled || ts == nil {
		http.Error(w, "embedded tailscale is not running", http.StatusServiceUnavailable)
		return
	}
	if !outbound {
		http.Error(w, "tailnet outbound access is disabled", http.StatusForbidden)
		return
	}

	dialCtx, cancel := context.WithTimeout(r.Context(), 12*time.Second)
	defer cancel()
	remoteConn, err := ts.Dial(dialCtx, "tcp", net.JoinHostPort(host, strconv.Itoa(port)))
	if err != nil {
		http.Error(w, err.Error(), http.StatusBadGateway)
		return
	}

	hj, ok := w.(http.Hijacker)
	if !ok {
		_ = remoteConn.Close()
		http.Error(w, "hijack unsupported", http.StatusInternalServerError)
		return
	}
	clientConn, bufRW, err := hj.Hijack()
	if err != nil {
		_ = remoteConn.Close()
		return
	}

	_, _ = io.WriteString(clientConn, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: gotoo-dial-v1\r\nConnection: Upgrade\r\n\r\n")
	if bufRW.Reader.Buffered() > 0 {
		buffered := make([]byte, bufRW.Reader.Buffered())
		n, _ := bufRW.Read(buffered)
		if n > 0 {
			_, _ = remoteConn.Write(buffered[:n])
		}
	}

	bridgeConns(clientConn, remoteConn)
}

func bridgeConns(a, b net.Conn) {
	var wg sync.WaitGroup
	wg.Add(2)
	go func() {
		defer wg.Done()
		_, _ = io.Copy(b, a)
		closeWrite(b)
	}()
	go func() {
		defer wg.Done()
		_, _ = io.Copy(a, b)
		closeWrite(a)
	}()
	wg.Wait()
	_ = a.Close()
	_ = b.Close()
}

func closeWrite(c net.Conn) {
	if cw, ok := c.(interface{ CloseWrite() error }); ok {
		_ = cw.CloseWrite()
	}
}

func serveSOCKS5(ln net.Listener, dial proxyDialFunc, creds proxyCredentials) {
	for {
		c, err := ln.Accept()
		if err != nil {
			return
		}
		go handleSOCKS5Conn(c, dial, creds)
	}
}

func handleSOCKS5Conn(c net.Conn, dial proxyDialFunc, creds proxyCredentials) {
	defer func() {
		if err := c.Close(); err != nil && !errors.Is(err, net.ErrClosed) {
			fmt.Fprintf(os.Stderr, "close socks5 conn: %v\n", err)
		}
	}()
	_ = c.SetDeadline(time.Now().Add(15 * time.Second))

	var hdr [2]byte
	if _, err := io.ReadFull(c, hdr[:]); err != nil || hdr[0] != 0x05 {
		return
	}
	methods := make([]byte, int(hdr[1]))
	if _, err := io.ReadFull(c, methods); err != nil {
		return
	}
	hasUserPass := false
	for _, m := range methods {
		if m == 0x02 {
			hasUserPass = true
			break
		}
	}
	if !hasUserPass || !creds.valid() {
		_, _ = c.Write([]byte{0x05, 0xFF})
		return
	}
	if _, err := c.Write([]byte{0x05, 0x02}); err != nil {
		return
	}

	// RFC 1929 username/password subnegotiation.
	var authHdr [2]byte
	if _, err := io.ReadFull(c, authHdr[:]); err != nil {
		return
	}
	if authHdr[0] != 0x01 {
		_, _ = c.Write([]byte{0x01, 0x01})
		return
	}
	uname := make([]byte, int(authHdr[1]))
	if _, err := io.ReadFull(c, uname); err != nil {
		return
	}
	var plen [1]byte
	if _, err := io.ReadFull(c, plen[:]); err != nil {
		return
	}
	passwd := make([]byte, int(plen[0]))
	if _, err := io.ReadFull(c, passwd); err != nil {
		return
	}
	if !creds.matches(string(uname), string(passwd)) {
		_, _ = c.Write([]byte{0x01, 0x01})
		return
	}
	if _, err := c.Write([]byte{0x01, 0x00}); err != nil {
		return
	}

	var req [4]byte
	if _, err := io.ReadFull(c, req[:]); err != nil || req[0] != 0x05 {
		return
	}
	if req[1] != 0x01 {
		_, _ = c.Write([]byte{0x05, 0x07, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
		return
	}

	var host string
	switch req[3] {
	case 0x01:
		var ip [4]byte
		if _, err := io.ReadFull(c, ip[:]); err != nil {
			return
		}
		host = net.IP(ip[:]).String()
	case 0x03:
		var l [1]byte
		if _, err := io.ReadFull(c, l[:]); err != nil {
			return
		}
		dom := make([]byte, int(l[0]))
		if _, err := io.ReadFull(c, dom); err != nil {
			return
		}
		host = string(dom)
	case 0x04:
		var ip [16]byte
		if _, err := io.ReadFull(c, ip[:]); err != nil {
			return
		}
		host = net.IP(ip[:]).String()
	default:
		_, _ = c.Write([]byte{0x05, 0x08, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
		return
	}

	var portBytes [2]byte
	if _, err := io.ReadFull(c, portBytes[:]); err != nil {
		return
	}
	port := binary.BigEndian.Uint16(portBytes[:])
	_ = c.SetDeadline(time.Time{})

	ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
	defer cancel()
	remoteConn, err := dial(ctx, "tcp", net.JoinHostPort(host, strconv.Itoa(int(port))))
	if err != nil {
		_, _ = c.Write([]byte{0x05, 0x05, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
		return
	}
	if _, err := c.Write([]byte{0x05, 0x00, 0x00, 0x01, 0, 0, 0, 0, 0, 0}); err != nil {
		_ = remoteConn.Close()
		return
	}
	bridgeConns(c, remoteConn)
}

func authorizeProxyRequest(r *http.Request, creds proxyCredentials) bool {
	if !creds.valid() {
		return false
	}
	auth := r.Header.Get("Proxy-Authorization")
	const prefix = "basic "
	if len(auth) <= len(prefix) || !strings.EqualFold(auth[:len(prefix)], prefix) {
		return false
	}
	decoded, err := base64.StdEncoding.DecodeString(strings.TrimSpace(auth[len(prefix):]))
	if err != nil {
		return false
	}
	user, pass, ok := strings.Cut(string(decoded), ":")
	if !ok {
		return false
	}
	return creds.matches(user, pass)
}

func serveHTTPProxy(ln net.Listener, dial proxyDialFunc, creds proxyCredentials) {
	transport := &http.Transport{
		DialContext: func(ctx context.Context, network, addr string) (net.Conn, error) {
			dialCtx, cancel := context.WithTimeout(ctx, 12*time.Second)
			defer cancel()
			return dial(dialCtx, network, addr)
		},
		IdleConnTimeout:       30 * time.Second,
		ResponseHeaderTimeout: 30 * time.Second,
	}
	defer transport.CloseIdleConnections()

	srv := &http.Server{
		ReadHeaderTimeout: 10 * time.Second,
		Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if !authorizeProxyRequest(r, creds) {
				w.Header().Set("Proxy-Authenticate", `Basic realm="gotoo-tsnet"`)
				http.Error(w, "proxy authentication required", http.StatusProxyAuthRequired)
				return
			}
			if r.Method == http.MethodConnect {
				handleHTTPConnect(w, r, dial)
				return
			}
			handleHTTPForward(w, r, transport)
		}),
	}
	if err := srv.Serve(ln); err != nil && !errors.Is(err, http.ErrServerClosed) && !errors.Is(err, net.ErrClosed) {
		fmt.Fprintf(os.Stderr, "http proxy serve: %v\n", err)
	}
}

func handleHTTPConnect(w http.ResponseWriter, r *http.Request, dial proxyDialFunc) {
	ctx, cancel := context.WithTimeout(r.Context(), 12*time.Second)
	defer cancel()
	remoteConn, err := dial(ctx, "tcp", r.Host)
	if err != nil {
		http.Error(w, err.Error(), http.StatusBadGateway)
		return
	}
	hj, ok := w.(http.Hijacker)
	if !ok {
		_ = remoteConn.Close()
		http.Error(w, "hijack unsupported", http.StatusInternalServerError)
		return
	}
	clientConn, bufRW, err := hj.Hijack()
	if err != nil {
		_ = remoteConn.Close()
		return
	}
	_, _ = io.WriteString(clientConn, "HTTP/1.1 200 Connection Established\r\n\r\n")
	if bufRW.Reader.Buffered() > 0 {
		buffered := make([]byte, bufRW.Reader.Buffered())
		n, _ := bufRW.Read(buffered)
		if n > 0 {
			_, _ = remoteConn.Write(buffered[:n])
		}
	}
	bridgeConns(clientConn, remoteConn)
}

func handleHTTPForward(w http.ResponseWriter, r *http.Request, tr *http.Transport) {
	outReq := r.Clone(r.Context())
	outReq.RequestURI = ""
	outReq.Header.Del("Proxy-Connection")
	outReq.Header.Del("Proxy-Authenticate")
	outReq.Header.Del("Proxy-Authorization")

	resp, err := tr.RoundTrip(outReq)
	if err != nil {
		http.Error(w, err.Error(), http.StatusBadGateway)
		return
	}
	defer func() {
		if closeErr := resp.Body.Close(); closeErr != nil {
			fmt.Fprintf(os.Stderr, "close proxy response body: %v\n", closeErr)
		}
	}()
	for k, vals := range resp.Header {
		for _, v := range vals {
			w.Header().Add(k, v)
		}
	}
	w.WriteHeader(resp.StatusCode)
	_, _ = io.Copy(w, resp.Body)
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	if err := json.NewEncoder(w).Encode(v); err != nil {
		fmt.Fprintf(os.Stderr, "encode json response: %v\n", err)
	}
}

func writeError(w http.ResponseWriter, status int, msg string) {
	writeJSON(w, status, map[string]string{"error": msg})
}

func slicesEqual(a, b []string) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

func runDaemon(args []string) int {
	fs := flag.NewFlagSet("daemon", flag.ContinueOnError)
	sockPath := fs.String("socket", "", "unix domain socket path")
	stateRoot := fs.String("state-root", "", "tailscale state root directory")
	if err := fs.Parse(args); err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 2
	}
	if strings.TrimSpace(*sockPath) == "" || strings.TrimSpace(*stateRoot) == "" {
		fmt.Fprintln(os.Stderr, "--socket and --state-root are required")
		return 2
	}
	if err := os.MkdirAll(filepath.Dir(*sockPath), 0o700); err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	if err := os.MkdirAll(*stateRoot, 0o700); err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	_ = os.Remove(*sockPath)

	ln, err := net.Listen("unix", *sockPath)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	if err := os.Chmod(*sockPath, 0o600); err != nil {
		_ = ln.Close()
		fmt.Fprintln(os.Stderr, err)
		return 1
	}

	daemon := NewDaemon(*sockPath, *stateRoot)
	srv := &http.Server{
		Handler:           daemon.handleHTTP(),
		ReadHeaderTimeout: 10 * time.Second,
	}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	// Exit automatically when parent closes stdin pipe.
	go func() {
		_, _ = io.Copy(io.Discard, os.Stdin)
		stop()
	}()

	go func() {
		<-ctx.Done()
		daemon.Down()
		shutCtx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		_ = srv.Shutdown(shutCtx)
		cancel()
		_ = ln.Close()
		_ = os.Remove(*sockPath)
	}()

	if err := srv.Serve(ln); err != nil && !errors.Is(err, http.ErrServerClosed) && !errors.Is(err, net.ErrClosed) {
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	return 0
}

func runDial(args []string) int {
	fs := flag.NewFlagSet("dial", flag.ContinueOnError)
	sockPath := fs.String("socket", "", "unix domain socket path")
	if err := fs.Parse(args); err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 2
	}
	rest := fs.Args()
	if strings.TrimSpace(*sockPath) == "" || len(rest) != 2 {
		fmt.Fprintln(os.Stderr, "usage: gotoo-tsnet dial --socket <path> <host> <port>")
		return 2
	}
	host := strings.TrimSpace(rest[0])
	port, err := strconv.Atoi(strings.TrimSpace(rest[1]))
	if host == "" || err != nil || port < 1 || port > 65535 {
		fmt.Fprintln(os.Stderr, "invalid host or port")
		return 2
	}

	conn, err := net.DialTimeout("unix", *sockPath, 5*time.Second)
	if err != nil {
		fmt.Fprintf(os.Stderr, "connect gotoo-tsnet daemon: %v\n", err)
		return 1
	}
	defer func() {
		if closeErr := conn.Close(); closeErr != nil && !errors.Is(closeErr, net.ErrClosed) {
			fmt.Fprintf(os.Stderr, "close dial conn: %v\n", closeErr)
		}
	}()

	reqStr := fmt.Sprintf(
		"POST /v1/dial?host=%s&port=%d HTTP/1.1\r\nHost: localhost\r\nConnection: Upgrade\r\nUpgrade: gotoo-dial-v1\r\n\r\n",
		url.QueryEscape(host),
		port,
	)
	if _, err := io.WriteString(conn, reqStr); err != nil {
		fmt.Fprintf(os.Stderr, "send dial request: %v\n", err)
		return 1
	}

	reader := bufio.NewReader(conn)
	statusLine, err := reader.ReadString('\n')
	if err != nil {
		fmt.Fprintf(os.Stderr, "read dial response: %v\n", err)
		return 1
	}
	var hdrBuf bytes.Buffer
	for {
		line, err := reader.ReadString('\n')
		if err != nil {
			fmt.Fprintf(os.Stderr, "read dial headers: %v\n", err)
			return 1
		}
		if line == "\r\n" || line == "\n" {
			break
		}
		hdrBuf.WriteString(line)
	}
	if !strings.Contains(statusLine, " 101 ") {
		body, _ := io.ReadAll(io.LimitReader(reader, 2048))
		msg := strings.TrimSpace(string(body))
		if msg == "" {
			msg = strings.TrimSpace(statusLine)
		}
		fmt.Fprintf(os.Stderr, "tailnet dial failed: %s\n", msg)
		return 1
	}

	doneCh := make(chan struct{}, 2)
	go func() {
		_, _ = io.Copy(conn, os.Stdin)
		closeWrite(conn)
		doneCh <- struct{}{}
	}()
	go func() {
		_, _ = io.Copy(os.Stdout, reader)
		doneCh <- struct{}{}
	}()

	<-doneCh
	return 0
}

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, "usage: gotoo-tsnet <daemon|dial|version> [flags]")
		os.Exit(2)
	}
	switch os.Args[1] {
	case "version":
		fmt.Printf("gotoo-tsnet %s\n", helperVersion)
	case "daemon":
		os.Exit(runDaemon(os.Args[2:]))
	case "dial":
		os.Exit(runDial(os.Args[2:]))
	default:
		fmt.Fprintf(os.Stderr, "unknown command: %s\n", os.Args[1])
		os.Exit(2)
	}
}
