package main

// Deploy-drift guard for render.yaml. The Render blueprint is what actually
// provisions the service: it names the path Render polls for health and the
// Dockerfile it builds from. Both are hand-written strings that nothing at
// build time ties back to the mux or the repo layout, so a renamed route or a
// moved Dockerfile leaves CI green while every deploy fails — a failing health
// check rolls the release back, and a missing Dockerfile fails the build
// outright. These tests read the blueprint as text (same approach as
// docs_routes_test.go) and pin it to the code that must back it. Each one
// t.Fatals when its pattern matches nothing so the guard cannot silently go
// blind.

import (
	"os"
	"regexp"
	"testing"
)

var (
	blueprintHealthCheck = regexp.MustCompile(`(?m)^\s*healthCheckPath:\s*(\S+)\s*$`)
	blueprintDockerfile  = regexp.MustCompile(`(?m)^\s*dockerfilePath:\s*(\S+)\s*$`)
)

// TestRenderHealthCheckPathIsServed ties render.yaml's healthCheckPath to the
// method-pattern registrations in newMux. Render polls it after every deploy
// and refuses to route traffic to a service that answers anything but 2xx, so
// a path the mux no longer serves is a guaranteed rollback.
func TestRenderHealthCheckPathIsServed(t *testing.T) {
	match := blueprintHealthCheck.FindStringSubmatch(readRepoFile(t, "../render.yaml"))
	if match == nil {
		t.Fatal("render.yaml has no healthCheckPath: the blueprint format changed, so this guard is now blind")
	}
	path := match[1]
	if !registeredAPIRoutes(t)["GET "+path] {
		t.Fatalf("render.yaml health-checks %q but newMux registers no GET route for it; Render would fail the check and roll the deploy back", path)
	}
}

// TestRenderDockerfilePathExists ties render.yaml's dockerfilePath to a real
// file in the build context (the repo root). Docker builds resolve the path
// relative to the root, so a rename or move fails every deploy before the
// service is ever reached.
func TestRenderDockerfilePathExists(t *testing.T) {
	match := blueprintDockerfile.FindStringSubmatch(readRepoFile(t, "../render.yaml"))
	if match == nil {
		t.Fatal("render.yaml has no dockerfilePath: the blueprint format changed, so this guard is now blind")
	}
	name := match[1]
	if _, err := os.Stat("../" + name); err != nil {
		t.Fatalf("render.yaml builds from %q but it is not a file in the repo root: %v", name, err)
	}
}
