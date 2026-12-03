package main

import (
	"context"
	"errors"
	"fmt"
	"net"
	"net/http"
	"strings"
	"time"

	"go.mau.fi/util/exhttp"
)

// allowedHosts are the only hosts the helper may talk to (PROTOCOL.md security
// rule 5): exactly the ones libgm's own endpoint constants name (util/paths.go).
// Whole Google domains would also admit Cloud Storage buckets and
// user-hosted content that anyone can write to, so nothing broader is allowed.
// A refused host is logged with its name, so a new endpoint shows up in
// Diagnostics rather than failing silently.
var allowedHosts = map[string]bool{
	"messages.google.com":                     true,
	"instantmessaging-pa.googleapis.com":      true,
	"instantmessaging-pa.clients6.google.com": true,
}

var errHostRefused = errors.New("host refused by relay-core network guard")

// hostAllowed reports whether host is one of the allowed hosts.
// IP literals are always refused.
func hostAllowed(host string) bool {
	host = strings.TrimSuffix(strings.ToLower(host), ".")
	if host == "" || net.ParseIP(host) != nil {
		return false
	}
	return allowedHosts[host]
}

// guardTransport refuses any request whose URL is not https to an allowed host.
// It sees every hop, redirects included, because http.Client sends each through it.
type guardTransport struct {
	next http.RoundTripper
}

func (g *guardTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	if req.URL == nil || req.URL.Scheme != "https" || !hostAllowed(req.URL.Hostname()) {
		if req.Body != nil {
			_ = req.Body.Close()
		}
		host := ""
		if req.URL != nil {
			host = req.URL.Hostname()
		}
		return nil, fmt.Errorf("%w: %q", errHostRefused, host)
	}
	return g.next.RoundTrip(req)
}

// guardedDial is the second line: even a request that slipped past the
// RoundTripper can only open a TCP connection to an allowed host name.
func guardedDial(timeout time.Duration) exhttp.DialerFunc {
	dialer := &net.Dialer{Timeout: timeout, KeepAlive: 30 * time.Second}
	return func(ctx context.Context, network, addr string) (net.Conn, error) {
		host, _, err := net.SplitHostPort(addr)
		if err != nil {
			return nil, fmt.Errorf("%w: bad address", errHostRefused)
		}
		if !hostAllowed(host) {
			return nil, fmt.Errorf("%w: %q", errHostRefused, host)
		}
		return dialer.DialContext(ctx, network, addr)
	}
}

// guardedHTTPSettings is passed to libgm.NewClient; libgm compiles both its
// normal and long-poll http.Client from it, so every request goes through the guard.
func guardedHTTPSettings() exhttp.ClientSettings {
	settings := exhttp.SensibleClientSettings
	settings.TransportOverride = func(cs exhttp.ClientSettings) http.RoundTripper {
		transport := &http.Transport{
			Proxy:                 nil, // never honour proxy environment variables
			DialContext:           guardedDial(10 * time.Second),
			TLSHandshakeTimeout:   cs.TLSHandshakeTimeout,
			ResponseHeaderTimeout: cs.ResponseHeaderTimeout,
			IdleConnTimeout:       cs.IdleConnTimeout,
			ForceAttemptHTTP2:     true,
			MaxIdleConnsPerHost:   4,
		}
		return &guardTransport{next: transport}
	}
	return settings
}
