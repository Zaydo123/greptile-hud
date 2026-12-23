package main

// Lockstep coverage for the version stamped into a released app bundle.
//
// release.yml picks the next tag with scripts/next-version.sh, passes it to
// ./build.sh as VERSION, and build.sh is supposed to overwrite both
// CFBundleShortVersionString and CFBundleVersion on the *bundled* Info.plist
// from that value. The updater compares the running bundle's
// CFBundleShortVersionString against the release tag, so if the stamp is ever
// dropped the published app reports the old baseline version while the tag has
// moved: the updater then offers the same release forever, and the installed
// copy never matches the version it was downloaded as.
//
// CI cannot see this: the pull_request build leaves VERSION unset, so the
// bundled plist equals the source Info.plist either way, and release.yml's
// verify step only lint-checks the plist without comparing it to the chosen
// version. This pins the handoff (workflow output -> env var -> build.sh's
// PlistBuddy Set lines) and the updater's key in the same read-the-source
// style as the other contract tests. Every pattern t.Fatal's when it matches
// nothing so the guard cannot go quietly blind.

import (
	"regexp"
	"strings"
	"testing"
)

// releaseStepBlock returns one `- name: <name>` job step from release.yml,
// including its indented body up to the next step.
func releaseStepBlock(t *testing.T, workflow, name string) string {
	t.Helper()
	parts := strings.Split(workflow, "\n      - name: ")
	for _, p := range parts[1:] {
		if strings.HasPrefix(p, name+"\n") {
			return p
		}
	}
	t.Fatalf("release.yml has no `- name: %s` step: this guard is blind", name)
	return ""
}

// TestReleaseWorkflowPassesChosenVersionToBuildScript ties the version step's
// GITHUB_OUTPUT key to the env var the Build app step feeds ./build.sh.
func TestReleaseWorkflowPassesChosenVersionToBuildScript(t *testing.T) {
	workflow := readRepoRootFile(t, ".github/workflows/release.yml")

	choose := releaseStepBlock(t, workflow, "Choose next release version")
	if !strings.Contains(choose, "id: version") {
		t.Fatal("release.yml's version step no longer has `id: version`; steps.version.outputs.version below would resolve to an empty string")
	}
	if !strings.Contains(choose, `echo "version=$VERSION" >> "$GITHUB_OUTPUT"`) {
		t.Fatal("release.yml's version step no longer writes the `version` output that the Build app step reads")
	}

	build := releaseStepBlock(t, workflow, "Build app")
	if !strings.Contains(build, "VERSION: ${{ steps.version.outputs.version }}") {
		t.Fatalf("release.yml's Build app step no longer passes VERSION: ${{ steps.version.outputs.version }}; build.sh would fall back to Info.plist and ship a stale version\nstep:\n%s", build)
	}
	if !strings.Contains(build, "run: ./build.sh") {
		t.Fatal("release.yml's Build app step no longer runs ./build.sh")
	}
}

// TestBuildScriptStampsVersionIntoBundledPlist pins the VERSION fallback, the
// Info.plist copy into the bundle, and both PlistBuddy Set lines that put the
// release version into the shipped app.
func TestBuildScriptStampsVersionIntoBundledPlist(t *testing.T) {
	build := readRepoRootFile(t, "build.sh")

	versionLine := `VERSION="${VERSION:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/Info.plist")}"`
	copyLine := `cp "$ROOT/Info.plist" "$APP/Contents/Info.plist"`
	shortStamp := `/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"`
	bundleStamp := `/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $VERSION" "$APP/Contents/Info.plist"`

	for _, want := range []struct {
		what, line string
	}{
		{"VERSION env override with Info.plist fallback", versionLine},
		{"Info.plist copy into the bundle", copyLine},
		{"short-version stamp on the bundled plist", shortStamp},
		{"build-version stamp on the bundled plist", bundleStamp},
	} {
		if !strings.Contains(build, want.line) {
			t.Fatalf("build.sh no longer has %s (%q): a released app would report the wrong version and the updater would keep offering the same release", want.what, want.line)
		}
	}

	// Order matters: the version is resolved first, then the plist is copied,
	// then the bundled copy (not the repo source) is rewritten.
	idxVersion := strings.Index(build, versionLine)
	idxCopy := strings.Index(build, copyLine)
	idxShort := strings.Index(build, shortStamp)
	idxBundle := strings.Index(build, bundleStamp)
	if !(idxVersion < idxCopy && idxCopy < idxShort && idxCopy < idxBundle) {
		t.Fatalf("build.sh stamps out of order (version=%d copy=%d short=%d build=%d): the stamp must run after the plist is copied into the bundle",
			idxVersion, idxCopy, idxShort, idxBundle)
	}
}

// TestUpdaterReadsTheStampedVersionKey keeps the other end of the contract:
// the updater's currentVersion must be the CFBundleShortVersionString key that
// build.sh stamps, and the comparison must run against the release tag.
func TestUpdaterReadsTheStampedVersionKey(t *testing.T) {
	updater := readRepoRootFile(t, "Sources/Updater.swift")

	currentVersion := regexp.MustCompile(`(?s)var currentVersion: String \{\s*Bundle\.main\.object\(forInfoDictionaryKey: "CFBundleShortVersionString"\)`)
	if !currentVersion.MatchString(updater) {
		t.Fatal("Sources/Updater.swift's currentVersion no longer reads CFBundleShortVersionString: build.sh stamps that key, so the updater would compare a different (or missing) version")
	}
	if !strings.Contains(updater, "normalizedVersion(release.tagName)") {
		t.Fatal("Sources/Updater.swift no longer compares currentVersion against the normalized release tagName; the stamped version would stop gating update prompts")
	}
}
