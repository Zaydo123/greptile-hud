package main

// Lifecycle guard for the opt-in Hatch feature. AGENTS.md makes four promises
// that a user's privacy and their Dock depend on, and no CI step executes Swift:
//
//  1. Hatch is off by default (`hatch.enabled` absent -> false), and while off
//     the only launch-time work is restoring a Dock a crashed run left hidden.
//  2. Switching it off stops every module that startModules() started.
//  3. `applicationWillTerminate` always gives the macOS Dock back.
//  4. Its storage lives in `~/Library/Application Support/GreptileHUD/Hatch`,
//     separate from a standalone Hatch install, as both the docs and the
//     settings UI claim.
//
// These tests read the real Swift sources as text, like the *_sql_test.go
// files pin SQL, and t.Fatal when a pattern matches nothing so the guard cannot
// go quietly blind.

import (
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
)

func readHatchSource(t *testing.T, rel string) string {
	t.Helper()
	body, err := os.ReadFile(filepath.Join("..", "Sources", "Hatch", rel))
	if err != nil {
		t.Fatalf("reading Sources/Hatch/%s: %v", rel, err)
	}
	return string(body)
}

// swiftFuncBody returns the text between the opening and matching closing
// brace of the function signature containing `signature`, so assertions can be
// scoped to one function instead of the whole file. Braces inside string
// interpolations are rare here; counting them still errs toward "too much
// text", which every caller then narrows with an exact-substring check.
func swiftFuncBody(t *testing.T, src, signature string) string {
	t.Helper()
	i := strings.Index(src, signature)
	if i < 0 {
		t.Fatalf("signature %q not found: this guard is blind", signature)
	}
	open := strings.Index(src[i:], "{")
	if open < 0 {
		t.Fatalf("no opening brace after %q", signature)
	}
	start := i + open
	depth := 0
	for j := start; j < len(src); j++ {
		switch src[j] {
		case '{':
			depth++
		case '}':
			depth--
			if depth == 0 {
				return src[start : j+1]
			}
		}
	}
	t.Fatalf("unbalanced braces in %q", signature)
	return ""
}

func TestHatchDefaultsOffAndLaunchOnlyRestoresDock(t *testing.T) {
	src := readHatchSource(t, "App/HatchFeature.swift")

	if !strings.Contains(src, `private static let enabledKey = "hatch.enabled"`) {
		t.Errorf("HatchFeature no longer reads the `hatch.enabled` key AGENTS.md names")
	}
	// UserDefaults.bool returns false for an absent key; a `?? true`, a
	// `|| true`, a register(defaults:) of true, or a default-on struct would
	// flip that, so the read must be the entire initializer expression.
	initRe := regexp.MustCompile(`(?m)^\s*(?:private\(set\)\s+)?var isEnabled\s*=\s*UserDefaults\.standard\.bool\(forKey:\s*(?:HatchFeature\.)?enabledKey\)\s*$`)
	if !initRe.MatchString(src) {
		t.Errorf("HatchFeature.isEnabled must come straight from UserDefaults.bool(forKey: enabledKey) so an absent key means off")
	}
	if strings.Contains(src, "register(defaults:") {
		t.Errorf("HatchFeature registers custom defaults; registering hatch.enabled = true would ship Hatch on by default")
	}

	start := swiftFuncBody(t, src, "func start()")
	wantStart := `if isEnabled {
            startModules()
        } else if DockNativeDockHider.isHiddenByHatch {
            DockNativeDockHider.restore()
        }`
	if !strings.Contains(strings.Join(strings.Fields(start), " "), strings.Join(strings.Fields(wantStart), " ")) {
		t.Errorf("HatchFeature.start() changed shape:\n%s\nexpected: while off, only DockNativeDockHider.restore() runs", start)
	}
	// The else branch must not touch anything else: no module start, no
	// permission poll, no event tap while Hatch is off.
	elseIdx := strings.Index(start, "} else if DockNativeDockHider.isHiddenByHatch {")
	if elseIdx < 0 {
		t.Fatalf("start() no longer gates the Dock restore on isHiddenByHatch")
	}
	rest := start[elseIdx+len("} else if DockNativeDockHider.isHiddenByHatch {"):]
	// Drop the function's own closing brace and the else-block's closing brace,
	// leaving only the statements executed while Hatch is off.
	rest = strings.TrimSuffix(strings.TrimSpace(rest), "}")
	rest = strings.TrimSpace(strings.TrimSuffix(strings.TrimSpace(rest), "}"))
	if rest != "DockNativeDockHider.restore()" {
		t.Errorf("HatchFeature.start() does extra launch-time work while Hatch is off: %q", rest)
	}
}

