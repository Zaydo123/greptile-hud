package main

// Release-asset lockstep guard. The updater refuses a release unless it carries
// `GreptileHUD.zip` plus `GreptileHUD.zip.sha256`, and AGENTS.md requires any
// asset rename to land together in Sources/Updater.swift, release.yml, and the
// docs. Nothing checks that today: rename the zip in the workflow but not in
// the updater and every install silently stops updating ("no update"), while
// CI stays green; rename it in the updater only and every release the workflow
// publishes is rejected by `missingAssets`. The landing page has the same
// failure mode in the other direction — its download buttons point straight at
// `releases/latest/download/<asset>`, so a rename that misses the page 404s
// every new install.
//
// These tests read each file as text, like release_paths_test.go and
// docs_routes_test.go, and t.Fatal when a pattern they parse is gone so the
// guard cannot quietly stop checking anything.

import (
	"regexp"
	"strings"
	"testing"
)

const (
	updaterSourcePath  = "../Sources/Updater.swift"
	releaseWorkflow    = "../.github/workflows/release.yml"
	readmeDoc          = "../README.md"
	releaseDownloadURL = "releases/latest/download/"
)

// updaterArchiveName extracts `archiveName = "GreptileHUD.zip"` from the
// updater. That constant is the single name the app trusts; the checksum name
// is derived from it at the lookup site.
var updaterArchiveName = regexp.MustCompile(`archiveName\s*=\s*"([^"]+)"`)

// releasePublishCommand matches the `gh release create …` line that uploads
// the assets. Only that line decides what a published release actually carries.
var releasePublishCommand = regexp.MustCompile(`(?m)^.*gh release create[^\n]*`)

// releaseAssets derives the four published names from the updater's archive
// name: the zip, its checksum, the DMG installer, and the DMG checksum.
func releaseAssets(archive string) []string {
	dmg := strings.TrimSuffix(archive, ".zip") + ".dmg"
	return []string{archive, archive + ".sha256", dmg, dmg + ".sha256"}
}

// TestUpdaterDerivesChecksumFromArchiveName pins the updater side of the
// contract: the checksum lookup must be built from `archiveName`, not from a
// second hardcoded string that can drift away from it.
func TestUpdaterDerivesChecksumFromArchiveName(t *testing.T) {
	src := readRepoFile(t, updaterSourcePath)

	match := updaterArchiveName.FindStringSubmatch(src)
	if match == nil {
		t.Fatalf("%s no longer declares archiveName = \"…\"; update this guard", updaterSourcePath)
	}
	archive := match[1]
	if !strings.HasSuffix(archive, ".zip") {
		t.Fatalf("updater archiveName %q is not a .zip archive", archive)
	}

	// The Swift source spells the interpolation as archiveName).sha256 inside
	// a string literal: "\(archiveName).sha256".
	checksum := `\(archiveName).sha256`
	if !strings.Contains(src, checksum) {
		t.Fatalf("updater no longer derives its checksum asset from archiveName (%q); a renamed zip would look like a missing asset", checksum)
	}
}

// TestReleaseWorkflowPublishesUpdaterAssets requires the workflow to publish
// exactly the four names the updater and AGENTS.md promise: the zip and its
// checksum in the release upload, and all four preserved as the workflow
// artifact.
func TestReleaseWorkflowPublishesUpdaterAssets(t *testing.T) {
	updater := readRepoFile(t, updaterSourcePath)
	match := updaterArchiveName.FindStringSubmatch(updater)
	if match == nil {
		t.Fatalf("%s no longer declares archiveName = \"…\"; update this guard", updaterSourcePath)
	}
	assets := releaseAssets(match[1])

	workflow := readRepoFile(t, releaseWorkflow)

	publish := releasePublishCommand.FindString(workflow)
	if publish == "" {
		t.Fatalf("%s no longer has a `gh release create` line; update this guard", releaseWorkflow)
	}
	published := map[string]bool{}
	for _, field := range strings.Fields(publish) {
		published[field] = true
	}
	for _, asset := range assets {
		if !published[asset] {
			t.Errorf("%s does not publish %q on the `gh release create` line", releaseWorkflow, asset)
		}
	}

	// The artifact upload lists one path per line, so an exact trimmed-line
	// match proves each asset is preserved rather than merely mentioned.
	artifact := map[string]bool{}
	for _, line := range strings.Split(workflow, "\n") {
		artifact[strings.TrimSpace(line)] = true
	}
	for _, asset := range assets {
		if !artifact[asset] {
			t.Errorf("%s does not preserve %q as a workflow artifact", releaseWorkflow, asset)
		}
	}
}

// releaseDownloadLink matches one `releases/latest/download/<asset>` URL and
// captures just the asset name, so a link to `…zip.sha256` cannot satisfy a
// check for `…zip` the way a plain substring test would.
var releaseDownloadLink = regexp.MustCompile(regexp.QuoteMeta(releaseDownloadURL) + `([A-Za-z0-9._-]+)`)

// downloadAssets returns every asset name a file links from the latest release.
func downloadAssets(t *testing.T, name, text string) map[string]bool {
	t.Helper()
	assets := map[string]bool{}
	for _, match := range releaseDownloadLink.FindAllStringSubmatch(text, -1) {
		assets[match[1]] = true
	}
	if len(assets) == 0 {
		t.Fatalf("%s links no %s URLs; update this guard", name, releaseDownloadURL)
	}
	return assets
}

// TestDocsLinkTheAssetsTheUpdaterDownloads requires every user-facing download
// link to name an asset the updater actually consumes, so a rename cannot ship
// a 404 to new installs.
func TestDocsLinkTheAssetsTheUpdaterDownloads(t *testing.T) {
	updater := readRepoFile(t, updaterSourcePath)
	match := updaterArchiveName.FindStringSubmatch(updater)
	if match == nil {
		t.Fatalf("%s no longer declares archiveName = \"…\"; update this guard", updaterSourcePath)
	}
	archive := match[1]
	dmg := strings.TrimSuffix(archive, ".zip") + ".dmg"

	wants := map[string][]string{
		readmeDoc:       {archive, dmg},
		landingPagePath: {dmg, archive, archive + ".sha256"},
	}
	for name, assets := range wants {
		linked := downloadAssets(t, name, readRepoFile(t, name))
		for _, asset := range assets {
			if !linked[asset] {
				t.Errorf("%s does not link %q", name, releaseDownloadURL+asset)
			}
		}
	}
}
