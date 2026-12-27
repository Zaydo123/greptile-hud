package main

// Doc-drift guard for the refresh cadence README.md promises.
//
// README tells users how often the Actions column and Crew data refresh, and
// those numbers live in the Timer intervals in Sources/main.swift plus the
// staleness threshold in PRStore.refreshLive. idle_refresh_test.go pins the
// timers themselves; nothing compared them to the prose, so the README drifted
// to "12 seconds" and "60s background" while the app ran 20s live and a
// 5-minute hidden sweep. Read the numbers out of the source and require the
// README sentences to quote the same values — change a timer without its
// sentence and this fails, reword a sentence against the code and it fails too.
//
// Stdlib only — no new dependency.

import (
	"fmt"
	"regexp"
	"strconv"
	"strings"
	"testing"
)

// timerIntervalRe captures the expression passed to a named Timer so the test
// can evaluate `5 * 60` as well as a plain `300` without re-typing the value.
func timerIntervalExpr(t *testing.T, what, mainSwift, name string) int {
	t.Helper()
	re := regexp.MustCompile(name + `\s*=\s*Timer\.scheduledTimer\(withTimeInterval:\s*([0-9]+(?:\s*\*\s*[0-9]+)*)`)
	expr := mustCapture(t, what, mainSwift, re)
	total := 1
	for _, part := range strings.Split(expr, "*") {
		n, err := strconv.Atoi(strings.TrimSpace(part))
		if err != nil {
			t.Fatalf("%s: cannot parse interval expression %q: %v", what, expr, err)
		}
		total *= n
	}
	return total
}

func TestReadmeQuotesTheRealRefreshCadence(t *testing.T) {
	mainSwift := readRepoRootFile(t, "Sources/main.swift")
	githubSwift := readRepoRootFile(t, "Sources/GitHub.swift")
	doc := flattenDoc(readRepoRootFile(t, "README.md"))

	liveSec := timerIntervalExpr(t, "liveTimer", mainSwift, "liveTimer")
	bgMin := timerIntervalExpr(t, "refreshTimer", mainSwift, "refreshTimer") / 60
	crewMin := timerIntervalExpr(t, "vibecodersTimer", mainSwift, "vibecodersTimer") / 60
	staleSec := mustCapture(t, "refreshLive staleness",
		githubSwift,
		regexp.MustCompile(`timeIntervalSince\(lastRefresh!\)\s*>\s*([0-9]+)`))

	for _, tc := range []struct {
		where string
		what  string
		want  string
	}{
		{
			"Actions cadence paragraph",
			"live poll cadence",
			fmt.Sprintf("polls every %d seconds instead of once every %d minutes", liveSec, bgMin),
		},
		{
			"Actions cadence paragraph",
			"PR sweep staleness",
			fmt.Sprintf("only once its data has gone stale (about every %s seconds)", staleSec),
		},
		{
			"Actions cadence paragraph",
			"hidden sweep cadence",
			fmt.Sprintf("hidden sweeps slow back to every %d minutes", bgMin),
		},
		{
			"Crew leaderboard bullet",
			"crew refresh cadence",
			fmt.Sprintf("Data refreshes every %d minutes, and as soon as the HUD opens.", crewMin),
		},
		{
			"Menu-bar Refresh now bullet",
			"menu-bar refresh cadence",
			fmt.Sprintf("(it also auto-refreshes every %d minutes and on every peek)", bgMin),
		},
		{
			"Tuning bullet",
			"refresh interval tuning",
			fmt.Sprintf("%d-minute background timer in `applicationDidFinishLaunching`; %ds while the overlay is open (`startLiveRefresh` → `PRStore.refreshLive`).", bgMin, liveSec),
		},
	} {
		if !strings.Contains(doc, tc.want) {
			t.Errorf("%s: README is missing the %s phrase %q", tc.where, tc.what, tc.want)
		}
	}
}
