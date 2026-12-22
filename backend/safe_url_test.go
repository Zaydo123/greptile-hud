package main

// Safe-URL open guard.
//
// AGENTS.md's UI invariants require that "GitHub-provided links should only open
// through the existing HTTP/HTTPS validation helper" (openWebURL in
// Sources/HUDView.swift). Nothing pinned that: the helper could lose its scheme
// check, and a view could call NSWorkspace.shared.open on a URL straight from
// the GitHub API, without any test noticing.
//
// The helper is the only place that should turn a GitHub-supplied string into a
// browser open. The handful of other open sites are hardcoded literals (the
// repo link, the System Settings deep link) or local files (the screenshot
// folder and screenshot cards), and Updater's "Download Manually" link is a
// GitHub API URL that must go through the helper too.
//
// Scope is root Sources/*.swift only — Sources/Hatch is vendored and keeps its
// own open paths.
//
// Stdlib only — no new dependency.

import (
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"testing"
)

var nsWorkspaceOpenRe = regexp.MustCompile(`NSWorkspace\.shared\.open[A-Za-z]*\(`)

// openWebURLCallRe matches the helper's own NSWorkspace call. It is the one
// direct open that is not an allowlist exception; the helper is the gate.
var openWebURLCallRe = regexp.MustCompile(`NSWorkspace\.shared\.open\(url\)`)

func TestOpenWebURLGuardsScheme(t *testing.T) {
	hud := readRepoRootFile(t, "Sources/HUDView.swift")

	if n := strings.Count(hud, "func openWebURL(_ string: String)"); n != 1 {
		t.Fatalf("expected exactly one `func openWebURL(_ string: String)` in Sources/HUDView.swift, found %d", n)
	}

	// The guard must parse the string, lowercase the scheme, and only accept
	// http/https — a non-web scheme from the GitHub API must never reach
	// NSWorkspace. Anchor each piece so a reworded guard fails loudly rather
	// than passing on a substring that happens to remain.
	guards := []struct {
		what string
		re   *regexp.Regexp
	}{
		{
			"parses the input as a URL",
			regexp.MustCompile(`guard let url = URL\(string: string\),`),
		},
		{
			"reads the scheme case-insensitively",
			regexp.MustCompile(`let scheme = url\.scheme\?\.lowercased\(\)`),
		},
		{
			"accepts only http or https",
			regexp.MustCompile(`scheme == "http" \|\| scheme == "https"`),
		},
		{
			"returns without opening on a bad scheme",
			regexp.MustCompile(`scheme == "http" \|\| scheme == "https" else \{ return \}`),
		},
	}
	for _, g := range guards {
		if len(g.re.FindAllStringIndex(hud, -1)) == 0 {
			t.Errorf("openWebURL guard drifted: %s (pattern %s matches nothing)", g.what, g.re)
		}
	}

	// The helper's body must actually open the validated url. Slice from the
	// declaration to the next top-level `// MARK:` so a second open elsewhere in
	// HUDView cannot satisfy this check.
	start := strings.Index(hud, "func openWebURL(_ string: String)")
	if start < 0 {
		t.Fatal("openWebURL declaration not found")
	}
	body := hud[start:]
	if end := strings.Index(body, "\n// MARK:"); end >= 0 {
		body = body[:end]
	}
	if !openWebURLCallRe.MatchString(body) {
		t.Errorf("openWebURL no longer opens the validated url: %s matches nothing in the helper body", openWebURLCallRe)
	}
}

func TestOnlyOpenWebURLAndDocumentedLiteralsOpenWorkspaceURLs(t *testing.T) {
	entries, err := os.ReadDir("../Sources")
	if err != nil {
		t.Fatalf("read ../Sources: %v", err)
	}

	// Allowlisted direct NSWorkspace opens in root Sources, by count. Each entry
	// is a hardcoded literal URL or a local file URL — never a value that came
	// back from a GitHub API response.
	//
	//   HUDView.swift       the helper's NSWorkspace.shared.open(url) itself
	//   main.swift          the hardcoded repo URL (showAbout) and the hardcoded
	//                       x-apple.systempreferences: deep link (openAccessibility)
	//   Screenshots.swift   the screenshot folder + a screenshot card's local file
	//                       URL (openFolder / card.url)
	//
	// Update this map only together with the source comment in the changed file,
	// and never add a GitHub-provided URL here — route it through openWebURL.
	allowed := map[string]int{
		"HUDView.swift":     1,
		"main.swift":        2,
		"Screenshots.swift": 2,
	}

	direct := map[string]int{}
	var scanned int
	for _, e := range entries {
		if e.IsDir() || filepath.Ext(e.Name()) != ".swift" {
			continue
		}
		raw, err := os.ReadFile(filepath.Join("../Sources", e.Name()))
		if err != nil {
			t.Fatalf("read ../Sources/%s: %v", e.Name(), err)
		}
		scanned++
		if n := len(nsWorkspaceOpenRe.FindAllStringIndex(string(raw), -1)); n > 0 {
			direct[e.Name()] = n
		}
	}
	if scanned == 0 {
		t.Fatal("no Swift files scanned under ../Sources — guard went blind")
	}
	// A renamed helper or moved open would drop HUDView.swift from `direct`;
	// require it so this guard can't silently stop covering the helper.
	if direct["HUDView.swift"] == 0 {
		t.Errorf("no NSWorkspace.shared.open in HUDView.swift — openWebURL no longer opens anything (or moved)")
	}

	files := make([]string, 0, len(direct))
	for f := range direct {
		files = append(files, f)
	}
	sort.Strings(files)
	for _, f := range files {
		want, ok := allowed[f]
		if !ok {
			t.Errorf("%s calls NSWorkspace.shared.open directly (%d time(s)) — GitHub-provided URLs must go through openWebURL", f, direct[f])
			continue
		}
		if direct[f] != want {
			t.Errorf("%s has %d direct NSWorkspace.shared.open call(s), allowlist says %d — read the file and route any GitHub URL through openWebURL", f, direct[f], want)
		}
	}
	for f := range allowed {
		if _, ok := direct[f]; !ok {
			t.Errorf("allowlist names %s but it has no direct NSWorkspace.shared.open — remove the stale entry", f)
		}
	}
}

func TestUpdaterOpensGitHubReleaseLinkThroughHelper(t *testing.T) {
	updater := readRepoRootFile(t, "Sources/Updater.swift")
	if len(nsWorkspaceOpenRe.FindAllStringIndex(updater, -1)) != 0 {
		t.Errorf("Sources/Updater.swift opens a URL directly — release.htmlURL comes from the GitHub API, route it through openWebURL")
	}
	re := regexp.MustCompile(`openWebURL\(release\.htmlURL\.absoluteString\)`)
	if len(re.FindAllStringIndex(updater, -1)) != 1 {
		t.Errorf("Sources/Updater.swift must open the release's html_url via openWebURL(release.htmlURL.absoluteString); %s matched %d time(s)", re, len(re.FindAllStringIndex(updater, -1)))
	}
}

func TestGitHubClickThroughsUseTheHelper(t *testing.T) {
	hud := readRepoRootFile(t, "Sources/HUDView.swift")
	for _, field := range []string{"pr.url", "run.url"} {
		re := regexp.MustCompile(`openWebURL\(` + regexp.QuoteMeta(field) + `\)`)
		if len(re.FindAllStringIndex(hud, -1)) == 0 {
			t.Errorf("no `openWebURL(%s)` click-through in Sources/HUDView.swift — a GitHub-provided link may be opened around the helper", field)
		}
	}
}