func TestHatchStopCoversEveryModule(t *testing.T) {
	src := readHatchSource(t, "App/HatchFeature.swift")
	startModules := swiftFuncBody(t, src, "private func startModules()")
	stopModules := swiftFuncBody(t, src, "private func stopModules()")

	started := regexp.MustCompile(`\b([A-Z][A-Za-z]*Module)\.start\(\)`).FindAllStringSubmatch(startModules, -1)
	if len(started) < 4 {
		t.Fatalf("startModules() starts only %d modules; the guard is blind", len(started))
	}
	for _, m := range started {
		module := m[1]
		if !strings.Contains(stopModules, module+".stop()") {
			t.Errorf("startModules() starts %s but stopModules() never stops it; switching Hatch off would leave it running", module)
		}
	}

	// The shared services started by hand must be torn down too.
	for _, stop := range []string{
		"WindowManager.shared.stop()",
		"NativeDockObserver.shared.stop()",
		"InputTap.shared.stop()",
		"Thumbnailer.shared.clear()",
		"Permissions.shared.stopAllPolling()",
	} {
		if !strings.Contains(stopModules, stop) {
			t.Errorf("stopModules() no longer calls %s", stop)
		}
	}
	// Re-entrancy guards in both directions: a double start would double-register
	// observers, a double stop must not tear down a fresh start.
	if !strings.Contains(startModules, "guard !running else { return }") {
		t.Errorf("startModules() lost its `guard !running` re-entrancy guard")
	}
	if !strings.Contains(stopModules, "guard running else { return }") {
		t.Errorf("stopModules() lost its `guard running` guard")
	}
}

func TestHatchTerminateAlwaysRestoresDock(t *testing.T) {
	src := readHatchSource(t, "App/HatchFeature.swift")
	terminate := swiftFuncBody(t, src, "func terminate()")
	// The restore must be unconditional — after the `if running { … }`, not
	// inside it, because a failed restore can leave a record with nothing
	// running.
	body := strings.TrimSpace(strings.TrimSuffix(strings.TrimSpace(terminate), "}"))
	lastLine := body
	if i := strings.LastIndex(body, "\n"); i >= 0 {
		lastLine = strings.TrimSpace(body[i+1:])
	}
	if !strings.HasPrefix(lastLine, "DockNativeDockHider.restore()") {
		t.Errorf("terminate() must end by unconditionally calling DockNativeDockHider.restore(); got %q", terminate)
	}
	if !strings.Contains(src, "// Called from `applicationWillTerminate`; always gives the macOS Dock back.") {
		t.Errorf("HatchFeature.terminate() lost the comment tying it to applicationWillTerminate")
	}

	main := readRepoRootFile(t, "Sources/main.swift")
	willTerm := swiftFuncBody(t, main, "func applicationWillTerminate(")
	if !strings.Contains(willTerm, "HatchFeature.shared.terminate()") {
		t.Errorf("main.swift's applicationWillTerminate no longer calls HatchFeature.shared.terminate(); a quit could leave the user's Dock hidden")
	}
	if n := strings.Count(main, "HatchFeature.shared.start()"); n != 1 {
		t.Errorf("main.swift calls HatchFeature.shared.start() %d times, want exactly once at launch", n)
	}
	// Off-state hygiene for the sheet that carries an accessibility hint: the
	// only HatchFeature touches in main.swift are launch, menu, and terminate.
	// The full list lives at the top of HatchFeature's doc comment; pinning the
	// count keeps a new launch-time caller from sneaking in.
	if n := strings.Count(main, "HatchFeature.shared."); n != 8 {
		t.Errorf("main.swift now touches HatchFeature.shared %d times (expected 8: hudVisible, start, menu handle, 4 menu actions, terminate). A new caller needs a look at the off-by-default promise", n)
	}
}

func TestHatchStorageIsIsolatedFromStandalone(t *testing.T) {
	store := readHatchSource(t, "Core/PersistedStore.swift")
	if !strings.Contains(store, `base.appendingPathComponent("GreptileHUD/Hatch", isDirectory: true)`) {
		t.Errorf("AppPaths.supportURL no longer points at GreptileHUD/Hatch; sharing Application Support/Hatch with a standalone Hatch would corrupt both installs")
	}
	// The doc comment above PersistedStore used to name the standalone path.
	if strings.Contains(store, "Application Support/Hatch/") {
		t.Errorf("PersistedStore.swift still documents `Application Support/Hatch/…` while writing to GreptileHUD/Hatch")
	}
	if !strings.Contains(store, "Application Support/GreptileHUD/Hatch") {
		t.Errorf("PersistedStore.swift should document the real GreptileHUD/Hatch location")
	}

	// The settings UI and both docs must name the same folder, so a user
	// following the README or the Backup pane finds their data.
	panes := readHatchSource(t, "Settings/CorePanes.swift")
	for _, doc := range []struct {
		name string
		text string
	}{
		{"AGENTS.md", readRepoRootFile(t, "AGENTS.md")},
		{"README.md", readRepoRootFile(t, "README.md")},
		{"CorePanes.swift", panes},
	} {
		if !strings.Contains(doc.text, "Application Support/GreptileHUD/Hatch") {
			t.Errorf("%s no longer names ~/Library/Application Support/GreptileHUD/Hatch", doc.name)
		}
	}
	if !strings.Contains(readRepoRootFile(t, "AGENTS.md"), "separate from a standalone") {
		t.Errorf("AGENTS.md no longer says Hatch's storage is separate from a standalone install")
	}
}
