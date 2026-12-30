package main

// Contract guard for the Actions column, whose rules live in AGENTS.md but in
// Swift code no CI step executes.
//
// The promises pinned here are the ones a casual edit breaks silently:
//
//   - Every `gh` call is gated by `GHGate`: at most 4 in flight app-wide, and a
//     rate limit pauses *all* calls (2 min, doubling to 15) instead of retrying
//     into GitHub's secondary limit.
//   - The repo set for `refreshRuns` is open-PR repos, then recently merged
//     repos, then (only if both are empty) pushed repos, capped at 8.
//   - "Everyone" drops the `actor=` query filter and must not drop the
//     human-trigger event filter, or the column fills with cron noise.
//   - The run list is published before step enrichment, and step detail is only
//     fetched for running or failed runs, capped.
//   - `RunStack` collapses runs only within the same repo + workflow file +
//     state, keys the stack on that bucket (not the lead run), filters search
//     before stacking, and every sort ends on the unique bucket key.
//
// Read the real Swift sources as text and t.Fatal when a pattern matches
// nothing, so the guard cannot silently go blind.
//
// Stdlib only — no new dependency.

import (
	"regexp"
	"strings"
	"testing"
)

// stripLineComments removes `// …` tails (not URLs in string literals: the
// patterns below never span one) so wording changes in comments can't fail the
// contract, and collapses whitespace so multi-line Swift blocks match one line.
func normalizeSwift(s string) string {
	lines := strings.Split(s, "\n")
	for i, ln := range lines {
		if idx := strings.Index(ln, "//"); idx >= 0 {
			ln = ln[:idx]
		}
		lines[i] = ln
	}
	return strings.Join(strings.Fields(strings.Join(lines, "\n")), " ")
}

func TestGHGateLimitsAndPause(t *testing.T) {
	gh := readRepoRootFile(t, "Sources/GitHub.swift")

	if got := mustCapture(t, "GHGate.maxConcurrent", gh,
		regexp.MustCompile(`private let maxConcurrent = ([0-9]+)`)); got != "4" {
		t.Fatalf("GHGate.maxConcurrent = %s, want 4 (AGENTS.md: at most 4 gh calls in flight app-wide)", got)
	}

	// 2 min, doubling to 15: 120 * 2^n clamped to 900.
	m := regexp.MustCompile(`backoff = min\(max\(backoff \* 2, ([0-9]+)\), ([0-9]+)\)`).
		FindStringSubmatch(gh)
	if m == nil {
		t.Fatalf("GHGate backoff clamp not found: this guard is blind")
	}
	if m[1] != "120" || m[2] != "900" {
		t.Fatalf("GHGate backoff clamp = %s..%s, want 120..900 (2 min doubling to 15)", m[1], m[2])
	}

	// A rate-limited gh call must trip the gate, not be retried around it.
	if !strings.Contains(gh, "throw GHError.rateLimited(until: await GHGate.shared.tripped())") {
		t.Errorf("GH.run no longer trips GHGate on a rate-limit error")
	}
	// Every gh spawn must go through the gate.
	if !regexp.MustCompile(`try await GHGate\.shared\.acquire\(\)`).MatchString(gh) {
		t.Errorf("GH.run no longer acquires GHGate before spawning gh")
	}
}

