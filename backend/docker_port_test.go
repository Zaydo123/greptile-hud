package main

// Contract guard for the port the container advertises. The Dockerfile is the
// only deployment artifact that states a port, and nothing at build time ties
// it back to what the binary actually binds: CI's `docker build` step succeeds
// whatever EXPOSE says, because building an image never starts the process.
//
// So a change to loadConfig's default leaves this repo green while the image
// publishes nothing on the port its own run instructions name:
//
//   - `EXPOSE 8080` is metadata, but it is what a `docker run -P` user and
//     every reader of the Dockerfile trusts to find the service;
//   - the `docker run -p 8080:8080` line in the header comment is the only
//     copy-pasteable run instruction, and it hardcodes both sides;
//   - Render sets PORT explicitly, so production would keep working and the
//     drift would only ever surface for someone running the image locally.
//
// Reads both files as text (same approach as deploy_contract_test.go and
// ci_contract_test.go — the standard library has no Dockerfile or Go parser
// worth pulling in) and t.Fatals when a pattern matches nothing, so a reworded
// Dockerfile cannot leave the guard vacuously true.
//
// Stdlib only — no new dependency.

import (
	"regexp"
	"testing"
)

var (
	// serverDefaultPort is loadConfig's PORT fallback in main.go.
	serverDefaultPort = regexp.MustCompile(`envOr\("PORT",\s*"(\d+)"\)`)
	// dockerfileExpose is the image's single EXPOSE directive.
	dockerfileExpose = regexp.MustCompile(`(?m)^EXPOSE\s+(\d+)\s*$`)
	// dockerfileRunExample is the published:-to- mapping in the header comment.
	dockerfileRunExample = regexp.MustCompile(`-p\s+(\d+):(\d+)`)
)

// TestDockerfileExposesThePortServerBinds pins EXPOSE to the server's default
// PORT.
func TestDockerfileExposesThePortServerBinds(t *testing.T) {
	bound := serverDefaultPort.FindStringSubmatch(readRepoFile(t, "main.go"))
	if bound == nil {
		t.Fatal(`main.go has no envOr("PORT", "...") fallback: loadConfig changed shape, so this guard is now blind`)
	}

	exposed := dockerfileExpose.FindStringSubmatch(readRepoFile(t, "../Dockerfile"))
	if exposed == nil {
		t.Fatal("Dockerfile has no EXPOSE line: the image format changed, so this guard is now blind")
	}

	if exposed[1] != bound[1] {
		t.Fatalf("Dockerfile EXPOSEs %s but the server defaults to PORT %s; the image would advertise a port nothing listens on", exposed[1], bound[1])
	}
}

// TestDockerfileRunExamplePublishesTheRightPort pins the documented
// `docker run -p host:container` mapping to the same default. A wrong
// container side publishes nothing; a wrong host side means the docs send the
// reader to a dead localhost port.
func TestDockerfileRunExamplePublishesTheRightPort(t *testing.T) {
	bound := serverDefaultPort.FindStringSubmatch(readRepoFile(t, "main.go"))
	if bound == nil {
		t.Fatal(`main.go has no envOr("PORT", "...") fallback: loadConfig changed shape, so this guard is now blind`)
	}

	example := dockerfileRunExample.FindStringSubmatch(readRepoFile(t, "../Dockerfile"))
	if example == nil {
		t.Fatal("Dockerfile no longer documents a `docker run -p host:container` command: the header comment changed shape, so this guard is now blind")
	}

	host, container := example[1], example[2]
	if container != bound[1] {
		t.Fatalf("Dockerfile's run example maps to container port %s but the server defaults to %s; the published port would reach nothing", container, bound[1])
	}
	if host != container {
		t.Fatalf("Dockerfile's run example maps host %s to container %s; the documented URL would not be reachable", host, container)
	}
}
