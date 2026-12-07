package main

// Contract guard for .github/workflows/ci.yml itself. Every other test in this
// package trusts CI to run it, so ci.yml is the one file whose drift is
// invisible: edit its triggers or drop a step and the suite never notices,
// because the check that would have failed is the one that changed.
//
// The two silent failures this pins:
//
//   - CI starts running on `main`. It is pull_request plus push to every branch
//     but main on purpose (AGENTS.md): main is gated by the PR run, and a push
//     run on main would duplicate every merge.
//   - A job stops doing its job. `go test ./...` or `./build.sh` disappears in
//     a refactor and the workflow still reports green, so untested or unbuilt
//     code lands on main.
//
// Like release_paths_test.go and deploy_contract_test.go this reads the
// workflow as text (the standard library has no YAML parser) and t.Fatals when
// the shape it parses is gone, so the guard cannot quietly stop checking.
//
// Stdlib only — no new dependency.

import (
	"strings"
	"testing"
)

const ciWorkflowPath = "../.github/workflows/ci.yml"

// ciIndent counts leading spaces; these workflows are space-indented.
func ciIndent(line string) int {
	return len(line) - len(strings.TrimLeft(line, " "))
}

// ciBodyLines returns the non-blank, non-comment lines between a top-level key
// and the next top-level line.
func ciBodyLines(lines []string, start int) []string {
	var body []string
	for _, line := range lines[start+1:] {
		trimmed := strings.TrimRight(line, " \t\r")
		if strings.TrimSpace(trimmed) == "" || strings.HasPrefix(strings.TrimSpace(trimmed), "#") {
			continue
		}
		if ciIndent(trimmed) == 0 {
			break
		}
		body = append(body, trimmed)
	}
	return body
}

// ciBlock returns the body lines of a top-level key. It fatals rather than
// returning empty when the key is absent, so a renamed top-level key cannot
// leave every assertion below vacuously true.
func ciBlock(t *testing.T, text, key string) []string {
	t.Helper()
	lines := strings.Split(text, "\n")
	for i, line := range lines {
		if strings.TrimRight(line, " \t\r") == key+":" {
			body := ciBodyLines(lines, i)
			if len(body) == 0 {
				t.Fatalf("%s: top-level %q is empty: this guard is blind", ciWorkflowPath, key)
			}
			return body
		}
	}
	t.Fatalf("%s has no top-level %q block: the workflow shape changed, so this guard is blind", ciWorkflowPath, key)
	return nil
}

// ciSubBlocks splits a block body into its direct children (one indentation
// level in), keyed by name, with child bodies as raw text. Nested keys are
// folded into the same string, which is all the callers need.
func ciSubBlocks(t *testing.T, body []string, indent int) map[string]string {
	t.Helper()
	blocks := make(map[string]string)
	order := []string{}
	current := ""
	for _, line := range body {
		if ciIndent(line) != indent {
			if current != "" {
				blocks[current] += strings.TrimSpace(line) + "\n"
			}
			continue
		}
		name := strings.TrimSuffix(strings.TrimSpace(line), ":")
		if name == strings.TrimSpace(line) {
			t.Fatalf("%s: expected a nested key at indent %d, got %q", ciWorkflowPath, indent, strings.TrimSpace(line))
		}
		current = name
		blocks[name] = ""
		order = append(order, name)
	}
	if len(order) == 0 {
		t.Fatalf("%s: parsed no keys at indent %d: this guard is blind", ciWorkflowPath, indent)
	}
	return blocks
}

func ciWorkflow(t *testing.T) string {
	t.Helper()
	return readRepoFile(t, ciWorkflowPath)
}

// ciTriggers returns each entry under `on:` with its nested lists (branches,
// branches-ignore, paths) already collected, plus the trigger's direct items.
func ciTriggers(t *testing.T) map[string]map[string][]string {
	t.Helper()
	triggers := make(map[string]map[string][]string)
	current, sub := "", ""
	for _, line := range ciBlock(t, ciWorkflow(t), "on") {
		trimmed := strings.TrimSpace(line)
		indent := ciIndent(line)
		switch {
		case indent == 2 && strings.HasSuffix(trimmed, ":"):
			current = strings.TrimSuffix(trimmed, ":")
			sub = ""
			triggers[current] = map[string][]string{}
		case indent == 2:
			t.Fatalf("%s: unexpected `on:` entry %q", ciWorkflowPath, trimmed)
		case indent == 4 && strings.HasSuffix(trimmed, ":"):
			sub = strings.TrimSuffix(trimmed, ":")
			triggers[current][sub] = nil
		case indent == 4:
			// An inline form such as `branches-ignore: [main]`.
			key, value, ok := strings.Cut(trimmed, ":")
			if !ok {
				t.Fatalf("%s: unexpected `on:` line %q", ciWorkflowPath, trimmed)
			}
			triggers[current][key] = ciList(value)
		case indent >= 6 && strings.HasPrefix(trimmed, "- "):
			triggers[current][sub] = append(triggers[current][sub], strings.Trim(strings.TrimSpace(strings.TrimPrefix(trimmed, "- ")), `"'`))
		default:
			t.Fatalf("%s: unparsed `on:` line %q: this guard is blind", ciWorkflowPath, trimmed)
		}
	}
	if len(triggers) == 0 {
		t.Fatalf("%s: no triggers parsed: this guard is blind", ciWorkflowPath)
	}
	return triggers
}

