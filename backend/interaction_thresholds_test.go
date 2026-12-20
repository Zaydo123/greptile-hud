package main

// Doc-drift guard for the two interaction thresholds README.md quotes: the
// hold-to-latch delay and the stale-PR window.
//
// Both are user-visible numbers ("hold for 1.2 seconds", "no activity in 14
// days") that live as Swift constants in Sources/HUDView.swift. readme_cadence_test.go
// pins the refresh timers and docs_limits_test.go pins the backend caps, but
// nothing compared these constants to the prose, and nothing stopped the
// timer/ring/staleness checks from inlining their own copy of the number
// instead of reading the constant. Read the values out of the source, build the
// README sentence from them, and require the code paths to reference the
// constant — change a threshold without its sentence and this fails, reword a
// sentence against the code and it fails too.
//
// Stdlib only — no new dependency.

import (
	"fmt"
	"regexp"
	"strconv"
	"strings"
	"testing"
)

func TestReadmeQuotesTheRealInteractionThresholds(t *testing.T) {
	hud := readRepoRootFile(t, "Sources/HUDView.swift")
	mainSwift := readRepoRootFile(t, "Sources/main.swift")
	doc := flattenDoc(readRepoRootFile(t, "README.md"))

	latch := mustCapture(t, "HUDState.latchDelay", hud,
		regexp.MustCompile(`static let latchDelay: TimeInterval = ([0-9.]+)`))
	if strings.Contains(latch, ".") {
		latch = strings.TrimRight(strings.TrimRight(latch, "0"), ".")
	}
	staleDaysExpr := mustCapture(t, "staleThreshold", hud,
		regexp.MustCompile(`static let staleThreshold: TimeInterval = ([0-9]+) \* 86400`))
	staleDays, err := strconv.Atoi(staleDaysExpr)
	if err != nil {
		t.Fatalf("cannot parse staleThreshold day factor %q: %v", staleDaysExpr, err)
	}
	if staleDays == 0 {
		t.Fatalf("staleThreshold day factor parsed as 0 from %q", staleDaysExpr)
	}

	// The prose must quote the constants, not a second copy of the digits.
	for _, tc := range []struct {
		what string
		want string
	}{
		{
			"README latch paragraph",
			fmt.Sprintf("hold for %s seconds and the HUD latches open", latch),
		},
		{
			"README latch tuning bullet",
			fmt.Sprintf("`HUDState.latchDelay` (%ss) in `Sources/HUDView.swift`", latch),
		},
		{
			"README stale section",
			fmt.Sprintf("no activity in %d days", staleDays),
		},
	} {
		if !strings.Contains(doc, tc.want) {
			t.Errorf("%s is missing %q — README and the constant in Sources/HUDView.swift disagree", tc.what, tc.want)
		}
	}

	// The code paths must read the constants rather than inlining a literal.
	// An inlined copy would keep the prose and the constant in sync while the
	// running app quietly used a different value.
	paths := map[string]struct {
		text string
		re   *regexp.Regexp
	}{
		"latch timer uses HUDState.latchDelay": {
			mainSwift,
			regexp.MustCompile(`latchTimer\s*=\s*Timer\.scheduledTimer\(withTimeInterval:\s*HUDState\.latchDelay,\s*repeats:\s*false\)`),
		},
		"latch ring fills over HUDState.latchDelay": {
			hud,
			regexp.MustCompile(`timeIntervalSince\(start\)\s*/\s*HUDState\.latchDelay`),
		},
		"isStale compares against staleThreshold": {
			hud,
			regexp.MustCompile(`timeIntervalSince\(last\)\s*>\s*Self\.staleThreshold`),
		},
	}
	for name, check := range paths {
		if !check.re.MatchString(check.text) {
			t.Errorf("%s contract missing: the app inlined its own copy of the threshold instead of reading the constant", name)
		}
	}
}