func TestActionsRunsPipelineContract(t *testing.T) {
	gh := readRepoRootFile(t, "Sources/GitHub.swift")
	body := normalizeSwift(swiftFuncBody(t, gh, "private func refreshRuns(for prs: [PR]) async"))

	// Repo set: open-PR repos, then merged, then pushed only when both are empty.
	prLoop := strings.Index(body, "for pr in prs where !repos.contains(pr.repo) { repos.append(pr.repo) }")
	mergedLoop := strings.Index(body, "for m in merged where !repos.contains(m.repo) { repos.append(m.repo) }")
	pushed := strings.Index(body, "repos = await GH.recentlyPushedRepos(login: login)")
	if prLoop < 0 || mergedLoop < 0 || pushed < 0 {
		t.Fatalf("refreshRuns repo-set construction changed shape: this guard is blind")
	}
	if !(prLoop < mergedLoop && mergedLoop < pushed) {
		t.Errorf("repo set order changed: open PRs, then merges, then push events as the last resort")
	}
	if !strings.Contains(body, "if repos.isEmpty {") {
		t.Errorf("pushed repos are no longer gated on \"both open PRs and merges are empty\"")
	}
	if !strings.Contains(body, "repos = Array(repos.prefix(8))") {
		t.Errorf("refreshRuns lost the 8-repo cap (AGENTS.md: keep the 8-repo cap)")
	}

	// Mine/Everyone: Everyone drops the actor= query filter only.
	if !strings.Contains(body, "let actorFilter = allActors ? nil : login") {
		t.Errorf("actorFilter no longer drops only the actor= filter when Everyone is selected")
	}
	if !strings.Contains(body, "GH.fetchRuns(repo: repo, actor: actorFilter)") {
		t.Errorf("fetchRuns is no longer called with actorFilter")
	}

	// Human-trigger event filter must survive the Everyone toggle.
	ev := mustCapture(t, "userEvents", gh,
		regexp.MustCompile(`(?s)let userEvents: Set<String> = \[(.*?)\]`))
	events := regexp.MustCompile(`"([a-z_]+)"`).FindAllStringSubmatch(ev, -1)
	got := map[string]bool{}
	for _, e := range events {
		got[e[1]] = true
	}
	want := []string{"push", "merge_group", "pull_request", "pull_request_target", "workflow_dispatch"}
	for _, w := range want {
		if !got[w] {
			t.Errorf("userEvents is missing human-trigger event %q (AGENTS.md: Everyone must not drop the human-trigger filter)", w)
		}
	}
	for _, noisy := range []string{"schedule", "workflow_call", "repository_dispatch"} {
		if got[noisy] {
			t.Errorf("userEvents now includes %q, which reopens the column to cron/bot noise", noisy)
		}
	}
	if !strings.Contains(body, ".filter { userEvents.contains($0.event) }") {
		t.Errorf("refreshRuns no longer filters runs by the human-trigger event set")
	}
	if !strings.Contains(body, `let cutoff = Date().addingTimeInterval(-1800)`) {
		t.Errorf("completed-run 30 min cutoff changed (AGENTS.md: finished within the last 30 minutes)")
	}
	if !strings.Contains(body, ".filter { $0.isRunning || ($0.updatedAt ?? .distantPast) > cutoff }") {
		t.Errorf("running runs are no longer kept regardless of age")
	}
	if !strings.Contains(body, "r.isMine = r.actor == nil || r.actor == login") {
		t.Errorf("isMine no longer treats a missing actor as yours")
	}

	// Publish before enrichment, and only enrich in-flight or failed runs, capped.
	publish := strings.Index(body, "publishRuns(kept, generation: generation, allActors: allActors)")
	detail := strings.Index(body, "let detailIdx = kept.indices")
	if publish < 0 || detail < 0 {
		t.Fatalf("refreshRuns publish/enrich split changed shape: this guard is blind")
	}
	if publish > detail {
		t.Errorf("run list is no longer published before step lookups (AGENTS.md: never wait on step lookups)")
	}
	if !strings.Contains(body, `.filter { kept[$0].isRunning || (kept[$0].conclusion == "failure" && kept[$0].currentStep == nil) }`) {
		t.Errorf("step lookups are no longer limited to running or failed runs")
	}
	if !strings.Contains(body, ".prefix(10)") {
		t.Errorf("step lookups lost their per-refresh cap (AGENTS.md: keep the per-refresh cap)")
	}
	// A failed repo fetch keeps that repo's previous runs.
	if !strings.Contains(body, "if sameMode { all.append(contentsOf: runs.filter { failed.contains($0.repo) }) }") {
		t.Errorf("a failed repo fetch no longer keeps that repo's previous runs")
	}
}

func TestRunStackBucketingContract(t *testing.T) {
	models := readRepoRootFile(t, "Sources/Models.swift")
	hud := readRepoRootFile(t, "Sources/HUDView.swift")

	// Workflow identity is the YAML file when reported, else the name — never
	// the run-name, which can vary per run.
	if !strings.Contains(models, "var workflowKey: String { workflowFile ?? name }") {
		t.Errorf("workflowKey no longer prefers the YAML file over the run name")
	}

	stacks := normalizeSwift(swiftFuncBody(t, models, "static func stacks(from runs: [WorkflowRun]"))

	// Same repo + workflow file + state only; failures never merge with running.
	if !strings.Contains(stacks, `let state = r.isRunning ? "running" : (r.conclusion ?? "done")`) {
		t.Errorf("stack state bucket changed: running and each conclusion must stay separate")
	}
	if !strings.Contains(stacks, `buckets["\(r.repo)|\(r.workflowKey)|\(state)", default: []].append(r)`) {
		t.Errorf("stack bucket key is no longer repo + workflowKey + state")
	}
	// Stack identity is the bucket, not the lead run.
	if !strings.Contains(models, "let key: String") || !strings.Contains(models, "var id: String { key }") {
		t.Errorf("RunStack identity is no longer the bucket key")
	}
	// Every sort must end on the unique bucket key.
	if !strings.HasSuffix(strings.TrimRight(stacks, " }"), "return a.key < b.key") {
		t.Errorf("RunStack.stacks no longer ends every sort on the unique bucket key (rows will shuffle between polls)")
	}
	for _, c := range []string{"case .status:", "case .newest, .oldest:", "case .name:"} {
		if !strings.Contains(stacks, c) {
			t.Errorf("RunStack.stacks no longer handles %s", strings.TrimSuffix(c, ":"))
		}
	}

	// Search filters runs BEFORE stacking.
	if !strings.Contains(hud, "RunStack.stacks(from: store.runs.filter { RunStack.matches($0, query: trimmedQuery) }, sort: sort)") {
		t.Errorf("the Actions column no longer filters with RunStack.matches before stacking")
	}
	if !strings.Contains(models, "static func matches(_ r: WorkflowRun, query: String) -> Bool") {
		t.Errorf("RunStack.matches is gone from Models.swift")
	}
}
