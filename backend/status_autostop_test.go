package main

// Source-contract guard for StatusStore.applyAutoStop in Sources/Models.swift.
//
// `maxDuration` (8h) is what the docs promise: "Any activity auto-stops after 8
// hours". But the guard only runs when the app gets a chance to run it — a Mac
// asleep overnight, or a relaunch days later, notices long after the 8 hours
// are up. Stamping `endedAt = now` there credits the entire gap to the activity
// and produces a session longer than the server's `statusHistoryMaxDuration`
// (7 days), which `validateHistorySession` rejects: the upload returns 400 and
// `syncStatusHistory` retries that pending chunk on every sync forever.
//
// The stop must be recorded at startedAt + maxDuration (clamped to now, so a
// prompt auto-stop still ends at the real moment). The server cap must stay
// comfortably above the client's maxDuration so an auto-stopped session is
// always uploadable. Read the numbers out of the Swift source; match nothing
// and the guard t.Fatal's instead of going blind.
//
// Stdlib only — no new dependency.

import (
	"regexp"
	"strconv"
	"strings"
	"testing"
	"time"
)

// swiftMaxDurationRe captures the hour factor from
// `static let maxDuration: TimeInterval = 8 * 60 * 60`.
var swiftMaxDurationRe = regexp.MustCompile(`static let maxDuration: TimeInterval = ([0-9]+) \* 60 \* 60`)

// swiftAutoStopAssignRe requires the clamp to use the same maxDuration
// constant rather than an inlined second copy of 8h.
var swiftAutoStopAssignRe = regexp.MustCompile(`endedAt = min\(now, session\.startedAt\.addingTimeInterval\(Self\.maxDuration\)\)`)

func TestAutoStopClampsEndedAtToMaxDuration(t *testing.T) {
	models := readRepoRootFile(t, "Sources/Models.swift")

	hoursExpr := mustCapture(t, "StatusStore.maxDuration", models, swiftMaxDurationRe)
	hours, err := strconv.Atoi(hoursExpr)
	if err != nil || hours == 0 {
		t.Fatalf("cannot parse StatusStore.maxDuration hour factor %q", hoursExpr)
	}
	maxDuration := time.Duration(hours) * time.Hour

	// The upload cap is the server's 7-day validation window. An auto-stopped
	// session is at most maxDuration long, so it must fit inside that window.
	if maxDuration >= statusHistoryMaxDuration {
		t.Fatalf("Swift maxDuration %v is not below the server's statusHistoryMaxDuration %v; an auto-stopped session would be rejected on upload",
			maxDuration, statusHistoryMaxDuration)
	}

	start := strings.Index(models, "func applyAutoStop(")
	if start < 0 {
		t.Fatal("applyAutoStop is gone from Sources/Models.swift")
	}
	end := strings.Index(models[start:], "\n    }")
	if end < 0 {
		t.Fatal("could not find the end of applyAutoStop in Sources/Models.swift")
	}
	body := models[start : start+end]

	if strings.Contains(body, "endedAt = now") {
		t.Fatal("applyAutoStop stamps endedAt = now; a forgotten or asleep session would credit the whole gap and exceed the server's history cap")
	}
	if !swiftAutoStopAssignRe.MatchString(body) {
		t.Fatalf("applyAutoStop does not clamp endedAt to startedAt + Self.maxDuration (want match for %q)", swiftAutoStopAssignRe.String())
	}
}
