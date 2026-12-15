package main

// Doc-drift guard for the numbers backend/README.md promises.
//
// README.md is the only place a client author learns the caps they have to
// respect: 600 seconds per usage item, 64 items per request, 120-byte banners,
// a 300 KB avatar, and the connection timeouts a slow client can hit. Those
// numbers live in constants spread across usage.go, banners.go, avatar.go,
// status_history.go and main.go, and no build step compares the prose to the
// code. docs_routes_test.go already pins the route table; this pins the limits
// quoted inside it, in the same read-the-source-as-text style as the
// *_sql_test.go files. Change a constant without its sentence and the test
// fails; reword a sentence without checking the code and it fails too, which
// is the point — either direction leaves a client implementing the wrong cap.

import (
	"fmt"
	"strings"
	"testing"
	"time"
)

// flattenDoc collapses every run of whitespace to one space so a phrase that
// wraps across two README lines still matches. The prose is hand-wrapped, and
// a wrapped sentence must not look like drift.
func flattenDoc(s string) string {
	return strings.Join(strings.Fields(s), " ")
}

// fmtSeconds renders a duration the way README writes it: "120s".
func fmtSeconds(d time.Duration) string {
	return fmt.Sprintf("%.0fs", d.Seconds())
}

// TestReadmeStatesTheRealLimits compares each documented cap to the constant
// behind it. Every phrase is built from the constant, so the literal digits
// never appear twice and a stale README cannot accidentally match.
func TestReadmeStatesTheRealLimits(t *testing.T) {
	doc := flattenDoc(readRepoFile(t, "README.md"))

	for _, tc := range []struct {
		what string
		want string
	}{
		{
			"usage item clamp",
			fmt.Sprintf("Each item is clamped to 0–%d seconds", usageItemSecondsMax),
		},
		{
			"usage request item cap",
			fmt.Sprintf("more than %d items", usageMaxItems),
		},
		{
			"usage request total cap",
			fmt.Sprintf("a total above %d seconds", usageRequestSecondsMax),
		},
		{
			"crew usage top-N",
			fmt.Sprintf("lists the top %d items", usageCrewTopItems),
		},
		{
			"history upload session cap",
			fmt.Sprintf("(1–%d sessions)", statusHistoryMaxSessions),
		},
		{
			"history limit range",
			fmt.Sprintf("(1–%d, default %d)", statusHistoryMaxLimit, statusHistoryDefaultLimit),
		},
		{
			"banner message limit",
			fmt.Sprintf("(≤ %d characters)", bannerMessageLimit),
		},
		{
			"banner emoji bytes",
			fmt.Sprintf("(≤ %d bytes)", bannerEmojiByteMax),
		},
		{
			"banner hours",
			fmt.Sprintf("defaults to %d and is clamped to 1–%d", bannerDefaultHours, bannerMaxHours),
		},
		{
			"banner live cap",
			fmt.Sprintf("at most %d live banners", bannerActivePerAuthor),
		},
		{
			"avatar decoded size",
			fmt.Sprintf("at most %d KB", avatarMaxBytes/1024),
		},
		{
			"avatar side range",
			fmt.Sprintf("and %d–%d px", avatarMinSide, avatarMaxSide),
		},
		{
			"connection timeouts",
			fmt.Sprintf("%s to send headers, %s per request and response, %s keep-alive idle",
				fmtSeconds(httpReadHeaderTimeout), fmtSeconds(httpWriteTimeout), fmtSeconds(httpIdleTimeout)),
		},
	} {
		if !strings.Contains(doc, tc.want) {
			t.Errorf("README.md's %s sentence no longer says %q; the constant behind it likely changed (or the prose did) — update both",
				tc.what, tc.want)
		}
	}
}

// TestReadmeTimeoutProseExists keeps the guard from going quiet: if the
// "Notes and caveats" bullet is deleted outright, every phrase above fails at
// once, which is correct but noisy — this pins the section's opening so the
// failure names the missing section instead of thirteen missing numbers.
func TestReadmeTimeoutProseExists(t *testing.T) {
	doc := flattenDoc(readRepoFile(t, "README.md"))
	if !strings.Contains(doc, "The HTTP server bounds every connection phase (") {
		t.Fatal("README.md no longer has the connection-timeout caveat; restore the sentence or drop the timeout phrases from TestReadmeStatesTheRealLimits")
	}
}
