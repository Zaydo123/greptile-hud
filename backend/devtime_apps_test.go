package main

// Doc-drift guard for the devtime agent's watched-app list.
//
// backend/README.md tells a Mac user which apps the standalone agent watches
// ("Watched apps: Cursor, VS Code (and Insiders), … — override with VC_APPS"),
// but the real list is the APPS default inside client/devtime.sh: a comma list
// of pgrep process names. The script runs on machines that never install Go,
// so no build step compares the two — adding an app to the script leaves the
// README promising a list it no longer fully watches, and naming one only in
// the README advertises a pgrep that can never match. Both directions fail
// here, the same way client_agent_test.go pins the script's route and payload.
//
// The README is prose, not a machine list: "Code" and "Code - Insiders" are
// folded into "VS Code (and Insiders)", so those two names carry an explicit
// alias below. A new prose form has to be added deliberately, in the same
// commit as the app it describes.

import (
	"regexp"
	"strings"
	"testing"
)

// devtimeAppsDefaultRe captures the script's default list from
// `APPS="${VC_APPS:-Cursor,Code - Insiders,…}"`.
var devtimeAppsDefaultRe = regexp.MustCompile(`APPS="\$\{VC_APPS:-([^}"]*)\}"`)

// devtimeWatchedProseRe captures backend/README.md's watched-app list, which
// sits between "Watched apps: " and the override sentence. flattenDoc has
// already collapsed the hand-wrapped lines into one.
var devtimeWatchedProseRe = regexp.MustCompile(`Watched apps: (.*?) — override with`)

// readmeWatchedAliases maps a pgrep process name to the prose phrase that
// stands for it in backend/README.md. Only names the README intentionally
// groups belong here; everything else must be spelled identically on both
// sides.
var readmeWatchedAliases = map[string]string{
	"Code":            "VS Code (and Insiders)",
	"Code - Insiders": "VS Code (and Insiders)",
}

// splitCommaList trims each entry and rejects an empty one, so a trailing
// comma or a doubled separator can't quietly drop or invent an app.
func splitCommaList(t *testing.T, what, list string) []string {
	t.Helper()
	var out []string
	for _, item := range strings.Split(list, ",") {
		item = strings.TrimSpace(item)
		if item == "" {
			t.Fatalf("%s has an empty entry in %q", what, list)
		}
		out = append(out, item)
	}
	if len(out) == 0 {
		t.Fatalf("%s parsed to no apps from %q", what, list)
	}
	return out
}

// TestDevtimeAgentWatchedAppsMatchReadme pins backend/README.md's watched-app
// list to the APPS default in client/devtime.sh, in both directions.
func TestDevtimeAgentWatchedAppsMatchReadme(t *testing.T) {
	script := readDevtimeAgent(t)
	doc := flattenDoc(readRepoFile(t, "README.md"))

	rawScriptApps := mustCapture(t, "devtime agent APPS default", script, devtimeAppsDefaultRe)
	scriptApps := splitCommaList(t, "client/devtime.sh APPS default", rawScriptApps)

	rawReadmeApps := mustCapture(t, "backend/README.md watched-apps list", doc, devtimeWatchedProseRe)
	readmeApps := splitCommaList(t, "backend/README.md watched-apps list", rawReadmeApps)

	scriptSet := make(map[string]bool, len(scriptApps))
	for _, app := range scriptApps {
		scriptSet[app] = true
	}
	readmeSet := make(map[string]bool, len(readmeApps))
	for _, app := range readmeApps {
		readmeSet[app] = true
	}

	// Every app the script watches must be named in the README, either
	// verbatim or through a deliberate alias.
	for _, app := range scriptApps {
		if readmeSet[app] {
			continue
		}
		alias, ok := readmeWatchedAliases[app]
		if !ok {
			t.Errorf("client/devtime.sh watches %q but backend/README.md's watched-apps list does not name it (add it or add an alias in readmeWatchedAliases)", app)
			continue
		}
		if !readmeSet[alias] {
			t.Errorf("client/devtime.sh watches %q, aliased to %q, but backend/README.md no longer lists that phrase", app, alias)
		}
	}

	// Every alias must still correspond to something the script watches and
	// the README still prints; a removed app must not leave a stale alias.
	aliasTargets := make(map[string]bool)
	for app, phrase := range readmeWatchedAliases {
		aliasTargets[phrase] = true
		if !scriptSet[app] {
			t.Errorf("readmeWatchedAliases still maps %q, which client/devtime.sh no longer watches", app)
		}
		if !readmeSet[phrase] {
			t.Errorf("readmeWatchedAliases maps to %q, which backend/README.md no longer lists", phrase)
		}
	}

	// And nothing may be advertised that the agent would never pgrep.
	for _, app := range readmeApps {
		if scriptSet[app] || aliasTargets[app] {
			continue
		}
		t.Errorf("backend/README.md lists %q as watched, but client/devtime.sh's APPS default never pgrep's it", app)
	}

	// The override sentence must name the same env var the script reads.
	wantVar := mustCapture(t, "README override env var", doc,
		regexp.MustCompile("override with `(VC_[A-Z_]+)`"))
	if wantVar != "VC_APPS" {
		t.Errorf("backend/README.md says to override the watched apps with %s, want VC_APPS", wantVar)
	}
	if !strings.Contains(script, `APPS="${`+wantVar+`:-`) {
		t.Errorf("client/devtime.sh does not read %s for its APPS default", wantVar)
	}
}
