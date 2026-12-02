package main

// Contract guard for the standalone devtime agent shipped in
// backend/client/devtime.sh. Nothing at build time compares that shell script
// to the HTTP surface it drives: it posts to a literal `/api/pulse` path,
// hand-rolls its JSON body, and relies on curl -f to notice a rejected beat
// (without that flag a 400 looks exactly like a counted heartbeat — that bug
// shipped once). The script runs on machines that never install Go, so
// `go test` cannot exercise it; these tests read it as text, the same way the
// *_sql_test.go files pin SQL, and fail on drift in either direction.

import (
	"regexp"
	"strings"
	"testing"
)

// devtimeAgentPath is the standalone agent, relative to backend/ (where the
// tests run).
const devtimeAgentPath = "client/devtime.sh"

// agentRoutePattern matches the API path the agent posts to: `"$API_URL/api/pulse"`.
var agentRoutePattern = regexp.MustCompile(`\$API_URL(/api/[A-Za-z0-9/_-]*)`)

// agentPayloadKeyPattern matches one key of the hand-rolled JSON body,
// e.g. `\"user\":\"$USER\"` -> user.
var agentPayloadKeyPattern = regexp.MustCompile(`\\"([A-Za-z0-9_]+)\\":`)

// pulseHandlerPattern captures handlePulse's request decoding site, so the
// request struct's tags are read from the handler that owns them rather than
// from any json tag in the file.
var pulseHandlerPattern = regexp.MustCompile(`(?s)func \(s \*server\) handlePulse\(.*?decodeJSONBody`)

// jsonTagPattern matches a struct field's JSON name: `json:"user"`.
var jsonTagPattern = regexp.MustCompile(`json:"([A-Za-z0-9_]+)`)

// curlInvocationPattern captures the flags between `curl` and the URL the body
// is posted to, across the line continuations in the request.
var curlInvocationPattern = regexp.MustCompile(`(?s)curl\s+(.*?)\$API_URL`)

func readDevtimeAgent(t *testing.T) string {
	t.Helper()
	return readRepoFile(t, devtimeAgentPath)
}

// TestDevtimeAgentPostsARegisteredRoute pins the path half of the contract: the
// agent's URL must be one newMux actually serves and backend/README.md
// documents. A rename on either side leaves the standalone agent 404ing with
// no test coverage, because nothing else in the repo reads this script.
func TestDevtimeAgentPostsARegisteredRoute(t *testing.T) {
	m := agentRoutePattern.FindStringSubmatch(readDevtimeAgent(t))
	if m == nil {
		t.Fatalf("no $API_URL/api/... path in %s: the agent's request line changed, so this guard is now blind", devtimeAgentPath)
	}

	route := newRoute("POST", m[1])
	if !registeredAPIRoutes(t)[route] {
		t.Fatalf("%s posts %s, which newMux does not register: the standalone agent would 404 and never record devtime", devtimeAgentPath, route)
	}
	if !documentedAPIRoutes(t)[route] {
		t.Fatalf("%s posts %s, which backend/README.md does not document", devtimeAgentPath, route)
	}
}

// pulseRequestKeys collects the JSON names handlePulse accepts.
func pulseRequestKeys(t *testing.T) map[string]bool {
	t.Helper()
	handler := pulseHandlerPattern.FindString(readRepoFile(t, "pulse.go"))
	if handler == "" {
		t.Fatal("handlePulse/decodeJSONBody not found in pulse.go: the handler changed shape, so this guard is now blind")
	}

	out := map[string]bool{}
	for _, tag := range jsonTagPattern.FindAllStringSubmatch(handler, -1) {
		out[tag[1]] = true
	}
	if len(out) == 0 {
		t.Fatal("no json tags found in handlePulse's request struct: the decoding site changed, so this guard is now blind")
	}
	return out
}

// TestDevtimeAgentPayloadMatchesPulseHandler pins the body half of the contract.
// A key the handler does not decode is dropped without an error, so a rename
// there silently stops the agent from being credited while every heartbeat
// still looks successful.
func TestDevtimeAgentPayloadMatchesPulseHandler(t *testing.T) {
	sent := map[string]bool{}
	for _, m := range agentPayloadKeyPattern.FindAllStringSubmatch(readDevtimeAgent(t), -1) {
		sent[m[1]] = true
	}
	if len(sent) == 0 {
		t.Fatalf("no JSON payload keys found in %s: the request body changed, so this guard is now blind", devtimeAgentPath)
	}
	if !sent["user"] {
		t.Fatalf("%s no longer sends a \"user\" key, which handlePulse requires to attribute the beat", devtimeAgentPath)
	}

	accepted := pulseRequestKeys(t)
	for key := range sent {
		if !accepted[key] {
			t.Fatalf("%s sends %q but handlePulse does not decode it: the value would be dropped silently", devtimeAgentPath, key)
		}
	}
}

// TestDevtimeAgentNoticesRejectedHeartbeats pins the failure-reporting
// invariant: curl must run with fail-on-HTTP-error, or a rejected beat (bad
// username, DB error, 5xx) is indistinguishable from a counted one and the
// agent logs nothing.
func TestDevtimeAgentNoticesRejectedHeartbeats(t *testing.T) {
	m := curlInvocationPattern.FindStringSubmatch(readDevtimeAgent(t))
	if m == nil {
		t.Fatalf("no `curl ... $API_URL` request in %s: the request shape changed, so this guard is now blind", devtimeAgentPath)
	}

	failsOnHTTPError := regexp.MustCompile(`(^|\s)(-[A-Za-z]*f[A-Za-z]*|--fail)(\s|$)`)
	if !failsOnHTTPError.MatchString(" " + m[1] + " ") {
		t.Fatalf("%s curls without -f/--fail, so an HTTP error looks like a successful heartbeat:\n%s", devtimeAgentPath, strings.TrimSpace(m[1]))
	}
}
