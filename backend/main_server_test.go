package main

// Coverage for the server's connection timeouts (backend/main.go).
//
// main() previously called http.ListenAndServe(addr, handler) directly, and a
// zero http.Server has every timeout disabled: ReadHeaderTimeout,
// ReadTimeout, WriteTimeout and IdleTimeout all unset. For a public,
// unauthenticated service that is a Slowloris surface — a client can open a
// connection and trickle bytes forever, holding a socket (and, once headers
// parse, a handler goroutine) at no cost. These tests pin the policy so a
// future refactor back to a bare ListenAndServe, or a dropped field, fails
// here instead of in production. Stdlib only — no new dependency, and nothing
// binds a port.

import (
	"net/http"
	"testing"
	"time"
)

func TestNewHTTPServerSetsTimeouts(t *testing.T) {
	handler := http.NewServeMux()
	srv := newHTTPServer(":8080", handler)

	if srv.Addr != ":8080" {
		t.Errorf("Addr = %q, want \":8080\"", srv.Addr)
	}
	if srv.Handler == nil {
		t.Fatal("Handler is nil; the mux would not be served")
	}
	// A missing timeout here is the exact regression this guards: Slowloris
	// needs only one unbounded phase to hold a socket open.
	for _, tc := range []struct {
		name string
		got  time.Duration
		want time.Duration
	}{
		{"ReadHeaderTimeout", srv.ReadHeaderTimeout, 10 * time.Second},
		{"ReadTimeout", srv.ReadTimeout, 60 * time.Second},
		{"WriteTimeout", srv.WriteTimeout, 60 * time.Second},
		{"IdleTimeout", srv.IdleTimeout, 120 * time.Second},
	} {
		if tc.got != tc.want {
			t.Errorf("%s = %v, want %v", tc.name, tc.got, tc.want)
		}
		if tc.got <= 0 {
			t.Errorf("%s = %v, want a positive bound (zero disables it)", tc.name, tc.got)
		}
	}
}

// The header bound is what stops a slowloris trickle before any body is read,
// so it must be the tightest of the four — a header timeout looser than the
// full-request timeout would be pointless.
func TestReadHeaderTimeoutIsTightest(t *testing.T) {
	srv := newHTTPServer(":8080", http.NewServeMux())
	if srv.ReadHeaderTimeout > srv.ReadTimeout {
		t.Fatalf("ReadHeaderTimeout (%v) is looser than ReadTimeout (%v); the header guard is then dead weight",
			srv.ReadHeaderTimeout, srv.ReadTimeout)
	}
	// The HUD polls every 20s, so keep-alive must outlive a poll interval or
	// every refresh would pay a fresh TCP+TLS handshake.
	if srv.IdleTimeout <= 20*time.Second {
		t.Fatalf("IdleTimeout = %v, want more than the HUD's 20s poll interval", srv.IdleTimeout)
	}
}
