package main

// Lockstep coverage for the Go toolchain version. The version is declared in
// three files that nothing else compares: backend/go.mod's `go` directive (what
// the module requires), ci.yml's setup-go `go-version` (what the backend job
// actually runs), and the Dockerfile's `golang:<version>-alpine` base image
// (what ships to Render).
//
// Drift here is invisible to CI until it isn't: bump go.mod to 1.27 and the
// Docker build silently pulls whatever `golang:1.26-alpine` is — or CI's
// setup-go resolves an older patch than the directive demands and Go starts
// downloading a toolchain mid-run, which fails on a cacheless or offline runner.
// Pin the minor line across all three so a bump has to be deliberate.

import (
	"regexp"
	"strings"
	"testing"
)

var (
	goModVersionRe  = regexp.MustCompile(`(?m)^go\s+([0-9]+\.[0-9]+(?:\.[0-9]+)?)\s*$`)
	ciGoVersionRe   = regexp.MustCompile(`(?m)^\s*go-version:\s*"?([0-9]+\.[0-9]+(?:\.[0-9]+)?)"?\s*$`)
	dockerGoImageRe = regexp.MustCompile(`(?m)^FROM\s+golang:([0-9]+\.[0-9]+)[^\s]*\s+AS\s+build\s*$`)
)

// minorLine trims a version like "1.26.1" to its major.minor line, "1.26".
func minorLine(t *testing.T, what, version string) string {
	t.Helper()
	parts := strings.Split(version, ".")
	if len(parts) < 2 {
		t.Fatalf("%s: version %q is not major.minor", what, version)
	}
	return parts[0] + "." + parts[1]
}

func TestGoToolchainVersionMatchesGoModDockerAndCI(t *testing.T) {
	modVersion := mustCapture(t, "backend/go.mod", readRepoFile(t, "go.mod"), goModVersionRe)
	ciVersion := mustCapture(t, ".github/workflows/ci.yml", readRepoRootFile(t, ".github/workflows/ci.yml"), ciGoVersionRe)
	imageVersion := mustCapture(t, "Dockerfile", readRepoRootFile(t, "Dockerfile"), dockerGoImageRe)

	modLine := minorLine(t, "go.mod", modVersion)
	if ciLine := minorLine(t, "ci.yml setup-go", ciVersion); ciLine != modLine {
		t.Errorf("ci.yml go-version %q is on the %s line but go.mod requires %q (%s); bump both together",
			ciVersion, ciLine, modVersion, modLine)
	}
	if imgLine := minorLine(t, "Dockerfile", imageVersion); imgLine != modLine {
		t.Errorf("Dockerfile base golang:%s is on the %s line but go.mod requires %q (%s); the image would build with an older toolchain",
			imageVersion, imgLine, modVersion, modLine)
	}
}

// The Dockerfile compiles the same module whose go.mod sits in backend/; a
// second go.mod anywhere else (repo root, or a copied one) would let the two
// builds diverge without this test noticing. Guard the one-module assumption.
func TestDockerBuildCopiesTheOneGoModule(t *testing.T) {
	dockerfile := readRepoRootFile(t, "Dockerfile")
	if !strings.Contains(dockerfile, "COPY backend/go.mod backend/go.sum ./") {
		t.Errorf("Dockerfile no longer copies backend/go.mod + go.sum; update this guard alongside the build")
	}
}
