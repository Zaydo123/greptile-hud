package main

// Build-output ignore guard.
//
// AGENTS.md says `GreptileHUD.app/` is generated build output and must not be
// committed, and release.yml publishes four packaged artifacts from the repo
// root (the zip, the dmg and their checksums). None of those files exist in
// CI's checkout — they are only produced on a Mac — so a `.gitignore` entry
// that goes missing stays green in every job and only bites the next person
// who runs ./build.sh and commits with a careless `git add .`. A build artifact
// committed once lives in history and gets its own release asset shadow.
//
// So this pins `.gitignore` against the two things that create those files:
// the asset list in release.yml's `gh release create` line and build.sh's
// APP/DMG output variables. Like the *_sql_test.go guards, it reads the real
// sources as text and t.Fatal's when a pattern matches nothing so it cannot go
// quietly blind.

import (
	"os/exec"
	"regexp"
	"strings"
	"testing"
)

// releaseArtifactRe captures the bare asset filenames on release.yml's
// `gh release create` line (e.g. GreptileHUD.zip.sha256).
var releaseArtifactRe = regexp.MustCompile(`GreptileHUD(?:\.[A-Za-z0-9]+)+`)

// buildShOutputRe captures the repo-root output path a build.sh variable points
// at, e.g. APP="$ROOT/GreptileHUD.app" -> GreptileHUD.app.
var buildShOutputRe = regexp.MustCompile(`(?:APP|DMG)="\$ROOT/([^"]+)"`)

// gitignoreEntries returns the non-blank, non-comment lines of .gitignore.
func gitignoreEntries(t *testing.T) map[string]bool {
	t.Helper()
	raw := readRepoRootFile(t, ".gitignore")
	entries := map[string]bool{}
	for _, line := range strings.Split(raw, "\n") {
		line = strings.TrimSpace(line)
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		entries[line] = true
	}
	if len(entries) < 5 {
		t.Fatalf(".gitignore parsed to only %d entries: the guard is blind", len(entries))
	}
	return entries
}

// TestGitignoreCoversBuildArtifacts fails when a file the release workflow
// publishes, or an output of build.sh, is no longer ignored.
func TestGitignoreCoversBuildArtifacts(t *testing.T) {
	entries := gitignoreEntries(t)

	release := readRepoRootFile(t, ".github/workflows/release.yml")
	var createLine string
	for _, line := range strings.Split(release, "\n") {
		if strings.Contains(line, "gh release create") {
			createLine = line
			break
		}
	}
	if createLine == "" {
		t.Fatal("release.yml has no `gh release create` line: this guard is blind")
	}
	artifacts := releaseArtifactRe.FindAllString(createLine, -1)
	if len(artifacts) < 4 {
		t.Fatalf("release.yml's publish line names only %d artifacts (%v): this guard is blind", len(artifacts), artifacts)
	}

	var wanted []string
	wanted = append(wanted, artifacts...)

	buildSh := readRepoRootFile(t, "build.sh")
	buildOutputs := buildShOutputRe.FindAllStringSubmatch(buildSh, -1)
	if len(buildOutputs) < 2 {
		t.Fatalf("build.sh names only %d ROOT outputs: this guard is blind", len(buildOutputs))
	}
	for _, m := range buildOutputs {
		name := m[1]
		if strings.HasSuffix(name, ".app") {
			// A directory ignore needs the trailing slash so git matches the
			// bundle, and so its contents can't be staged file-by-file.
			name += "/"
		}
		wanted = append(wanted, name)
	}

	seen := map[string]bool{}
	for _, name := range wanted {
		if seen[name] {
			continue
		}
		seen[name] = true
		if !entries[name] {
			t.Errorf(".gitignore no longer ignores build artifact %q", name)
		}
	}

	// The invariant AGENTS.md states outright: none of these may be tracked,
	// even if someone force-added one past the ignore rule.
	for name := range seen {
		bare := strings.TrimSuffix(name, "/")
		out, err := gitLsFiles("..", name)
		if err != nil {
			t.Skipf("git unavailable, skipping tracked-artifact check: %v", err)
		}
		if strings.TrimSpace(out) != "" {
			bare = strings.TrimSpace(out)
			t.Errorf("build artifact %q is tracked in git (git ls-files: %s)", name, bare)
		}
	}
}

// gitLsFiles runs `git ls-files -- <path>` in dir and returns its stdout.
func gitLsFiles(dir, path string) (string, error) {
	cmd := exec.Command("git", "ls-files", "--", path)
	cmd.Dir = dir
	out, err := cmd.Output()
	return string(out), err
}
