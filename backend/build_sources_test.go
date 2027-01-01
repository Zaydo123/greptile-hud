package main

// Lockstep coverage for the macOS app's compile inputs. build.sh hand-lists
// the root Sources/*.swift files in a SOURCES array (only Sources/Hatch is
// globbed). That list is a seam, not a compile check: a new root-level Swift
// file that nobody references yet (an extension, a helper, a view) compiles
// fine on its own, `./build.sh` exits 0, codesign is happy and the release
// publishes — the shipped app just silently lacks whatever that file added.
// Conversely a file deleted from Sources/ but left in the array breaks the
// build only after the push. Neither is visible until a Mac runs the app.
//
// The same shape covers the bundle's entry point: Info.plist's
// CFBundleExecutable names the binary macOS launches inside Contents/MacOS/,
// and only build.sh's BIN path says which file actually lands there. CI never
// launches the app, so a rename on one side ships an icon that opens nothing.
//
// Everything is read from the real files as text; a pattern that matches
// nothing t.Fatals so the guard cannot go quietly blind.

import (
	"os"
	"regexp"
	"sort"
	"strings"
	"testing"
)

// buildSourcesBlockRe captures the body of build.sh's `SOURCES=( ... )` array.
var buildSourcesBlockRe = regexp.MustCompile(`(?s)SOURCES=\(\n(.*?)\n\)\n`)

// buildSourceEntryRe matches one array entry, e.g. `"$ROOT/Sources/Theme.swift"`.
var buildSourceEntryRe = regexp.MustCompile(`"\$ROOT/Sources/([A-Za-z0-9_./-]+\.swift)"`)

// buildHatchGlobRe matches the single find that appends the Hatch tree.
var buildHatchGlobRe = regexp.MustCompile(`find "\$ROOT/Sources/Hatch" -name '\*\.swift'`)

// buildBinRe captures the executable path build.sh produces inside the bundle.
var buildBinRe = regexp.MustCompile(`(?m)^BIN="\$APP/Contents/MacOS/([A-Za-z0-9_.-]+)"`)

var plistExecutableRe = regexp.MustCompile(`<key>CFBundleExecutable</key>\s*<string>([^<]+)</string>`)

func TestBuildScriptCompilesEveryRootSwiftSource(t *testing.T) {
	build := readRepoRootFile(t, "build.sh")

	block := mustCapture(t, "build.sh SOURCES array", build, buildSourcesBlockRe)
	if !strings.Contains(block, `"${SOURCES[@]}"`) && !strings.Contains(build, `"${SOURCES[@]}"`) {
		t.Fatal("build.sh no longer passes \"${SOURCES[@]}\" to swiftc — the array below would be dead and this guard blind")
	}
	if !buildHatchGlobRe.MatchString(build) {
		t.Fatalf("build.sh no longer globs Sources/Hatch with %q; Hatch files would stop compiling", buildHatchGlobRe.String())
	}

	listed := map[string]int{}
	var order []string
	for _, m := range buildSourceEntryRe.FindAllStringSubmatch(block, -1) {
		name := m[1]
		if listed[name] == 0 {
			order = append(order, name)
		}
		listed[name]++
	}
	if len(listed) == 0 {
		t.Fatalf("build.sh SOURCES array has no \"$ROOT/Sources/*.swift\" entries; pattern %s matched nothing", buildSourceEntryRe.String())
	}

	for name, n := range listed {
		if n > 1 {
			t.Errorf("build.sh lists Sources/%s %d times; swiftc would see duplicate definitions", name, n)
		}
	}

	// Every root-level Swift file must be compiled, and every entry must exist.
	entries, err := os.ReadDir("../Sources")
	if err != nil {
		t.Fatalf("read ../Sources: %v", err)
	}
	actual := map[string]bool{}
	for _, e := range entries {
		if !e.IsDir() && strings.HasSuffix(e.Name(), ".swift") {
			actual[e.Name()] = true
		}
	}
	if len(actual) == 0 {
		t.Fatal("../Sources has no top-level .swift files — wrong directory, this guard would be blind")
	}

	var missing, stale []string
	for name := range actual {
		if listed[name] == 0 {
			missing = append(missing, name)
		}
	}
	for name := range listed {
		if !actual[name] {
			stale = append(stale, name)
		}
	}
	sort.Strings(missing)
	sort.Strings(stale)
	if len(missing) > 0 {
		t.Errorf("Sources/%v exist but are not in build.sh's SOURCES array; the app would ship without them while CI stays green", missing)
	}
	if len(stale) > 0 {
		t.Errorf("build.sh's SOURCES array lists %v, which no longer exist; the build would break on the next push", stale)
	}
}

func TestBundleExecutableMatchesBuildScriptBinary(t *testing.T) {
	build := readRepoRootFile(t, "build.sh")
	bin := mustCapture(t, "build.sh BIN path", build, buildBinRe)
	if !strings.Contains(build, `-output "$BIN"`) {
		t.Fatal("build.sh no longer lipos the universal binary to \"$BIN\"; Contents/MacOS/ would be empty")
	}

	plist := readRepoRootFile(t, "Info.plist")
	exe := mustCapture(t, "Info.plist CFBundleExecutable", plist, plistExecutableRe)
	if exe != bin {
		t.Errorf("Info.plist CFBundleExecutable = %q but build.sh writes Contents/MacOS/%s; macOS would launch a missing binary", exe, bin)
	}
}
