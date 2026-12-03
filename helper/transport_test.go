package main

import (
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/rs/zerolog"
	"go.mau.fi/mautrix-gmessages/pkg/libgm"
)

func TestHostAllowed(t *testing.T) {
	allowed := []string{"messages.google.com", "instantmessaging-pa.googleapis.com",
		"INSTANTMESSAGING-PA.CLIENTS6.GOOGLE.COM."}
	refused := []string{"example.com", "google.com.evil.net", "evilgoogle.com", "notgoogleapis.com",
		"127.0.0.1", "::1", "142.250.72.14", "", "localhost", "googleusercontent.com.attacker.io",
		"storage.googleapis.com", "lh3.googleusercontent.com", "sites.google.com", "google.com",
		"fonts.gstatic.com", "x.messages.google.com"}
	for _, h := range allowed {
		if !hostAllowed(h) {
			t.Errorf("%q should be allowed", h)
		}
	}
	for _, h := range refused {
		if hostAllowed(h) {
			t.Errorf("%q should be refused", h)
		}
	}
}

// TestGuardRefusesExampleCom proves the client libgm is handed refuses a non-Google host
// at the transport, before any connection is made.
func TestGuardRefusesExampleCom(t *testing.T) {
	client := guardedHTTPSettings().Compile()
	resp, err := client.Get("https://example.com/")
	if resp != nil {
		resp.Body.Close()
	}
	if err == nil || !errors.Is(err, errHostRefused) {
		t.Fatalf("expected host refusal, got err=%v", err)
	}
}

func TestGuardRefusesPlainHTTPAndLocalServer(t *testing.T) {
	hit := false
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { hit = true }))
	defer srv.Close()
	client := guardedHTTPSettings().Compile()
	for _, url := range []string{srv.URL, "http://messages.google.com/"} {
		resp, err := client.Get(url)
		if resp != nil {
			resp.Body.Close()
		}
		if !errors.Is(err, errHostRefused) {
			t.Errorf("%s: expected host refusal, got %v", url, err)
		}
	}
	if hit {
		t.Fatal("local test server was reached")
	}
}

func TestGuardedDialRefuses(t *testing.T) {
	_, err := guardedDial(0)(t.Context(), "tcp", "example.com:443")
	if !errors.Is(err, errHostRefused) {
		t.Fatalf("expected dial refusal, got %v", err)
	}
}

// TestLibgmClientUsesGuard checks the guard is wired through libgm itself: a
// libgm client built the way core.go builds it cannot reach example.com.
func TestLibgmClientUsesGuard(t *testing.T) {
	cli := libgm.NewClient(libgm.NewAuthData(), nil, zerolog.Nop(), guardedHTTPSettings())
	_, err := cli.DownloadAvatar(t.Context(), "https://example.com/avatar.png")
	if !errors.Is(err, errHostRefused) {
		t.Fatalf("expected libgm request to example.com to be refused, got %v", err)
	}
}
