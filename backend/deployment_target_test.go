package main

// Lockstep coverage for the app's minimum macOS version. The number is declared
// in four places that nothing else compares: build.sh's `-target` for each
// slice (what the binary actually requires), Info.plist's
// LSMinimumSystemVersion (what macOS uses to decide whether the bundle may
// launch at all), and the README/AGENTS requirement (what users are told).
//
// Drift here is invisible to CI: `./build.sh` succeeds against a newer SDK and
// the release publishes fine, but the app then refuses to launch on the oldest
// Mac the documentation promises — or advertises support it no longer has. The
// two arch slices must also agree: a universal binary is only universal if both
// halves carry the same floor, and lipo happily welds mismatched slices
// together.
//
// Everything is read out of the real files as text; the same pitfalls as the
// other contract tests apply — a pattern that matches nothing t.Fatal's so the
// guard cannot go quietly blind.

import (
	"os"
	"regexp"
	"strings"
	"testing"
)

// buildTargetRe captures the minimum version from swiftc's -target flag, which
// build.sh writes once as "$ARCH-apple-macos<version>".
var buildTargetRe = regexp.MustCompile(`-target\s+"\$ARCH-apple-macos([0-9]+(?:\.[0-9]+)*)"`)

var buildArchLoopRe = regexp.MustCompile(`for ARCH in ([a-z0-9_ ]+); do`)

var plistMinVersionRe = regexp.MustCompile(`<key>LSMinimumSystemVersion</key>\s*<string>([0-9]+(?:\.[0-9]+)*)</string>`)

var readmeMinVersionRe = regexp.MustCompile(`macOS ([0-9]+(?:\.[0-9]+)*)\+`)

var agentsMinVersionRe = regexp.MustCompile(`macOS ([0-9]+(?:\.[0-9]+)*) or newer`)

// buildBannerRe picks up build.sh's own "Compiling universal app (macOS 13+)"
// echo — the one line that tells a human the floor.
var buildBannerRe = regexp.MustCompile(`Compiling universal app \(macOS ([0-9]+(?:\.[0-9]+)*)\+\)`)

// readRepoRootFile reads a file at the repository root, one level above this
// package, so a packaging change that moves it fails loudly here instead of
// silently skipping the check.
func readRepoRootFile(t *testing.T, name string) string {
	t.Helper()
	raw, err := os.ReadFile("../" + name)
	if err != nil {
		t.Fatalf("read ../%s: %v", name, err)
	}
	return string(raw)
}

// mustCapture returns the single submatch of re in text, or fails the test when
// the pattern matches nothing (a blind guard) or matches more than once (the
// assumption "there is exactly one declaration" no longer holds).
func mustCapture(t *testing.T, what, text string, re *regexp.Regexp) string {
	t.Helper()
	all := re.FindAllStringSubmatch(text, -1)
	if len(all) == 0 {
		t.Fatalf("%s: pattern %q matched nothing — the file moved or was rewritten and this guard is blind", what, re.String())
	}
	if len(all) > 1 {
		t.Fatalf("%s: pattern %q matched %d times, want exactly 1", what, re.String(), len(all))
	}
	return all[0][1]
}

