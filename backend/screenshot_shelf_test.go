package main

import (
	"os"
	"regexp"
	"strings"
	"testing"
)

// The Screenshot Shelf lives entirely in Swift and has no Linux test harness,
// so pin the AGENTS.md invariants that keep it opt-in, local-only, and polite
// to the user's own macOS thumbnail and clipboard.
func TestScreenshotShelfIsOffByDefault(t *testing.T) {
	src := readScreenshotShelfSource(t)
	mustMatch(t, src, "shipped-unset key", `static let enabledKey = "shots\.enabled"`)
	// A bare bool(forKey:) read: the default is false unless the user opted in.
	mustMatch(t, src, "isEnabled reads the bare default", `var isEnabled: Bool \{ UserDefaults\.standard\.bool\(forKey: Self\.enabledKey\) \}`)
	// start() runs at launch; it must be a no-op until the toggle has been set,
	// or the watcher opens the screenshot folder and triggers Desktop access.
	mustMatch(t, src, "start gated on isEnabled", `func start\(\) \{\s*guard isEnabled else \{ return \}\s*watcher\.start\(\)`)
}

func TestScreenshotShelfReadsOwnExtendedAttributes(t *testing.T) {
	src := readScreenshotShelfSource(t)
	mustMatch(t, src, "metadata prefix", `let name = "com\.apple\.metadata:" \+ key`)
	mustMatch(t, src, "bounded xattr length", `let len = getxattr\(path, name, nil, 0, 0, 0\)`)
	mustMatch(t, src, "bounded xattr read", `let got = data\.withUnsafeMutableBytes \{ getxattr\(path, name, \$0\.baseAddress, len, 0, 0\) \}`)
	mustMatch(t, src, "screen-capture flag attribute", `metadata\(url, "kMDItemIsScreenCapture"\)`)
	mustMatch(t, src, "global rect attribute", `metadata\(url, "kMDItemScreenCaptureGlobalRect"\)`)
	// Direct xattrs, never Spotlight — the shelf must work with indexing off.
	for _, banned := range []string{"NSMetadataQuery", "MDQuery", "MDItemCreate"} {
		if strings.Contains(src, banned) {
			t.Errorf("screenshot shelf must read xattrs directly, found %s", banned)
		}
	}
}

func TestScreenshotShelfOnlyTouchesShowThumbnail(t *testing.T) {
	src := readScreenshotShelfSource(t)
	mustMatch(t, src, "screencapture domain", `private static let domain = "com\.apple\.screencapture" as CFString`)
	mustMatch(t, src, "only the thumbnail key", `private static let thumbnailKey = "show-thumbnail" as CFString`)
	// One writer only: via the remembered key. Any other CFPreferencesSetAppValue
	// would mean the shelf is mutating a user setting it never restores.
	sets := regexp.MustCompile(`CFPreferencesSetAppValue\(`).FindAllStringIndex(src, -1)
	if len(sets) != 1 {
		t.Fatalf("expected exactly one CFPreferencesSetAppValue (thumbnail only), found %d", len(sets))
	}
	mustMatch(t, src, "writer uses the thumbnail key", `CFPreferencesSetAppValue\(thumbnailKey, value\.map \{ \$0 as CFBoolean \}, domain\)`)

	// Off must restore exactly what was there: unset stays unset, on stays on.
	mustMatch(t, src, "remembers unset vs on", `UserDefaults\.standard\.set\(current == nil \? "unset" : "on", forKey: Self\.systemThumbnailKey\)`)
	mustMatch(t, src, "does not clobber an already-off setting", `guard current != false else \{ return \}`)
	mustMatch(t, src, "restores set value or clears", `ScreenCapturePrefs\.setThumbnail\(was == "on" \? true : nil\)`)
	mustMatch(t, src, "forgets the remembered value after restore", `UserDefaults\.standard\.removeObject\(forKey: Self\.systemThumbnailKey\)`)
	// Turning the shelf on quietens the system thumbnail; turning it off restores.
	mustMatch(t, src, "enable path", `quietSystemThumbnail\(\)\s*start\(\)`)
	mustMatch(t, src, "disable path", `watcher\.stop\(\)[\s\S]*?restoreSystemThumbnail\(\)`)
}

func TestScreenshotShelfHotKeyOnlyWhileBatchExists(t *testing.T) {
	src := readScreenshotShelfSource(t)
	mustMatch(t, src, "disables the float subject to the setting", `func setEnabled\(_ on: Bool\) \{\s*guard on != isEnabled else \{ return \}`)
	mustMatch(t, src, "⌘⇧V binding", `GlobalHotKey\(keyCode: UInt32\(kVK_ANSI_V\), modifiers: UInt32\(cmdKey \| shiftKey\)\)`)
	mustMatch(t, src, "registers only with 2+ cards", `if cards\.count >= 2 \{ pasteAllKey\.register\(\) \} else \{ pasteAllKey\.unregister\(\) \}`)
	mustMatch(t, src, "pasteAll refuses a lone card", `guard batch\.count >= 2 else \{ return \}`)
	mustMatch(t, src, "waits for shift release", `Self\.afterShiftReleased \{`)
	mustMatch(t, src, "restores newest only if clipboard untouched", `NSPasteboard\.general\.changeCount == written`)
	// Never bind a plain ⌘V: apps keep "Paste and Match Style".
	if regexp.MustCompile(`modifiers: UInt32\(cmdKey\)`).MatchString(src) {
		t.Error("screenshot shelf must not intercept plain ⌘V")
	}
}

func TestScreenshotShelfIsLocalAndCopyOnly(t *testing.T) {
	src := readScreenshotShelfSource(t)
	for _, banned := range []string{"URLSession", "URLRequest"} {
		if strings.Contains(src, banned) {
			t.Errorf("screenshot shelf must stay local, found %s", banned)
		}
	}
	mustMatch(t, src, "drags offer .copy only", `sourceOperationMaskFor context: NSDraggingContext\) -> NSDragOperation \{\s*\.copy`)
	// The only destructive path is the explicit Trash button, which recycles.
	mustMatch(t, src, "trash recycles rather than removes", `NSWorkspace\.shared\.recycle\(\[card\.url\]\)`)
	if strings.Contains(src, "FileManager.default.removeItem") {
		t.Error("screenshot shelf must never delete a screenshot file")
	}
}

func readScreenshotShelfSource(t *testing.T) string {
	t.Helper()
	data, err := os.ReadFile("../Sources/Screenshots.swift")
	if err != nil {
		t.Fatal(err)
	}
	return string(data)
}

func mustMatch(t *testing.T, src, name, pattern string) {
	t.Helper()
	if !regexp.MustCompile(pattern).MatchString(src) {
		t.Errorf("%s: contract missing", name)
	}
}
