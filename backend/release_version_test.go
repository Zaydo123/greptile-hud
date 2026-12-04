package main

// Release-version guard for scripts/next-version.sh. The script picks the tag
// for every automatic release, and tags are irreversible: a wrong answer here
// either republishes an existing version (GitHub rejects the tag, so the
// release silently stops) or walks the patch number backwards. Its only
// assertions live inside .github/workflows/ci.yml, which cannot be edited from
// a normal PR, so these tests pin the same contracts from the Go suite, which
// runs on every push. Each case shells out to the real script (bash is present
// on both CI runners) rather than reimplementing its arithmetic — a copy of the
// logic would stay green while the script drifted.

import (
	"errors"
	"os/exec"
	"regexp"
	"strings"
	"testing"
)

// runNextVersion invokes the release script exactly the way release.yml does.
func runNextVersion(t *testing.T, args ...string) (string, error) {
	t.Helper()
	out, err := exec.Command("bash", append([]string{"../scripts/next-version.sh"}, args...)...).Output()
	return strings.TrimSpace(string(out)), err
}

func TestNextVersionAdvancesPastLatestRelease(t *testing.T) {
	// Selection rules from scripts/next-version.sh: Info.plist owns intentional
	// major/minor moves, and within a release line the patch must land strictly
	// above the newest published tag.
	cases := []struct {
		name    string
		base    string
		latest  string
		want    string
		whyNote string
	}{
		{name: "same line bumps patch", base: "1.1.0", latest: "v1.1.0", want: "1.1.1"},
		{name: "same line jumps a gap", base: "1.1.0", latest: "v1.1.7", want: "1.1.8"},
		{name: "Info.plist patch ahead is kept", base: "1.1.4", latest: "v1.1.0", want: "1.1.4"},
		{name: "minor move resets nothing but stays put", base: "1.2.0", latest: "v1.1.9", want: "1.2.0"},
		{name: "no releases yet falls back to base", base: "1.1.0", latest: "v0.0.0", want: "1.1.0"},
		{name: "uppercase V tag is accepted", base: "1.1.3", latest: "V1.1.0", want: "1.1.3"},
		{name: "empty latest tag means no releases", base: "1.1.0", latest: "", want: "1.1.0"},
	}
	for _, tt := range cases {
		t.Run(tt.name, func(t *testing.T) {
			got, err := runNextVersion(t, tt.base, tt.latest)
			if err != nil {
				t.Fatalf("next-version.sh %s %s failed: %v", tt.base, tt.latest, err)
			}
			if got != tt.want {
				t.Fatalf("next-version.sh %s %s = %q, want %q", tt.base, tt.latest, got, tt.want)
			}
		})
	}
}

func TestNextVersionRejectsBadInput(t *testing.T) {
	// Every rejection is load-bearing: publishing the wrong tag is worse than
	// failing the workflow. A base behind the latest release means Info.plist
	// was not bumped for the new line, and a non-semver token would emit a tag
	// that GH release create refuses.
	cases := []struct {
		name string
		args []string
	}{
		{name: "base line behind latest release", args: []string{"1.0.0", "v1.1.0"}},
		{name: "base major behind latest", args: []string{"0.9.9", "v1.0.0"}},
		{name: "base is not semver", args: []string{"1.1", "v1.1.0"}},
		{name: "base has a leading v", args: []string{"v1.1.0", "v1.1.0"}},
		{name: "latest tag is not semver", args: []string{"1.1.0", "v1.1"}},
		{name: "no arguments", args: nil},
	}
	for _, tt := range cases {
		t.Run(tt.name, func(t *testing.T) {
			out, err := runNextVersion(t, tt.args...)
			if err == nil {
				t.Fatalf("next-version.sh %v succeeded with %q, want a non-zero exit", tt.args, out)
			}
			var exitErr *exec.ExitError
			if !errors.As(err, &exitErr) {
				t.Fatalf("next-version.sh %v failed to run at all: %v", tt.args, err)
			}
			if out != "" {
				t.Fatalf("next-version.sh %v printed %q on the failure path; release.yml would consume it as a version", tt.args, out)
			}
		})
	}
}

var (
	infoPlistShortVersion = regexp.MustCompile(`(?s)<key>CFBundleShortVersionString</key>\s*<string>([^<]*)</string>`)
	infoPlistBundleVer    = regexp.MustCompile(`(?s)<key>CFBundleVersion</key>\s*<string>([^<]*)</string>`)
)

// TestInfoPlistVersionsDriveTheReleaseScript ties the hand-written Info.plist to
// the script that consumes it. release.yml reads CFBundleShortVersionString and
// feeds it straight to next-version.sh, so a malformed or missing value only
// surfaces when a release run fails — long after the change merged, and with a
// tag half-published. CFBundleVersion must move in lockstep: AGENTS.md requires
// both keys to carry the same baseline for an intentional major/minor release.
func TestInfoPlistVersionsDriveTheReleaseScript(t *testing.T) {
	plist := readRepoFile(t, "../Info.plist")
	short := infoPlistShortVersion.FindStringSubmatch(plist)
	if short == nil {
		t.Fatal("Info.plist has no CFBundleShortVersionString string: release.yml reads that key with PlistBuddy, so this guard is now blind")
	}
	bundle := infoPlistBundleVer.FindStringSubmatch(plist)
	if bundle == nil {
		t.Fatal("Info.plist has no CFBundleVersion string: release.yml and build.sh both read it")
	}
	if short[1] != bundle[1] {
		t.Fatalf("Info.plist CFBundleVersion %q != CFBundleShortVersionString %q; AGENTS.md keeps them on the same baseline", bundle[1], short[1])
	}
	if _, err := runNextVersion(t, short[1], "v0.0.0"); err != nil {
		t.Fatalf("next-version.sh rejects the Info.plist version %q that release.yml feeds it: %v", short[1], err)
	}
}

// TestReleaseWorkflowCallsVersionScript keeps the release pipeline pointed at a
// script that exists. The workflow is not compiled and nothing local runs it, so
// renaming or moving scripts/next-version.sh would leave CI green and break
// every release until someone noticed the tag never appeared.
func TestReleaseWorkflowCallsVersionScript(t *testing.T) {
	workflow := readRepoFile(t, "../.github/workflows/release.yml")
	if !strings.Contains(workflow, "bash scripts/next-version.sh") {
		t.Fatal("release.yml no longer runs scripts/next-version.sh: either the script moved (update this guard) or releases stopped picking a version")
	}
	if !strings.Contains(workflow, "CFBundleShortVersionString") {
		t.Fatal("release.yml no longer derives the base version from Info.plist's CFBundleShortVersionString")
	}
	if _, err := exec.LookPath("bash"); err != nil {
		t.Fatalf("bash is not on PATH: the release script cannot be exercised by these tests: %v", err)
	}
}
