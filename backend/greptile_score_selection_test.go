package main

// Doc-drift guard for how the HUD picks a PR's Greptile score when the bot has
// left more than one review comment. README promises the score comes from the
// Greptile comment edited (updated_at) most recently — Greptile revises its
// review in place — not from whichever was posted last. That promise depends on
// three pieces staying in step: the jq projection asks GitHub for updated_at
// and feeds the `updated` key, the CommentLine decoder keeps the field, and the
// winner comparison reads the edited timestamp inside the isGreptile gate.
// Nothing at build time compares them, and the failure is silent: a renamed jq
// field leaves `updated` nil, the fallback flips every comment back to
// created_at, and the score quietly reverts to the newest-posted comment while
// the app still builds and the README still claims otherwise.
//
// Stdlib only — no new dependency.

import (
	"regexp"
	"strings"
	"testing"
)

func TestGreptileScoreComesFromMostRecentlyEditedComment(t *testing.T) {
	gh := readRepoRootFile(t, "Sources/GitHub.swift")
	doc := flattenDoc(readRepoRootFile(t, "README.md"))

	// README must keep explaining the rule a user sees — without the paragraph
	// nothing tells a reader why the badge can move backwards.
	for _, want := range []string{
		"Latest review, not duplicate reviews",
		"edited (`updated_at`) most recently",
	} {
		if !strings.Contains(doc, want) {
			t.Errorf("README no longer says %q — the score-selection rule is undocumented or reworded", want)
		}
	}

	// The jq projection must ask GitHub for updated_at under the `updated` key
	// the decoder reads; dropping it makes every comment look never-edited and
	// silently falls back to created_at.
	jq := mustCapture(t, "commentsJQ projection", gh,
		regexp.MustCompile(`(?s)commentsJQ = #"""\n(.*?)\n"""#`))
	if !strings.Contains(jq, "updated: .updated_at") {
		t.Error("commentsJQ no longer projects `updated: .updated_at`; edited comments would look unedited")
	}
	if !strings.Contains(jq, "created: .created_at") {
		t.Error("commentsJQ no longer projects `created: .created_at`; the never-edited fallback lost its source")
	}

	// The decoder must keep `updated` optional — an unedited comment carries no
	// updated_at — and fall back to created_at only when it is absent. Read the
	// CommentLine struct itself: another struct in this file also has an
	// `updated` field, so a whole-file match would stay green if this one lost
	// its optionality.
	line := mustCapture(t, "CommentLine struct", gh,
		regexp.MustCompile(`(?s)struct CommentLine: Decodable \{(.*?)\n\}`))
	if !strings.Contains(line, "let updated: String?") {
		t.Error("CommentLine.updated is no longer an optional String; an unedited comment (no updated_at) would fail to decode and the whole enrich would throw")
	}
	if !strings.Contains(line, "let created: String") {
		t.Error("CommentLine.created is missing; the never-edited fallback lost its source")
	}
	mustMatch(t, gh, "edited fallback to created_at", `parseISO\(c\.updated\) \?\? created`)

	// The score winner is chosen by edited time inside the isGreptile gate.
	// Comparing created_at here re-creates the duplicate-review bug.
	mustMatch(t, gh, "score winner by updated_at",
		`isGreptile, let s = c\.score, let n = Int\(s\.n\), let d = Int\(s\.d\),\s*bestEdited == nil \|\| edited > bestEdited!`)
	if regexp.MustCompile(`created > bestEdited`).MatchString(gh) {
		t.Error("GitHub.swift compares created_at against bestEdited; the score would come from the newest-posted comment, not the most recently edited one")
	}

	// The winning comment's edited time is also the "reviewing for" clock base.
	mustMatch(t, gh, "lastReviewAt from bestEdited", `pr\.lastReviewAt = bestEdited`)
}
