package main

// Pin the HUD's canvas contract from AGENTS.md ("UI invariants"). CI compiles
// the Swift app but runs no Swift tests, so these are the only guards that
// notice a regression in the fixed 828x608 canvas, the deliberate width floor,
// or a raw color sneaking back into a view.

import (
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"testing"
)

// hudMetricRe matches a concrete CGFloat default inside HUDMetrics.
var hudMetricRe = regexp.MustCompile(`static let (\w+): CGFloat = (\d+(?:\.\d+)?)`)

// hudMetricsBlock returns the body of `enum HUDMetrics { ... }` in HUDView.swift.
func hudMetricsBlock(t *testing.T) string {
	t.Helper()
	src := readClientSource(t, "../Sources/HUDView.swift")
	start := strings.Index(src, "enum HUDMetrics {")
	if start < 0 {
		t.Fatal("enum HUDMetrics not found in Sources/HUDView.swift: the panel canvas is unguarded if this moved")
	}
	rest := src[start:]
	end := strings.Index(rest, "\n}")
	if end < 0 {
		t.Fatal("could not find the end of enum HUDMetrics: the guard would be blind")
	}
	return rest[:end]
}

// hudMetricValues collects the literal CGFloat defaults. Derived constants
// (`panelWidth = contentWidth + padding * 2`) are intentionally absent: the
// caller asserts their expressions separately so the derivation cannot drift.
func hudMetricValues(t *testing.T) map[string]float64 {
	t.Helper()
	out := map[string]float64{}
	for _, m := range hudMetricRe.FindAllStringSubmatch(hudMetricsBlock(t), -1) {
		v, err := strconv.ParseFloat(m[2], 64)
		if err != nil {
			t.Fatalf("parse %s default %q: %v", m[1], m[2], err)
		}
		out[m[1]] = v
	}
	if len(out) == 0 {
		t.Fatal("no CGFloat metrics found in enum HUDMetrics: the guard would be blind")
	}
	return out
}

func TestHUDCanvasIsTheDocumentedSize(t *testing.T) {
	values := hudMetricValues(t)
	for name, want := range map[string]float64{
		"contentWidth":  780,
		"contentHeight": 560,
		"padding":       24,
	} {
		got, ok := values[name]
		if !ok {
			t.Fatalf("HUDMetrics.%s is missing: the default canvas contract moved", name)
		}
		if got != want {
			t.Errorf("HUDMetrics.%s = %v, want %v; AGENTS.md pins the overlay at 828 x 608 (content + 2*padding) and a content move shifts the whole HUD layout",
				name, got, want)
		}
	}

	// The panel size must stay derived from content + padding, not a second
	// pair of literals that can silently disagree with the content size.
	block := hudMetricsBlock(t)
	for _, expr := range []string{
		`static let panelWidth = contentWidth + padding * 2`,
		`static let panelHeight = contentHeight + padding * 2`,
		`static let minPanelWidth = minContentWidth + padding * 2`,
		`static let minPanelHeight = minContentHeight + padding * 2`,
	} {
		if !strings.Contains(block, expr) {
			t.Errorf("HUDMetrics no longer derives `%s`; the panel and its content would be free to disagree", expr)
		}
	}

	panelW := values["contentWidth"] + values["padding"]*2
	panelH := values["contentHeight"] + values["padding"]*2
	if panelW != 828 || panelH != 608 {
		t.Errorf("derived panel = %v x %v, want 828 x 608", panelW, panelH)
	}
	if !strings.Contains(readClientSource(t, "../AGENTS.md"), "`828 × 608`") {
		t.Error("AGENTS.md no longer documents the `828 × 608` overlay: update the doc together with HUDMetrics, or restore the size")
	}
}

