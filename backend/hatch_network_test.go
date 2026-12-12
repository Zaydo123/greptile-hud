package main

// Privacy-drift guard for Hatch's network surface. AGENTS.md and README.md both
// promise the same thing: Hatch is local-only, and exactly three things go
// online, each off until the user turns it on — Open-Meteo weather, LRCLIB
// lyrics, and online Spotify artwork. That promise is the reason people are
// willing to give Hatch an event tap and the Accessibility permission, and
// nothing in CI compares it to the code.
//
// A new URLSession call in Sources/Hatch, a fourth host, or a toggle that
// ships enabled would therefore land green and stay unnoticed until someone
// audits the diff. These tests walk the real Sources/Hatch tree and read the
// settings and docs as text, the same way the *_sql_test.go files pin SQL.
// Every pattern that must match t.Fatal's when it matches nothing, so the
// guard cannot go quietly blind.

import (
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
)

// hatchNetworkHosts is the complete allowlist of hardcoded hosts Hatch may
// talk to. Adding one here is a deliberate, reviewable change of the privacy
// promise — that is the point of the guard.
var hatchNetworkHosts = map[string]bool{
	"api.open-meteo.com":           true, // weather forecast
	"geocoding-api.open-meteo.com": true, // city search behind the same opt-in
	"lrclib.net":                   true, // synced lyrics
}

// hatchHTTPSHostRe captures the host of an http(s) literal. The character
// class stops at a backslash, quote, or `)` so interpolated URLs such as
// `"https://lrclib.net\(path)"` yield the bare host, not a URL fragment.
var hatchHTTPSHostRe = regexp.MustCompile(`https?://([a-z0-9](?:[a-z0-9.-]*[a-z0-9])?)`)

// hatchNetworkSwiftFiles returns every Swift file under Sources/Hatch that
// actually performs a network request. Embedding a URL in a string is not a
// request: Previews/Dock join links (`https://meet.google.com/…`) and the
// file-and-clipboard sample data are inert. URLSession/URLRequest is the
// seam that can reach the internet, so that is what this walk selects.
func hatchNetworkSwiftFiles(t *testing.T) []string {
	t.Helper()
	root := filepath.Join("..", "Sources", "Hatch")
	var files []string
	err := filepath.WalkDir(root, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() || !strings.HasSuffix(path, ".swift") {
			return nil
		}
		body, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		src := string(body)
		if strings.Contains(src, "URLSession") || strings.Contains(src, "URLRequest") {
			files = append(files, path)
		}
		return nil
	})
	if err != nil {
		t.Fatalf("walking Sources/Hatch: %v", err)
	}
	if len(files) < 2 {
		t.Fatalf("found %d network files under Sources/Hatch; the walk is blind (expected the weather and lyrics clients)", len(files))
	}
	return files
}

// TestHatchNetworkHostsAreTheOptInServices fails when Hatch's request-capable
// code mentions any host outside the three advertised services, so a new
// upload or telemetry endpoint cannot be added without widening the promise on
// purpose.
func TestHatchNetworkHostsAreTheOptInServices(t *testing.T) {
	seen := map[string]bool{}
	for _, path := range hatchNetworkSwiftFiles(t) {
		body, err := os.ReadFile(path)
		if err != nil {
			t.Fatalf("reading %s: %v", path, err)
		}
		for _, m := range hatchHTTPSHostRe.FindAllStringSubmatch(string(body), -1) {
			seen[m[1]] = true
			if !hatchNetworkHosts[m[1]] {
				t.Errorf("%s talks to %q, which is not one of Hatch's three opt-in services (Open-Meteo, LRCLIB, Spotify artwork)", path, m[1])
			}
		}
	}
	// A guard that matches nothing cannot fail; require it to have found the
	// hosts the docs promise exist.
	for host := range hatchNetworkHosts {
		if !seen[host] {
			t.Errorf("no network file mentions %q any more: either the client moved or this allowlist is stale", host)
		}
	}
}

// TestHatchOnlineTogglesDefaultOff fails when one of the three online
// features ships enabled. Both the settings struct default and the README's
// "off until you turn it on" sentence describe the same fact; this pins the
// half a reader can't check by looking at the app.
func TestHatchOnlineTogglesDefaultOff(t *testing.T) {
	cases := []struct {
		file    string
		pattern string
		why     string
	}{
		{"WidgetPreferences.swift", `var weatherOnline = false`, "online weather must default off"},
		{"PreviewSettings.swift", `var lyricsEnabled = false`, "LRCLIB lyrics must default off"},
		{"PreviewSettings.swift", `var onlineArtwork = false`, "online Spotify artwork must default off"},
	}
	for _, c := range cases {
		var body []byte
		var path string
		err := filepath.WalkDir(filepath.Join("..", "Sources", "Hatch"), func(p string, d fs.DirEntry, err error) error {
			if err != nil || d.IsDir() || filepath.Base(p) != c.file {
				return err
			}
			path = p
			body, err = os.ReadFile(p)
			return err
		})
		if err != nil {
			t.Fatalf("walking Sources/Hatch: %v", err)
		}
		if path == "" {
			t.Fatalf("%s not found under Sources/Hatch: this guard is blind", c.file)
		}
		if !regexp.MustCompile(c.pattern).Match(body) {
			t.Errorf("%s no longer declares `%s`: %s", path, c.pattern, c.why)
		}
	}
}

// TestHatchOnlineServicesAreDocumented fails when the privacy promise drops a
// service on one side. AGENTS.md tells maintainers the list is the contract and
// README.md tells users what leaves their Mac; a fifth endpoint added here
// always needs both.
func TestHatchOnlineServicesAreDocumented(t *testing.T) {
	docs := map[string]string{
		"AGENTS.md": readRepoRootFile(t, "AGENTS.md"),
		"README.md": readRepoRootFile(t, "README.md"),
	}
	services := []string{"Open-Meteo", "LRCLIB", "Spotify"}
	for name, doc := range docs {
		for _, svc := range services {
			if !strings.Contains(doc, svc) {
				t.Errorf("%s no longer names %q in Hatch's online-services list", name, svc)
			}
		}
		if !strings.Contains(doc, "off") {
			t.Errorf("%s no longer says the online Hatch features start off", name)
		}
	}
}