// ciList parses `[main, dev]` / a bare `main`, returning trimmed items.
func ciList(raw string) []string {
	raw = strings.TrimSpace(raw)
	raw = strings.Trim(raw, "[]")
	if raw == "" {
		return nil
	}
	var items []string
	for _, item := range strings.Split(raw, ",") {
		if item = strings.Trim(strings.TrimSpace(item), `"'`); item != "" {
			items = append(items, item)
		}
	}
	return items
}

// CI must keep gating pull requests (that is the merge check) and every branch
// push, but never main, so a merge does not run the suite twice.
func TestCITriggersPullRequestsAndIgnoresMain(t *testing.T) {
	triggers := ciTriggers(t)

	if _, ok := triggers["pull_request"]; !ok {
		t.Fatalf("%s no longer runs on pull_request: nothing gates a merge", ciWorkflowPath)
	}
	push, ok := triggers["push"]
	if !ok {
		t.Fatalf("%s has no push trigger: branches merge to main with no build", ciWorkflowPath)
	}
	ignored := push["branches-ignore"]
	if len(ignored) != 1 || ignored[0] != "main" {
		t.Fatalf("%s push branches-ignore = %v, want exactly [main]", ciWorkflowPath, ignored)
	}
	for _, branch := range push["branches"] {
		if branch == "main" || branch == "**" || branch == "*" {
			t.Fatalf("%s push runs on %q: a merge would re-run the suite main already passed", ciWorkflowPath, branch)
		}
	}
}

// Each job keeps the runner it needs: the app only builds on macOS, and the
// backend gates must stay on the cheaper Ubuntu runner.
func TestCIJobsKeepTheirRunners(t *testing.T) {
	jobs := ciSubBlocks(t, ciBlock(t, ciWorkflow(t), "jobs"), 2)
	for job, wantPrefix := range map[string]string{
		"build":   "macos-",
		"backend": "ubuntu-",
		"landing": "ubuntu-",
	} {
		body, ok := jobs[job]
		if !ok {
			t.Fatalf("%s has no %q job (jobs: %v)", ciWorkflowPath, job, jobNames(jobs))
		}
		runner := ""
		for _, line := range strings.Split(body, "\n") {
			if key, value, ok := strings.Cut(strings.TrimSpace(line), ":"); ok && key == "runs-on" {
				runner = strings.TrimSpace(value)
			}
		}
		if !strings.HasPrefix(runner, wantPrefix) {
			t.Fatalf("%s job %q runs on %q, want a %q runner", ciWorkflowPath, job, runner, wantPrefix)
		}
	}
}

// The backend job is the only thing that runs the Go suite. Losing a gate here
// means unformatted, unvetted, unbuilt or untested code merges green.
func TestCIBackendJobRunsEveryGate(t *testing.T) {
	jobs := ciSubBlocks(t, ciBlock(t, ciWorkflow(t), "jobs"), 2)
	body, ok := jobs["backend"]
	if !ok {
		t.Fatalf("%s has no backend job (jobs: %v)", ciWorkflowPath, jobNames(jobs))
	}
	for _, gate := range []string{
		"gofmt -l",
		"go vet ./...",
		"go build ./...",
		"go test ./...",
		"docker build",
		"-f Dockerfile",
	} {
		if !strings.Contains(body, gate) {
			t.Fatalf("%s backend job no longer runs %q", ciWorkflowPath, gate)
		}
	}
}

// The build job must build and then verify the universal, ad-hoc-signed app;
// a green run that only compiled would publish nothing installable.
func TestCIBuildJobBuildsAndVerifiesTheApp(t *testing.T) {
	jobs := ciSubBlocks(t, ciBlock(t, ciWorkflow(t), "jobs"), 2)
	body, ok := jobs["build"]
	if !ok {
		t.Fatalf("%s has no build job (jobs: %v)", ciWorkflowPath, jobNames(jobs))
	}
	for _, step := range []string{
		"./build.sh",
		"codesign --verify --deep --strict",
		"lipo GreptileHUD.app/Contents/MacOS/GreptileHUD -verify_arch x86_64 arm64",
		"git diff --check",
	} {
		if !strings.Contains(body, step) {
			t.Fatalf("%s build job no longer runs %q", ciWorkflowPath, step)
		}
	}
}

func jobNames(jobs map[string]string) []string {
	names := make([]string, 0, len(jobs))
	for name := range jobs {
		names = append(names, name)
	}
	return names
}