func TestHUDWidthFloorStaysTheDefaultWidth(t *testing.T) {
	block := hudMetricsBlock(t)

	// The floor is deliberately the default width: the header and tab bar clip
	// below it. Lowering it is only valid after that chrome compresses cleanly,
	// so pin the alias rather than a matching literal that could drift later.
	alias := regexp.MustCompile(`(?m)^\s*static let minContentWidth: CGFloat = contentWidth\s*$`)
	if !alias.MatchString(block) {
		t.Error("HUDMetrics.minContentWidth is no longer aliased to contentWidth; AGENTS.md pins the width floor to the default width on purpose — lower it only once the header and tab bar compress cleanly")
	}

	values := hudMetricValues(t)
	minH, ok := values["minContentHeight"]
	if !ok {
		t.Fatal("HUDMetrics.minContentHeight is missing: the height floor vanished from the resize contract")
	}
	// Height may shrink (fewer rows); width may not. A zero/tiny floor would
	// let a drag collapse the panel to an unusable sliver.
	if minH != 360 {
		t.Errorf("HUDMetrics.minContentHeight = %v, want 360", minH)
	}
	if limit := values["contentHeight"]; minH > limit {
		t.Errorf("HUDMetrics.minContentHeight = %v exceeds the default content height %v: the HUD could never start at its documented size", minH, limit)
	}
}

func TestHUDPanelRemainsUserResizableFromMetrics(t *testing.T) {
	main := readClientSource(t, "../Sources/main.swift")

	// The panel is built from HUDMetrics and marked resizable; a fixed frame
	// would break the documented drag/move/resize affordances.
	for _, want := range []string{
		"styleMask: [.borderless, .nonactivatingPanel, .resizable]",
		"width: HUDMetrics.panelWidth",
		"height: HUDMetrics.panelHeight",
		"p.contentMinSize = NSSize(width: HUDMetrics.minPanelWidth, height: HUDMetrics.minPanelHeight)",
		"p.isMovableByWindowBackground = true",
	} {
		if !strings.Contains(main, want) {
			t.Errorf("Sources/main.swift no longer contains %q: the panel lost its resize/move contract from HUDMetrics", want)
		}
	}

	// AGENTS.md forbids sizing the panel from content. `fittingSize` is the
	// API that measurement used; anything that reintroduces it makes the window
	// jump with PR count, stale visibility, or error text.
	for _, file := range swiftAppSources(t) {
		if file == "CrewCharts.swift" {
			continue // a Layout's sizeThatFits is a chart column, not panel sizing
		}
		src := readClientSource(t, "../Sources/"+file)
		if strings.Contains(src, "fittingSize") {
			t.Errorf("Sources/%s reads fittingSize: AGENTS.md forbids sizing the overlay from content", file)
		}
		if strings.Contains(src, "sizeToFit(") {
			t.Errorf("Sources/%s calls sizeToFit: AGENTS.md forbids sizing the overlay from content", file)
		}
	}
}

func TestHUDViewsDrawOnlyFromTheTokyoPalette(t *testing.T) {
	// Sources/Hatch is excluded by swiftAppSources: its panels intentionally
	// keep their own palette. Theme.swift defines the palette itself.
	systemColor := regexp.MustCompile(`Color\.(red|green|blue|orange|yellow|pink|purple|magenta|cyan|teal|mint|indigo|brown|gray|grey|white|black|primary|secondary|accentColor)\b`)

	scanned := 0
	for _, file := range swiftAppSources(t) {
		if file == "Theme.swift" {
			continue
		}
		scanned++
		src := readClientSource(t, "../Sources/"+file)
		for _, line := range strings.Split(src, "\n") {
			if m := systemColor.FindString(line); m != "" {
				t.Errorf("Sources/%s uses raw %s: HUD colors come from Tokyo in Sources/Theme.swift (AGENTS.md UI invariants)", file, m)
			}
		}
	}
	if scanned == 0 {
		t.Fatal("no Swift sources scanned: the palette guard would be blind")
	}
	if !strings.Contains(readClientSource(t, "../Sources/Theme.swift"), "enum Tokyo") {
		t.Fatal("Sources/Theme.swift no longer defines enum Tokyo: the palette guard points at the wrong file")
	}
}

// swiftAppSources lists the HUD's own Swift files at the top of Sources/.
// Subdirectories (Sources/Hatch) are the vendored feature with its own palette
// and sizing, so only the root files are in scope.
func swiftAppSources(t *testing.T) []string {
	t.Helper()
	entries, err := os.ReadDir("../Sources")
	if err != nil {
		t.Fatalf("read ../Sources: %v", err)
	}
	var out []string
	for _, e := range entries {
		if e.IsDir() || filepath.Ext(e.Name()) != ".swift" {
			continue
		}
		out = append(out, e.Name())
	}
	if len(out) == 0 {
		t.Fatal("no Swift files under ../Sources: the guard would be blind")
	}
	return out
}
