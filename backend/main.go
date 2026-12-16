package main

import (
	"context"
	"database/sql"
	_ "embed"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"
)

//go:embed site/index.html
var landingHTML []byte

var logger = log.New(os.Stderr, "", log.LstdFlags)

func logf(format string, args ...any) {
	logger.Printf(format, args...)
}

type config struct {
	port        string
	databaseURL string
}

func loadConfig() config {
	return config{
		port:        envOr("PORT", "8080"),
		databaseURL: os.Getenv("DATABASE_URL"),
	}
}

func (c config) validate() error {
	if c.databaseURL == "" {
		return fmt.Errorf("DATABASE_URL is required")
	}
	return nil
}

type server struct {
	db *sql.DB
}

func main() {
	cfg := loadConfig()
	if err := cfg.validate(); err != nil {
		logger.Fatalf("config error: %v", err)
	}

	db, err := openDB(cfg.databaseURL)
	if err != nil {
		logger.Fatalf("database: %v", err)
	}
	defer db.Close()

	s := &server{db: db}

	handler := logRequests(newMux(s))
	addr := ":" + cfg.port

	// Render sends SIGTERM before every deploy. Without a drain, the process
	// dies mid-flight and a HUD write that was already accepted (status,
	// banner, usage upload) never lands. Signalling a context instead lets
	// Shutdown finish the requests that are already in the handlers while
	// refusing new connections, so a deploy looks like a slow poll, not a
	// dropped write.
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	ln, err := net.Listen("tcp", addr)
	if err != nil {
		logger.Fatalf("listen: %v", err)
	}
	logf("vibecoders server listening on %s", ln.Addr())
	err = serveUntilShutdown(ctx, newHTTPServer(addr, handler), ln, shutdownGrace)
	if err != nil && !errors.Is(err, http.ErrServerClosed) {
		logger.Fatalf("server: %v", err)
	}
	logf("server stopped")
}

// shutdownGrace bounds the drain. It is generous next to the slowest handler
// (a single query, or a 300 KB avatar read) but well under Render's kill
// window, so a stuck request can never hold the process past its replacement.
const shutdownGrace = 10 * time.Second

// serveUntilShutdown serves on ln until ctx is cancelled, then stops accepting
// connections and waits up to grace for the requests already in handlers to
// finish. It is factored out of main so the drain is testable without a
// signal: Serve's own result is returned unchanged, and a clean shutdown
// returns nil rather than http.ErrServerClosed.
func serveUntilShutdown(ctx context.Context, srv *http.Server, ln net.Listener, grace time.Duration) error {
	// Buffered, so the serving goroutine can always report and exit even when
	// the drain path no longer reads from it.
	errc := make(chan error, 1)
	go func() { errc <- srv.Serve(ln) }()

	select {
	case err := <-errc:
		return err // failed to serve: a bind error, already closed, etc.
	case <-ctx.Done():
	}

	sctx, cancel := context.WithTimeout(context.Background(), grace)
	defer cancel()
	if err := srv.Shutdown(sctx); err != nil {
		return err
	}
	return nil
}

// Connection timeouts for the public HTTP server. The service is
// unauthenticated and reachable from the internet, so a bare ListenAndServe
// (a zero http.Server has every timeout disabled) lets a client hold a socket
// open forever by trickling a request — classic Slowloris. These bound each
// phase without constraining real use: the largest request body is a 300 KB
// avatar, and the HUD polls small JSON every 20s, so a slow client has only
// ever been an attack here.
const (
	// httpReadHeaderTimeout bounds request-line + headers.
	httpReadHeaderTimeout = 10 * time.Second
	// httpReadTimeout bounds the whole request, body included.
	httpReadTimeout = 60 * time.Second
	// httpWriteTimeout bounds writing the response. Generous, because it also
	// caps how long a stalled reader can keep the handler's goroutine.
	httpWriteTimeout = 60 * time.Second
	// httpIdleTimeout keeps a keep-alive connection between the HUD's 20s
	// polls alive without holding an unused one for hours.
	httpIdleTimeout = 120 * time.Second
)

// newHTTPServer builds the server with those timeouts set. It is factored out
// of main so the policy is unit-testable without binding a port.
func newHTTPServer(addr string, handler http.Handler) *http.Server {
	return &http.Server{
		Addr:              addr,
		Handler:           handler,
		ReadHeaderTimeout: httpReadHeaderTimeout,
		ReadTimeout:       httpReadTimeout,
		WriteTimeout:      httpWriteTimeout,
		IdleTimeout:       httpIdleTimeout,
	}
}

