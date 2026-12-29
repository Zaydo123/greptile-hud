package main

// Doc-drift guard for the updater cadence README.md promises.
//
// README tells users the app "checks GitHub Releases shortly after launch and
// every six hours", and that **Later** keeps background checks quiet "for a
// day". Those numbers live in Sources/main.swift's updateCheckTimer, the
// two-second launch Task.sleep before the first check, and
// Updater.snoozeInterval. readme_cadence_test.go pins the PR/crew refresh
// timers, but nothing compared the updater's schedule to the prose, so
// changing the timer (or the snooze window) could silently make the README
// lie about how often the app talks to GitHub and how long Later lasts.
//
// Stdlib only — no new dependency.

import (
	"fmt"
	"regexp"
	"strconv"
	"strings"
	"testing"
)

// updaterHourWords renders the small hour counts this guard accepts, so the
// README phrase is built from the real constant instead of repeating digits.
var updaterHourWords = map[int]string{
	1:  "one",
	2:  "two",
	3:  "three",
	4:  "four",
	6:  "six",
	8:  "eight",
	12: "twelve",
	24: "twenty-four",
}

func TestReadmeQuotesTheRealUpdaterCadence(t *testing.T) {
	mainSwift := readRepoRootFile(t, "Sources/main.swift")
	updaterSwift := readRepoRootFile(t, "Sources/Updater.swift")
	doc := flattenDoc(readRepoRootFile(t, "README.md"))

	// The periodic background check: the timer interval must match the README
	// sentence, and the timer body must actually run a quiet check.
	periodHours := timerIntervalExpr(t, "updateCheckTimer", mainSwift, "updateCheckTimer") / 3600
	word, ok := updaterHourWords[periodHours]
	if !ok {
		t.Fatalf("updateCheckTimer runs every %d hours; add its word to updaterHourWords or update README", periodHours)
	}
	want := fmt.Sprintf("checks GitHub Releases shortly after launch and every %s hours", word)
	if !strings.Contains(doc, want) {
		t.Errorf("README is missing the updater cadence phrase %q", want)
	}
	mustCapture(t, "updateCheckTimer body",
		mainSwift,
		regexp.MustCompile(`updateCheckTimer\s*=\s*Timer\.scheduledTimer\([^\n]*\n?[^\n]*(checkForUpdates\(userInitiated:\s*false\))`))

	// The launch check: README promises it is "shortly after launch", so a
	// delay over ten seconds contradicts that word.
	delayRaw := mustCapture(t, "updater launch delay",
		mainSwift,
		regexp.MustCompile(`try\?\s+await\s+Task\.sleep\(nanoseconds:\s*([0-9_]+)\)`))
	delayNs, err := strconv.ParseInt(strings.ReplaceAll(delayRaw, "_", ""), 10, 64)
	if err != nil {
		t.Fatalf("cannot parse updater launch delay %q: %v", delayRaw, err)
	}
	if secs := delayNs / int64(1e9); secs > 10 {
		t.Errorf("updater launch delay is %ds; README still says the first check is shortly after launch", secs)
	}

	// Later's snooze window: README says "for a day".
	snoozeRaw := mustCapture(t, "snoozeInterval",
		updaterSwift,
		regexp.MustCompile(`snoozeInterval:\s*TimeInterval\s*=\s*([0-9]+)\s*\*\s*3600`))
	snoozeHours, err := strconv.Atoi(snoozeRaw)
	if err != nil {
		t.Fatalf("cannot parse snoozeInterval hours %q: %v", snoozeRaw, err)
	}
	if snoozeHours != 24 {
		t.Errorf("snoozeInterval is %dh; README says Later skips for a day", snoozeHours)
	}
	// The prose that states it — anchored so the test fails if that sentence
	// disappears instead of silently passing on another mention of "a day".
	phrase := fmt.Sprintf("**Later** keeps background checks from asking again for %s", map[int]string{24: "a day"}[snoozeHours])
	if !strings.Contains(doc, phrase) {
		t.Errorf("README is missing the Later snooze phrase %q", phrase)
	}
}
