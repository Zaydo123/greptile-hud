package main

// Doc-drift guard for the HTTP surface. Two files claim to describe the same
// routes: newMux in main.go registers them, and backend/README.md's API table
// documents them for whoever writes a client. Nothing at build time compares
// the two, so a route can be added without docs (or docs can outlive a removed
// route) and both stay green — routing_test.go's route list is hand-written and
// cannot notice a brand-new handler. These tests read both sources as text,
// the same way the *_sql_test.go files pin SQL, and fail on any mismatch.

import (
	"os"
	"regexp"
	"sort"
	"strings"
	"testing"
)

// muxRoutePattern matches the method-pattern registrations in newMux, e.g.
//
//	mux.HandleFunc("POST /api/status", s.handleSetStatus)
var muxRoutePattern = regexp.MustCompile(`mux\.HandleFunc\("(GET|POST|PUT|DELETE) (/api/[^"]*)"`)

// readmeRoutePattern matches one API table row: a method cell followed by a
// backticked path cell. The table's paths carry query hints (`?login=name…`)
// and escaped pipes, so the path is captured from the backticks rather than by
// splitting the row on "|".
var readmeRoutePattern = regexp.MustCompile("^\\|\\s*(GET|POST|PUT|DELETE)\\s*\\|\\s*`(/api/[^`]*)`")

// newRoute normalizes a method+path pair to "METHOD /api/path", dropping any
// query hint so the mux path and the documented path compare equal.
func newRoute(method, path string) string {
	if i := strings.IndexAny(path, "?["); i >= 0 {
		path = path[:i]
	}
	return method + " " + strings.TrimSuffix(path, "/")
}

func readRepoFile(t *testing.T, name string) string {
	t.Helper()
	data, err := os.ReadFile(name)
	if err != nil {
		t.Fatalf("read %s: %v", name, err)
	}
	return string(data)
}

// registeredAPIRoutes collects every API route newMux actually serves.
func registeredAPIRoutes(t *testing.T) map[string]bool {
	t.Helper()
	out := map[string]bool{}
	for _, m := range muxRoutePattern.FindAllStringSubmatch(readRepoFile(t, "main.go"), -1) {
		out[newRoute(m[1], m[2])] = true
	}
	if len(out) == 0 {
		t.Fatal("no API routes found in main.go: the mux registration pattern changed, so this guard is now blind")
	}
	return out
}

// documentedAPIRoutes collects every API route in README.md's table.
func documentedAPIRoutes(t *testing.T) map[string]bool {
	t.Helper()
	out := map[string]bool{}
	for _, line := range strings.Split(readRepoFile(t, "README.md"), "\n") {
		if m := readmeRoutePattern.FindStringSubmatch(line); m != nil {
			out[newRoute(m[1], m[2])] = true
		}
	}
	if len(out) == 0 {
		t.Fatal("no API routes found in README.md's table: the table format changed, so this guard is now blind")
	}
	return out
}

func sortedRoutes(set map[string]bool) []string {
	out := make([]string, 0, len(set))
	for route := range set {
		out = append(out, route)
	}
	sort.Strings(out)
	return out
}

// TestEveryRouteIsDocumented fails when a handler is served but missing from
// the README table — a client author reading the docs would never find it.
func TestEveryRouteIsDocumented(t *testing.T) {
	registered := registeredAPIRoutes(t)
	documented := documentedAPIRoutes(t)

	for _, route := range sortedRoutes(registered) {
		if !documented[route] {
			t.Errorf("%s is registered in newMux but missing from README.md's API table", route)
		}
	}
}

// TestNoDocumentedRouteIsGone fails when the README still advertises a route
// the mux no longer serves — the worse direction, because it looks supported.
func TestNoDocumentedRouteIsGone(t *testing.T) {
	registered := registeredAPIRoutes(t)
	documented := documentedAPIRoutes(t)

	for _, route := range sortedRoutes(documented) {
		if !registered[route] {
			t.Errorf("README.md documents %s but newMux no longer registers it", route)
		}
	}
}