func TestAppDeploymentTargetMatchesPlistAndDocs(t *testing.T) {
	build := readRepoRootFile(t, "build.sh")

	// Both slices must be built, from one shared target expression.
	archList := mustCapture(t, "build.sh arch loop", build, buildArchLoopRe)
	archs := strings.Fields(archList)
	if len(archs) != 2 || archs[0] != "arm64" || archs[1] != "x86_64" {
		t.Fatalf("build.sh compiles %v, want exactly [arm64 x86_64] for a universal app", archs)
	}
	if !strings.Contains(build, "lipo -create") {
		t.Fatal("build.sh no longer runs `lipo -create`; the two slices would not end up in one binary")
	}
	for _, arch := range archs {
		if !strings.Contains(build, "GreptileHUD-"+arch) {
			t.Fatalf("build.sh does not reference the %s slice binary (GreptileHUD-%s)", arch, arch)
		}
	}

	// The target is written with the arch variable, so it is declared once and
	// both slices inherit it — that is what this single-match check pins.
	target := mustCapture(t, "build.sh -target", build, buildTargetRe)

	banner := mustCapture(t, "build.sh build banner", build, buildBannerRe)
	if normalizeVersion(banner) != normalizeVersion(target) {
		t.Errorf("build.sh banner says macOS %s+ but -target is macos%s", banner, target)
	}

	plist := readRepoRootFile(t, "Info.plist")
	plistMin := mustCapture(t, "Info.plist LSMinimumSystemVersion", plist, plistMinVersionRe)
	if normalizeVersion(plistMin) != normalizeVersion(target) {
		t.Errorf("Info.plist LSMinimumSystemVersion is %s but build.sh targets macos%s; macOS would refuse to launch the bundle on the documented minimum", plistMin, target)
	}

	readmeMin := mustCapture(t, "README requirements", readRepoRootFile(t, "README.md"), readmeMinVersionRe)
	if normalizeVersion(readmeMin) != normalizeVersion(target) {
		t.Errorf("README says macOS %s+ but the app is built for macos%s", readmeMin, target)
	}

	agentsMin := mustCapture(t, "AGENTS.md compatibility rule", readRepoRootFile(t, "AGENTS.md"), agentsMinVersionRe)
	if normalizeVersion(agentsMin) != normalizeVersion(target) {
		t.Errorf("AGENTS.md says macOS %s or newer but build.sh targets macos%s", agentsMin, target)
	}
}

// The embedded landing page is the first place a prospective user reads the
// floor, and nothing compiles it: a target bump that updates build.sh,
// Info.plist, README and AGENTS.md would leave the site still promising the
// old macOS. Every floor mention in site/index.html must agree with build.sh's
// -target, and the architecture claim must match the two slices lipo welds.
func TestLandingPageMatchesDeploymentTarget(t *testing.T) {
	target := mustCapture(t, "build.sh -target", readRepoRootFile(t, "build.sh"), buildTargetRe)
	page := landingPage(t)

	// "macOS 13+" appears in the hero eyebrow and the closing CTA; both are
	// user-visible promises, so every match must carry the real floor.
	plusRe := regexp.MustCompile(`macOS ([0-9]+(?:\.[0-9]+)*)\+`)
	pluses := plusRe.FindAllStringSubmatch(page, -1)
	if len(pluses) == 0 {
		t.Fatalf("%s: pattern %q matched nothing — the page was rewritten and this guard is blind", landingPagePath, plusRe.String())
	}
	for _, m := range pluses {
		if normalizeVersion(m[1]) != normalizeVersion(target) {
			t.Errorf("%s says macOS %s+ but build.sh targets macos%s", landingPagePath, m[1], target)
		}
	}

	orNewerRe := regexp.MustCompile(`macOS ([0-9]+(?:\.[0-9]+)*) or newer`)
	orNewer := orNewerRe.FindAllStringSubmatch(page, -1)
	if len(orNewer) == 0 {
		t.Fatalf("%s: pattern %q matched nothing — the FAQ line moved and this guard is blind", landingPagePath, orNewerRe.String())
	}
	for _, m := range orNewer {
		if normalizeVersion(m[1]) != normalizeVersion(target) {
			t.Errorf("%s says macOS %s or newer but build.sh targets macos%s", landingPagePath, m[1], target)
		}
	}

	// The page promises a universal app; build.sh's arch list is what makes
	// that true (pinned to arm64+x86_64 in the test above).
	for _, claim := range []string{"Apple Silicon &amp; Intel", "Apple Silicon and Intel"} {
		if !strings.Contains(page, claim) {
			t.Errorf("%s dropped the %q architecture claim", landingPagePath, claim)
		}
	}
}

// normalizeVersion trims trailing zero components so "13" and "13.0" compare
// equal — the docs say "13+", the compiler flags say "13.0".
func normalizeVersion(v string) string {
	parts := strings.Split(v, ".")
	for len(parts) > 1 && parts[len(parts)-1] == "0" {
		parts = parts[:len(parts)-1]
	}
	return strings.Join(parts, ".")
}
