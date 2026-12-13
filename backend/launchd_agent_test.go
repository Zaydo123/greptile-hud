package main

// Contract guard for the launchd example that ships with the standalone
// devtime agent (backend/client/launchd-example.plist). Nothing at build time
// compares that plist to the script it launches: a renamed VC_* environment
// key is silently ignored by devtime.sh, so the agent starts, hearts nothing,
// and looks installed; a renamed script path makes launchd fail the job with
// no clue in the repo. CI never runs launchd, so these tests read the plist as
// text — the same way client_agent_test.go pins the script itself — and fail
// when either side drifts, with a "pattern matches nothing" fatal so the guard
// cannot go blind.

import (
	"os"
	"regexp"
	"strings"
	"testing"
)

// launchdPlistPath is the shipped example, relative to backend/ (where the
// tests run).
const launchdPlistPath = "client/launchd-example.plist"

// launchdLabel is the agent label the install instructions, the plist, and the
// README install command all have to agree on.
const launchdLabel = "com.greptilehud.devtime"

func readLaunchdPlist(t *testing.T) string {
	t.Helper()
	return readRepoFile(t, launchdPlistPath)
}

// devtimeEnvVars collects every VC_* variable devtime.sh reads, and which of
// them it hard-requires (the `${VC_…:?message}` form).
func devtimeEnvVars(t *testing.T) (read, required map[string]bool) {
	t.Helper()
	script := readRepoFile(t, devtimeAgentPath)

	readPattern := regexp.MustCompile(`\$\{?(VC_[A-Z0-9_]+)`)
	requiredPattern := regexp.MustCompile(`\$\{(VC_[A-Z0-9_]+):\?`)

	read = map[string]bool{}
	for _, m := range readPattern.FindAllStringSubmatch(script, -1) {
		read[m[1]] = true
	}
	required = map[string]bool{}
	for _, m := range requiredPattern.FindAllStringSubmatch(script, -1) {
		required[m[1]] = true
	}
	if len(read) == 0 {
		t.Fatalf("no VC_* variables found in %s: the script changed shape, so this guard is now blind", devtimeAgentPath)
	}
	if len(required) == 0 {
		t.Fatalf("no `${VC_…:?}` required variables found in %s: the script changed shape, so this guard is now blind", devtimeAgentPath)
	}
	return read, required
}

// plistStringValues returns the <string> values that follow the named <key>,
// restricted to the slice of plist text the caller passes in.
func plistStringValues(block, key string) []string {
	pattern := regexp.MustCompile(`<key>` + regexp.QuoteMeta(key) + `</key>\s*<string>([^<]*)</string>`)
	var out []string
	for _, m := range pattern.FindAllStringSubmatch(block, -1) {
		out = append(out, m[1])
	}
	return out
}

// plistEnvBlock returns just the EnvironmentVariables dictionary text.
func plistEnvBlock(t *testing.T, plist string) string {
	t.Helper()
	pattern := regexp.MustCompile(`(?s)<key>EnvironmentVariables</key>\s*<dict>(.*?)</dict>`)
	m := pattern.FindStringSubmatch(plist)
	if m == nil {
		t.Fatalf("no EnvironmentVariables dict in %s: the plist no longer configures the agent, so this guard is now blind", launchdPlistPath)
	}
	return m[1]
}

// TestLaunchdExampleLabelsTheAgentPinnedByItsOwnInstructions pins the label,
// its filename, and the install/uninstall comment: launchctl keys off the file
// name in ~/Library/LaunchAgents, so a renamed Label without a renamed file
// (or an instruction that copies the wrong file) produces a job nobody can
// unload cleanly.
func TestLaunchdExampleLabelsTheAgentPinnedByItsOwnInstructions(t *testing.T) {
	plist := readLaunchdPlist(t)

	labels := plistStringValues(plist, "Label")
	if len(labels) == 0 {
		t.Fatalf("no <key>Label</key><string>…</string> in %s: the plist changed shape, so this guard is now blind", launchdPlistPath)
	}
	if len(labels) != 1 {
		t.Fatalf("%s declares %d labels (%v): a launchd job has exactly one", launchdPlistPath, len(labels), labels)
	}
	if labels[0] != launchdLabel {
		t.Fatalf("%s labels the job %q, but the guard and READMEs pin %q", launchdPlistPath, labels[0], launchdLabel)
	}

	installPath := "~/Library/LaunchAgents/" + launchdLabel + ".plist"
	if !strings.Contains(plist, installPath) {
		t.Fatalf("%s never names %s in its install/uninstall instructions: the copied file and the Label have drifted apart", launchdPlistPath, installPath)
	}
}

