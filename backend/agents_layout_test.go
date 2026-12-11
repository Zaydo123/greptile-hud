package main

// Doc-drift guard for AGENTS.md's repository layout. AGENTS.md is the contract
// every contributor (human or agent) reads before editing, and its
// "## Repository layout" section is the map: one backticked line per source
// module, saying what that file owns. Nothing at build time compares that map
// to the tree, so a new top-level module can land undocumented, and a renamed
// or deleted file can leave a line pointing at nothing — both stay green and
// the next reader is sent to the wrong place. That is exactly how the Hatch
// merge would have gone unnoticed if its line had been forgotten.
//
// These tests read AGENTS.md as text and walk the real `Sources/` directory,
// the same way the *_sql_test.go files pin SQL. Every pattern that must match
// t.Fatal's when it matches nothing, so the guard cannot go quietly blind.

import (
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"testing"
)

// agentsLayoutPathRe captures a backticked file path inside the layout section,
// e.g. `Sources/Usage.swift` or `GreptileHUD.icns`. Directory mentions
// (`Sources/Hatch/`) carry a trailing slash and are captured separately by
// agentsLayoutDirRe.
var agentsLayoutPathRe = regexp.MustCompile("`([A-Za-z0-9_./-]+\\.(?:swift|go|plist|sh|md|ya?ml|html|icns|svg))`")

// agentsLayoutDirRe captures a backticked directory mention.
var agentsLayoutDirRe = regexp.MustCompile("`([A-Za-z0-9_./-]+/)`")

// agentsLayoutRoots are the directories a short relative mention may resolve
// against. The layout deliberately writes Hatch's files short and relative to
// their folder (`App/HatchFeature.swift`) because the section has just named
// `Sources/Hatch/`, so those two spellings mean the same file.
var agentsLayoutRoots = []string{"", "Sources/", "Sources/Hatch/", "Resources/", "backend/"}

// agentsLayoutSection returns just the body of "## Repository layout", so a
// path mentioned elsewhere in AGENTS.md cannot satisfy a layout check.
func agentsLayoutSection(t *testing.T) string {
	t.Helper()
	doc := readRepoRootFile(t, "AGENTS.md")
	_, rest, ok := strings.Cut(doc, "## Repository layout")
	if !ok {
		t.Fatal("AGENTS.md has no \"## Repository layout\" section: this guard is blind")
	}
	section, _, ok := strings.Cut(rest, "\n## ")
	if !ok {
		t.Fatal("AGENTS.md's layout section is not followed by another section: this guard is blind")
	}
	return section
}

// TestAgentsLayoutPathsExist fails when the layout points at a file that is no
// longer in the tree, which is what a rename or a delete leaves behind.
func TestAgentsLayoutPathsExist(t *testing.T) {
	section := agentsLayoutSection(t)
	matches := agentsLayoutPathRe.FindAllStringSubmatch(section, -1)
	if len(matches) < 15 {
		t.Fatalf("only %d file paths matched in AGENTS.md's layout section: the guard is blind", len(matches))
	}

	seen := map[string]bool{}
	for _, m := range matches {
		name := m[1]
		if seen[name] {
			continue
		}
		seen[name] = true
		var tried []string
		found := false
		for _, root := range agentsLayoutRoots {
			candidate := filepath.Join("..", root, name)
			tried = append(tried, candidate)
			if info, err := os.Stat(candidate); err == nil && !info.IsDir() {
				found = true
				break
			}
		}
		if !found {
			t.Errorf("AGENTS.md's layout names %s, which is not in the tree (looked in %s)", name, strings.Join(tried, ", "))
		}
	}

	// Every backticked directory mention must exist too; a stale folder name is
	// just as misleading as a stale file name. `GreptileHUD.app/` is the one
	// exception: the layout names it precisely to say it is generated build
	// output and must never be committed, so its absence is the correct state.
	for _, m := range agentsLayoutDirRe.FindAllStringSubmatch(section, -1) {
		if strings.HasSuffix(m[1], ".app/") {
			continue
		}
		dir := filepath.Join("..", m[1])
		if info, err := os.Stat(dir); err != nil || !info.IsDir() {
			t.Errorf("AGENTS.md's layout names directory %s, which is not in the tree", m[1])
		}
	}
}

// TestAgentsLayoutListsEveryTopLevelSource fails when a Swift module sits at
// the top of Sources/ without a layout line saying what it owns. Subfolders
// such as Sources/Hatch/ are described as a whole on purpose (they hold dozens
// of vendored files), so only the top level and the immediate folders are
// checked here.
func TestAgentsLayoutListsEveryTopLevelSource(t *testing.T) {
	section := agentsLayoutSection(t)

	entries, err := os.ReadDir("../Sources")
	if err != nil {
		t.Fatalf("read ../Sources: %v", err)
	}
	var files, dirs []string
	for _, e := range entries {
		switch {
		case e.IsDir():
			dirs = append(dirs, "Sources/"+e.Name()+"/")
		case strings.HasSuffix(e.Name(), ".swift"):
			files = append(files, "Sources/"+e.Name())
		}
	}
	sort.Strings(files)
	sort.Strings(dirs)
	if len(files) < 5 {
		t.Fatalf("only %d Swift files found under Sources: the tree moved and this guard is blind", len(files))
	}

	for _, f := range files {
		if !strings.Contains(section, "`"+f+"`") {
			t.Errorf("Sources/%s is not described in AGENTS.md's Repository layout; every top-level module gets a line saying what it owns", strings.TrimPrefix(f, "Sources/"))
		}
	}
	for _, d := range dirs {
		if !strings.Contains(section, "`"+d+"`") {
			t.Errorf("Sources/%s folder is not described in AGENTS.md's Repository layout", strings.TrimPrefix(d, "Sources/"))
		}
	}
}
