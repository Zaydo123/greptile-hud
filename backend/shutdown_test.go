package main

// Coverage for the server's shutdown drain (backend/main.go).
//
// main() used to call ListenAndServe and nothing else, so the process died the
// instant Render sent SIGTERM on a deploy: a status, banner or usage write that
// had already been accepted could be cut off mid-handler and never land, and
// the HUD would silently lose it. serveUntilShutdown now stops accepting
// connections and waits for the requests already in the handlers. These tests
// run against a loopback listener on an ephemeral port — stdlib only, no new
// dependency, nothing that leaves the machine.

import (
	"context"
	"io"
	"net"
	"net/http"
	"os"
	"strings"
	"testing"
	"time"
)

// listener is a bound-but-not-served loopback listener, so the tests never
// guess an address or collide with a real service.
func listener(t *testing.T) net.Listener {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	return ln
}

// The whole point of the change: a request that is already in a handler when
// the shutdown signal arrives must still get its response.
func TestServeUntilShutdownDrainsInFlightRequest(t *testing.T) {
	ln := listener(t)
	entered := make(chan struct{})
	release := make(chan struct{})
	handler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		close(entered)
		<-release // hold the request open, the way a slow query would
		w.WriteHeader(http.StatusOK)
		_, _ = io.WriteString(w, "landed")
	})

	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() { done <- serveUntilShutdown(ctx, newHTTPServer(ln.Addr().String(), handler), ln, 5*time.Second) }()

	type result struct {
		body string
		err  error
	}
	resc := make(chan result, 1)
	go func() {
		resp, err := http.Get("http://" + ln.Addr().String() + "/")
		if err != nil {
			resc <- result{err: err}
			return
		}
		defer resp.Body.Close()
		body, err := io.ReadAll(resp.Body)
		resc <- result{body: string(body), err: err}
	}()

	<-entered
	cancel() // SIGTERM lands while the handler is still running

	// The drain's signature: the listener is closed to new work while the
	// request already in the handler keeps running. If Shutdown never runs,
	// this dial keeps succeeding and the test fails below.
	refused := false
	for deadline := time.Now().Add(2 * time.Second); time.Now().Before(deadline); time.Sleep(10 * time.Millisecond) {
		if c, err := net.Dial("tcp", ln.Addr().String()); err != nil {
			refused = true
			break
		} else if _, err := c.Write([]byte("GET / HTTP/1.1\r\nHost: x\r\n\r\n")); err != nil {
			refused = true
			c.Close()
			break
		} else {
			c.Close()
		}
	}
	if !refused {
		t.Fatal("new connections were still accepted mid-drain; Shutdown did not close the listener")
	}

	close(release) // ...then the in-flight handler finishes

	got := <-resc
	if got.err != nil {
		t.Fatalf("in-flight request failed during shutdown: %v (the drain did not run)", got.err)
	}
	if got.body != "landed" {
		t.Fatalf("in-flight response body = %q, want %q", got.body, "landed")
	}
	// A clean drain reports nil, not Serve's ErrServerClosed: main treats a
	// non-nil error here as fatal.
	if err := <-done; err != nil {
		t.Fatalf("serveUntilShutdown returned %v after a clean drain, want nil", err)
	}
}

// After the drain the port is free — a deploy's replacement can bind it, and a
// client can no longer be queued against the old process.
func TestServeUntilShutdownStopsAcceptingNewRequests(t *testing.T) {
	ln := listener(t)
	addr := ln.Addr().String()
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() {
		done <- serveUntilShutdown(ctx, newHTTPServer(addr, http.NewServeMux()), ln, 5*time.Second)
	}()

	// Prove it is actually serving before pulling it out from under the client.
	if resp, err := http.Get("http://" + addr + "/"); err != nil {
		cancel()
		t.Fatalf("request before shutdown: %v", err)
	} else {
		resp.Body.Close()
	}

	cancel()
	if err := <-done; err != nil {
		t.Fatalf("serveUntilShutdown returned %v, want nil", err)
	}
	if _, err := net.Listen("tcp", addr); err != nil {
		t.Fatalf("port %s still held after shutdown: %v", addr, err)
	}
}

// A handler that outlives the grace period must not hold the process forever:
// Shutdown gives up and reports the deadline, which main logs instead of
// hanging until Render's SIGKILL.
func TestServeUntilShutdownGivesUpAtGrace(t *testing.T) {
	ln := listener(t)
	entered := make(chan struct{})
	blocked := make(chan struct{})
	defer close(blocked)
	handler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		close(entered)
		<-blocked
	})

	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() {
		done <- serveUntilShutdown(ctx, newHTTPServer(ln.Addr().String(), handler), ln, 100*time.Millisecond)
	}()

	clientDone := make(chan struct{})
	go func() {
		defer close(clientDone)
		_, _ = http.Get("http://" + ln.Addr().String() + "/") // client sees the closed connection
	}()
	<-entered
	cancel()

	select {
	case err := <-done:
		if err == nil {
			t.Fatal("serveUntilShutdown returned nil while a handler was still blocked, want the grace deadline")
		}
	case <-time.After(10 * time.Second):
		t.Fatal("serveUntilShutdown never returned; a stuck handler would hang the deploy")
	}
}

// The grace value is policy, like the HTTP timeouts: positive so a drain
// actually waits, and short enough that Render's SIGKILL can never race it.
func TestShutdownGraceIsBounded(t *testing.T) {
	if shutdownGrace <= 0 {
		t.Fatal("shutdownGrace is not positive; Shutdown would return immediately")
	}
	if shutdownGrace > 30*time.Second {
		t.Fatalf("shutdownGrace = %v, want <= 30s so a stuck request cannot outlive the deploy restart", shutdownGrace)
	}
	// The drain has to outlast the longest request the service accepts (60s
	// ReadTimeout can cut a read off, but a handler that is already running
	// finishes in a query's time), so a sub-second grace would be cosmetic.
	if shutdownGrace < time.Second {
		t.Fatalf("shutdownGrace = %v, too short to let a handler finish", shutdownGrace)
	}
}

// main() itself is not unit-testable, so pin the wiring as source text: the
// signal context, the drain call, and the fact that a drained server no longer
// terminates the process. A refactor back to a bare ListenAndServe would skip
// the drain while every test above still passed.
func TestMainWiresSignalsIntoTheDrain(t *testing.T) {
	src, err := os.ReadFile("main.go")
	if err != nil {
		t.Fatalf("read main.go: %v", err)
	}
	text := string(src)
	for _, want := range []struct{ pattern, why string }{
		{`signal.NotifyContext(`, "main no longer turns SIGTERM into a context, so Shutdown is never called"},
		{`syscall.SIGTERM`, "SIGTERM is what Render sends on a deploy; without it the drain only fires on Ctrl-C"},
		{`serveUntilShutdown(ctx, newHTTPServer(`, "main no longer serves through the draining helper"},
		{`errors.Is(err, http.ErrServerClosed)`, "a clean drain returns nil, but Serve's ErrServerClosed must never be treated as fatal"},
	} {
		if !strings.Contains(text, want.pattern) {
			t.Fatalf("main.go is missing %q: %s", want.pattern, want.why)
		}
	}
	// Unused if it came back: ListenAndServe can only return after the process
	// is already going down, which is the bug this change removed.
	if strings.Contains(text, "ListenAndServe(") {
		t.Fatal("main.go calls ListenAndServe again; that skips the drain")
	}
}