// TestLaunchdExampleRunsTheShippedAgent pins the program arguments: launchd
// would silently fail the job if the script path were renamed or typo'd, and
// the README tells users to "edit the path" rather than regenerate it, so a
// stale path ships straight to users.
func TestLaunchdExampleRunsTheShippedAgent(t *testing.T) {
	plist := readLaunchdPlist(t)

	argsPattern := regexp.MustCompile(`(?s)<key>ProgramArguments</key>\s*<array>(.*?)</array>`)
	m := argsPattern.FindStringSubmatch(plist)
	if m == nil {
		t.Fatalf("no ProgramArguments array in %s: the plist changed shape, so this guard is now blind", launchdPlistPath)
	}

	var args []string
	for _, a := range regexp.MustCompile(`<string>([^<]*)</string>`).FindAllStringSubmatch(m[1], -1) {
		args = append(args, a[1])
	}
	if len(args) != 2 {
		t.Fatalf("%s ProgramArguments has %d entries (%v): expected a shell plus the agent script", launchdPlistPath, len(args), args)
	}
	if args[0] != "/bin/bash" {
		t.Fatalf("%s runs %q, not /bin/bash: the launchd example must not depend on which shell the user has", launchdPlistPath, args[0])
	}
	// The directory before `backend/` is the one thing users edit; the
	// repo-relative tail must name the shipped agent, which must exist.
	if !strings.HasSuffix(args[1], "backend/"+devtimeAgentPath) {
		t.Fatalf("%s runs %q, which is not a path to %s: launchd would fail the job every start", launchdPlistPath, args[1], devtimeAgentPath)
	}
	if _, err := os.Stat(devtimeAgentPath); err != nil {
		t.Fatalf("%s runs %s, which does not exist in the repo: %v", launchdPlistPath, devtimeAgentPath, err)
	}
}

// TestLaunchdExampleConfiguresOnlyVariablesTheScriptReads pins the env block
// against the script: launchd exports these into the agent, so an unknown
// VC_* key is dead configuration, and a missing required one (VC_API_URL,
// VC_USER) means devtime.sh exits immediately under `set -u` on every start.
func TestLaunchdExampleConfiguresOnlyVariablesTheScriptReads(t *testing.T) {
	env := plistEnvBlock(t, readLaunchdPlist(t))

	configured := map[string]bool{}
	keyPattern := regexp.MustCompile(`<key>(VC_[A-Z0-9_]+)</key>`)
	for _, m := range keyPattern.FindAllStringSubmatch(env, -1) {
		configured[m[1]] = true
	}
	if len(configured) == 0 {
		t.Fatalf("no VC_* keys in %s's EnvironmentVariables block: the plist changed shape, so this guard is now blind", launchdPlistPath)
	}

	read, required := devtimeEnvVars(t)

	for name := range configured {
		if !read[name] {
			t.Fatalf("%s exports %s but %s never reads it: the setting is silently ignored", launchdPlistPath, name, devtimeAgentPath)
		}
	}
	for name := range required {
		if !configured[name] {
			t.Fatalf("%s does not set %s, which %s requires (the ${…:?} guard): the agent exits at startup under launchd", launchdPlistPath, name, devtimeAgentPath)
		}
	}
}

// TestLaunchdExampleKeepsTheAgentAlive pins the two booleans that make the
// launchd job a daemon: without RunAtLoad the agent waits for the next boot,
// and without KeepAlive a single crash ends devtime tracking for good.
func TestLaunchdExampleKeepsTheAgentAlive(t *testing.T) {
	plist := readLaunchdPlist(t)

	for _, key := range []string{"RunAtLoad", "KeepAlive"} {
		pattern := regexp.MustCompile(`(?s)<key>` + key + `</key>\s*<(true|false)\s*/>`)
		m := pattern.FindStringSubmatch(plist)
		if m == nil {
			t.Fatalf("%s no longer sets %s: the launchd job would not start (or restart) the agent, so this guard is now blind", launchdPlistPath, key)
		}
		if m[1] != "true" {
			t.Fatalf("%s sets %s to false: the devtime agent would not start at login or restart after a crash", launchdPlistPath, key)
		}
	}
}

// TestLaunchdExampleStaysDocumented pins both READMEs: users are told to
// install this file, and the standalone agent's one explanation of how to keep
// beating across reboots lives there. Moving the plist without moving the docs
// leaves the install instructions pointing at nothing.
func TestLaunchdExampleStaysDocumented(t *testing.T) {
	const file = "launchd-example.plist"
	for _, doc := range []string{"../README.md", "README.md"} {
		text := readRepoFile(t, doc)
		if !strings.Contains(text, file) {
			t.Fatalf("%s no longer mentions %s: the plist is shipped but undiscoverable", doc, launchdPlistPath)
		}
	}
}