// newMux wires every route onto a fresh ServeMux. It is extracted from main so
// the routing surface (landing page, /api/health, 404 and method handling) is
// unit-testable without a live Postgres.
func newMux(s *server) *http.ServeMux {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /api/health", func(w http.ResponseWriter, r *http.Request) {
		if err := s.db.PingContext(r.Context()); err != nil {
			httpError(w, http.StatusServiceUnavailable, "db unavailable")
			return
		}
		// "version" distinguishes the trust-based backend from the legacy
		// authenticated one when verifying a deploy.
		writeJSON(w, http.StatusOK, map[string]any{"ok": true, "version": "trust-based"})
	})
	mux.HandleFunc("GET /api/user", s.handleUser)
	mux.HandleFunc("GET /api/online", s.handleOnline)
	mux.HandleFunc("GET /api/leaderboard", s.handleLeaderboard)
	mux.HandleFunc("GET /api/statuses", s.handleStatuses)
	mux.HandleFunc("POST /api/status", s.handleSetStatus)
	mux.HandleFunc("DELETE /api/status", s.handleClearStatus)
	mux.HandleFunc("POST /api/pulse", s.handlePulse)
	mux.HandleFunc("GET /api/avatar", s.handleGetAvatar)
	mux.HandleFunc("PUT /api/avatar", s.handlePutAvatar)
	mux.HandleFunc("DELETE /api/avatar", s.handleDeleteAvatar)
	mux.HandleFunc("POST /api/usage", s.handlePostUsage)
	mux.HandleFunc("GET /api/usage", s.handleGetUsage)
	mux.HandleFunc("GET /api/usage/crew", s.handleGetCrewUsage)
	mux.HandleFunc("GET /api/status/history", s.handleGetStatusHistory)
	mux.HandleFunc("POST /api/status/history", s.handlePostStatusHistory)
	mux.HandleFunc("DELETE /api/status/history", s.handleDeleteStatusHistory)
	mux.HandleFunc("GET /api/banners", s.handleBanners)
	mux.HandleFunc("POST /api/banner", s.handlePostBanner)
	mux.HandleFunc("DELETE /api/banner", s.handleDeleteBanner)

	// Landing page (site/), embedded into the binary so goathud.com serves the
	// marketing site and the API from one service.
	mux.HandleFunc("GET /", func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/" {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		w.Header().Set("Cache-Control", "no-cache")
		w.Write(landingHTML)
	})

	return mux
}

func logRequests(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		next.ServeHTTP(w, r)
		if r.URL.Path != "/api/pulse" {
			logf("%s %s %s", r.Method, r.URL.Path, time.Since(start).Round(time.Millisecond))
		}
	})
}

// ---- helpers ----

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	// Every JSON response here is live crew data (statuses, leaderboards,
	// usage, history) computed per request. Marking it no-store stops a proxy
	// or an HTTP cache with heuristic freshness from serving a stale copy
	// between polls. The avatar bytes and the landing page do not go through
	// writeJSON, so their explicit caching is unaffected.
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func httpError(w http.ResponseWriter, status int, msg string) {
	writeJSON(w, status, map[string]any{"error": msg})
}

func envOr(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}

// maxJSONBodyBytes caps the small JSON write payloads (status, banner, history
// delete, pulse). The service is public and unauthenticated, so without a cap
// an oversized POST is buffered whole — spooled to memory and then to disk —
// before the decoder ever rejects it. The handlers with genuinely larger
// payloads (avatar, usage, status history upload) set their own, bigger caps.
const maxJSONBodyBytes = 64 * 1024

// errNoBody is decodeJSONBody's error for a request with no body at all.
var errNoBody = errors.New("missing request body")

// decodeJSONBody decodes exactly one JSON value from the request body, reading
// at most maxJSONBodyBytes. Handlers turn any error into their own 400, so the
// only change from a bare json.NewDecoder(r.Body) is that a huge body is cut
// off instead of being read to completion.
func decodeJSONBody(w http.ResponseWriter, r *http.Request, v any) error {
	if r.Body == nil {
		return errNoBody
	}
	return json.NewDecoder(http.MaxBytesReader(w, r.Body, maxJSONBodyBytes)).Decode(v)
}
