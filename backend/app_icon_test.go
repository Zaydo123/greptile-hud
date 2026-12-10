package main

// Lockstep coverage for the macOS app icon. The icon's name is declared in
// four places that nothing else compares: Info.plist's CFBundleIconFile (what
// AppKit looks up inside the bundle), the committed resources file build.sh
// copies into Contents/Resources (what actually ends up in the shipped app),
// scripts/make-icon.sh's output path (what a maintainer regenerates), and the
// README/AGENTS instructions (what the docs promise).
//
// Drift here is invisible to CI: `./build.sh` copies whatever it finds,
// codesign does not care whether the bundle has an icon, and the release
// publishes fine — the app just ships as a generic binary in the Dock, the
// DMG window, and every Finder listing. A rename on one side or a dropped
// copy block is a silent regression, not a build failure, which is exactly
// the kind of seam these contract tests exist for.
//
// The .icns is also checked as a real file (magic header, non-trivial size)
// rather than by presence alone: a placeholder or truncated commit would pass
// every textual check while leaving macOS with nothing to draw.
//
// Everything is read out of the real files as text, and a pattern that matches
// nothing t.Fatal's so the guard cannot go quietly blind.

import (
	"os"
	"regexp"
	"strings"
	"testing"
)

var plistIconFileRe = regexp.MustCompile(`<key>CFBundleIconFile</key>\s*<string>([^<]+)</string>`)

// buildIconCopyRe matches the `cp "$ROOT/Resources/X" "$APP/Contents/Resources/Y"`
// line that puts the committed .icns into the bundle.
var buildIconCopyRe = regexp.MustCompile(`cp\s+"\$ROOT/Resources/([A-Za-z0-9_.-]+)"\s+"\$APP/Contents/Resources/([A-Za-z0-9_.-]+)"`)

var makeIconOutRe = regexp.MustCompile(`ICNS="\$ROOT/Resources/([A-Za-z0-9_.-]+)"`)

var makeIconSrcRe = regexp.MustCompile(`SRC="\$ROOT/Resources/([A-Za-z0-9_.-]+)"`)

func TestAppIconNameMatchesPlistBundleAndScripts(t *testing.T) {
	// CFBundleIconFile carries no extension: AppKit appends `.icns` itself.
	plist := readRepoRootFile(t, "Info.plist")
	iconName := mustCapture(t, "Info.plist CFBundleIconFile", plist, plistIconFileRe)
	if strings.HasSuffix(iconName, ".icns") {
		t.Fatalf("CFBundleIconFile = %q; AppKit appends the extension itself, so the real file it looks for is %q.icns", iconName, iconName)
	}

	icns := iconName + ".icns"

	// build.sh must copy exactly that resource into the bundle under exactly
	// that file name — the two sides of the cp are the contract.
	build := readRepoRootFile(t, "build.sh")
	src, dst := "", ""
	allCopy := buildIconCopyRe.FindAllStringSubmatch(build, -1)
	if len(allCopy) == 0 {
		t.Fatalf("build.sh has no `cp \"$ROOT/Resources/...\" \"$APP/Contents/Resources/...\"` line; pattern %s matched nothing and this guard is blind", buildIconCopyRe.String())
	}
	if len(allCopy) > 1 {
		t.Fatalf("build.sh copies %d resource files into Contents/Resources; want exactly 1 (the icon)", len(allCopy))
	}
	src, dst = allCopy[0][1], allCopy[0][2]
	if src != icns {
		t.Errorf("build.sh copies Resources/%s but Info.plist asks AppKit for %s", src, icns)
	}
	if dst != icns {
		t.Errorf("build.sh writes Contents/Resources/%s but Info.plist asks AppKit for %s", dst, icns)
	}

	// make-icon.sh regenerates that same committed asset from the SVG source.
	gen := readRepoRootFile(t, "scripts/make-icon.sh")
	if out := mustCapture(t, "scripts/make-icon.sh ICNS output", gen, makeIconOutRe); out != icns {
		t.Errorf("scripts/make-icon.sh writes Resources/%s but the bundle uses %s", out, icns)
	}
	svg := mustCapture(t, "scripts/make-icon.sh SRC input", gen, makeIconSrcRe)
	if svg != "icon.svg" {
		t.Errorf("scripts/make-icon.sh renders from Resources/%s, want icon.svg (the editable source AGENTS.md names)", svg)
	}
	if !strings.Contains(gen, "command -v iconutil") {
		t.Error("scripts/make-icon.sh no longer checks for iconutil; on a Mac without it the script would fail mid-iconset instead of up front")
	}

	// The docs that tell maintainers how to regenerate the icon must keep
	// naming the script, and the README must keep naming the committed file.
	if !strings.Contains(readRepoRootFile(t, "AGENTS.md"), "scripts/make-icon.sh") {
		t.Error("AGENTS.md no longer names scripts/make-icon.sh as the icon regeneration path")
	}
	readme := readRepoRootFile(t, "README.md")
	if !strings.Contains(readme, "Resources/"+icns) || !strings.Contains(readme, "scripts/make-icon.sh") {
		t.Errorf("README.md no longer documents Resources/%s and scripts/make-icon.sh together", icns)
	}

	// presence is not enough: the committed file must be a real ICNS whose
	// header is the four-byte `icns` magic, otherwise macOS has nothing to draw.
	data, err := os.ReadFile("../Resources/" + icns)
	if err != nil {
		t.Fatalf("read ../Resources/%s: %v", icns, err)
	}
	if len(data) < 1024 {
		t.Fatalf("Resources/%s is %d bytes; an ICNS with a full icon set is far larger, so this looks truncated or a placeholder", icns, len(data))
	}
	if string(data[:4]) != "icns" {
		t.Fatalf("Resources/%s starts with %q, want the ICNS magic \"icns\"; the bundle icon would not decode", icns, string(data[:4]))
	}
}
