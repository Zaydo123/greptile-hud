package main

// Release-trigger guard for .github/workflows/release.yml. The `paths:` filter
// is what decides whether a merge cuts a release at all, and it fails in two
// silent directions: drop an entry and app changes stop publishing while CI
// stays green; widen it to `backend/**` and every backend-only merge tags a
// build of an unchanged app. Neither shows up until someone notices the
// releases page drifting. Like docs_routes_test.go and deploy_contract_test.go,
// this reads the workflow as text and t.Fatals when the shape it parses is
// gone, so the guard cannot quietly stop checking anything.

import (
	"os"
	"strings"
	"testing"
)

// workflowPushFilter returns the `on.push.branches` and `on.push.paths` lists
// from a workflow file. It walks indentation instead of pulling in a YAML
// parser: the standard library has none, and this file's only job is to read
// these two lists.
func workflowPushFilter(t *testing.T, text string) (branches, paths []string) {
	t.Helper()
	var section string // "", "on", "push", "branches", "paths"
	for _, line := range strings.Split(text, "\n") {
		trimmed := strings.TrimRight(line, " \t\r")
		if trimmed == "" || strings.HasPrefix(trimmed, "#") {
			continue
		}
		indent := len(trimmed) - len(strings.TrimLeft(trimmed, " "))
		body := strings.TrimSpace(trimmed)
		// Leave the block once dedented to the top level.
		if indent == 0 && body != "on:" {
			if section != "" {
				break
			}
			continue
		}
		switch {
		case indent == 0 && body == "on:":
			section = "on"
		case indent == 2 && body == "push:":
			section = "push"
		case indent == 4 && body == "branches:":
			section = "branches"
		case indent == 4 && body == "paths:":
			section = "paths"
		case indent == 4 && strings.HasSuffix(body, ":"):
			section = "" // another push trigger key (tags:, etc.)
		case indent == 6 && strings.HasPrefix(body, "- "):
			item := strings.Trim(strings.TrimSpace(strings.TrimPrefix(body, "- ")), `"'`)
			switch section {
			case "branches":
				branches = append(branches, item)
			case "paths":
				paths = append(paths, item)
			}
		}
	}
	return branches, paths
}

func releaseFilter(t *testing.T) (branches, paths []string) {
	t.Helper()
	branches, paths = workflowPushFilter(t, readRepoFile(t, "../.github/workflows/release.yml"))
	if len(paths) == 0 {
		t.Fatal("release.yml has no on.push.paths list: the trigger shape changed, so this guard is now blind")
	}
	if len(branches) == 0 {
		t.Fatal("release.yml has no on.push.branches list: the trigger shape changed, so this guard is now blind")
	}
	return branches, paths
}

// TestReleasePublishesOnlyFromMain keeps tags off feature branches. A release
// pushed from anywhere but main ships an app that is not what users installed.
func TestReleasePublishesOnlyFromMain(t *testing.T) {
	branches, _ := releaseFilter(t)
	if len(branches) != 1 || branches[0] != "main" {
		t.Fatalf("release.yml pushes on branches %v; releases must come from main only", branches)
	}
}

// TestReleasePathsCoverAppChanges pins the app-side inputs AGENTS.md says cut a
// release. Losing one means app changes merge to main and never publish.
func TestReleasePathsCoverAppChanges(t *testing.T) {
	_, paths := releaseFilter(t)
	have := make(map[string]bool, len(paths))
	for _, p := range paths {
		have[p] = true
	}
	for _, want := range []string{
		"Sources/**", // every Swift file: the app itself
		"build.sh",   // build config
		"Info.plist", // bundle metadata and version baseline
		"scripts/**", // next-version.sh and icon generation
		".github/workflows/ci.yml",
		".github/workflows/release.yml",
	} {
		if !have[want] {
			t.Fatalf("release.yml paths are missing %q; changes to it would merge to main without a release (paths: %v)", want, paths)
		}
	}
}

// TestReleasePathsExcludeBackend keeps backend-only merges from tagging a
// release of an app that did not change: backend ships via Render, and
// release.yml builds the macOS app.
func TestReleasePathsExcludeBackend(t *testing.T) {
	_, paths := releaseFilter(t)
	for _, p := range paths {
		if p == "backend" || strings.HasPrefix(p, "backend/") {
			t.Fatalf("release.yml watches %q; a backend-only merge would publish an unchanged app", p)
		}
	}
}

// TestReleasePathsPointAtRealFiles catches a renamed or moved input that the
// filter no longer matches. Literal entries must exist; globs must have a real
// base directory.
func TestReleasePathsPointAtRealFiles(t *testing.T) {
	_, paths := releaseFilter(t)
	for _, p := range paths {
		target := strings.TrimSuffix(p, "/**")
		if _, err := os.Stat("../" + target); err != nil {
			t.Fatalf("release.yml watches %q but %s does not exist: %v", p, target, err)
		}
	}
}
