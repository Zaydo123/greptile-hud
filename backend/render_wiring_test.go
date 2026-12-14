package main

// Deploy-wiring guard for render.yaml, the sibling of deploy_contract_test.go.
//
// deploy_contract_test covers the two paths Render resolves (healthCheckPath,
// dockerfilePath). It does not cover the wiring that only matters once the
// container is running: the blueprint's service *name* is the hostname every
// installed HUD talks to (Sources/Vibecoders.swift hardcodes it as the default
// API base URL), and its envVars are the only reason loadConfig can find a
// database. Rename the service and every HUD that never set VC_API_URL goes
// dark; drop or rename DATABASE_URL and the process exits on boot with
// "config error" in a restart loop. CI cannot see either: `docker build` never
// reads render.yaml and never runs main().
//
// Like the other source-contract tests these read the files as text and
// t.Fatal when a pattern matches nothing, so the guard cannot go blind.

import (
	"os"
	"regexp"
	"testing"
)

var (
	// The web service's name is the line after `- type: web`; the databases
	// entry uses `- name:` directly, so this cannot grab the wrong one.
	blueprintServiceName = regexp.MustCompile(`(?m)^\s*-\s*type:\s*web\s*\n\s*name:\s*(\S+)\s*$`)
	// One `- key: NAME` entry of envVars.
	blueprintEnvKey = regexp.MustCompile(`(?m)^\s*-\s*key:\s*(\S+)\s*$`)
	// An envVar wired from the database: `- key: K` / `fromDatabase:` / `name: N`.
	blueprintFromDatabase = regexp.MustCompile(`(?ms)^\s*-\s*key:\s*(\S+)\s*\n\s*fromDatabase:\s*\n\s*name:\s*(\S+)\s*$`)
	// The client's compiled-in fallback API URL. Anchored on `return` so a
	// docs or config link elsewhere in the file is not mistaken for it.
	clientAPIHost = regexp.MustCompile(`(?m)^\s*return URL\(string:\s*"https://([^"/]+)/?\"\)`)
	// validate()'s "NAME is required" errors are the config the code refuses to
	// start without.
	requiredEnvError = regexp.MustCompile(`"([A-Z][A-Z0-9_]*) is required"`)
)

func blueprint(t *testing.T) string {
	t.Helper()
	return readRepoFile(t, "../render.yaml")
}

// TestRenderServiceNameMatchesClientHost pins the blueprint's service name to
// the hostname the HUD falls back to when VC_API_URL is unset. The name is the
// service's default `*.onrender.com` host, so renaming it here silently
// orphans every installed app that never configured a URL.
func TestRenderServiceNameMatchesClientHost(t *testing.T) {
	match := blueprintServiceName.FindStringSubmatch(blueprint(t))
	if match == nil {
		t.Fatal("render.yaml has no `- type: web` service with a name; the blueprint format changed, so this guard is now blind")
	}
	service := match[1]

	src := readClientSource(t, "../Sources/Vibecoders.swift")
	hosts := clientAPIHost.FindAllStringSubmatch(src, -1)
	if len(hosts) == 0 {
		t.Fatal("Sources/Vibecoders.swift: no hardcoded `URL(string: \"https://…\")` default API URL; the guard is now blind")
	}
	for _, h := range hosts {
		if want := service + ".onrender.com"; h[1] != want {
			t.Errorf("Sources/Vibecoders.swift defaults to %q but render.yaml names the service %q (host %s); installed HUDs without VC_API_URL would stop reaching the backend",
				h[1], service, want)
		}
	}
}

// TestRenderEnvVarsCoverRequiredConfig pins every env var the server refuses to
// boot without to a blueprint envVars entry. Render injects PORT itself, so
// only the required ones are checked.
func TestRenderEnvVarsCoverRequiredConfig(t *testing.T) {
	match := requiredEnvError.FindStringSubmatch(readRepoFile(t, "main.go"))
	if match == nil {
		t.Fatal("main.go has no \"<ENV> is required\" error in validate(); this guard is now blind")
	}
	required := match[1]

	wired := map[string]bool{}
	for _, m := range blueprintEnvKey.FindAllStringSubmatch(blueprint(t), -1) {
		wired[m[1]] = true
	}
	if len(wired) == 0 {
		t.Fatal("render.yaml declares no envVars keys; the blueprint format changed, so this guard is now blind")
	}
	if !wired[required] {
		t.Fatalf("main.go requires %s to start, but render.yaml's envVars does not provide it: every deploy would exit with \"config error\"", required)
	}
}

// TestRenderDatabaseReferenceResolves pins each `fromDatabase` reference to a
// database the same blueprint provisions. A renamed databases entry leaves the
// service with an unresolved connection string, which Render rejects before
// the container even starts.
func TestRenderDatabaseReferenceResolves(t *testing.T) {
	text := blueprint(t)
	dbSection := regexp.MustCompile(`(?m)^databases:`).FindStringIndex(text)
	if dbSection == nil {
		t.Fatal("render.yaml has no top-level `databases:` section; this guard is now blind")
	}
	// Only the section's own entries count: cut at the next top-level key.
	section := text[dbSection[1]:]
	if next := regexp.MustCompile(`(?m)^[A-Za-z]`).FindStringIndex(section); next != nil {
		section = section[:next[0]]
	}
	provisioned := map[string]bool{}
	for _, m := range regexp.MustCompile(`(?m)^\s*-\s*name:\s*(\S+)\s*$`).
		FindAllStringSubmatch(section, -1) {
		provisioned[m[1]] = true
	}
	refs := blueprintFromDatabase.FindAllStringSubmatch(text, -1)
	if len(refs) == 0 {
		t.Fatal("render.yaml has no envVar wired via fromDatabase; the blueprint format changed, so this guard is now blind")
	}
	if len(provisioned) == 0 {
		t.Fatal("render.yaml's databases section declares no name; this guard is now blind")
	}
	for _, r := range refs {
		if !provisioned[r[2]] {
			t.Errorf("render.yaml wires %s from database %q, which the blueprint never provisions (have %v); Render cannot resolve the connection string",
				r[1], r[2], provisioned)
		}
	}
}

// readClientSource reads a file outside this module (the Swift app) so the
// name cannot collide with package-level helpers such as readRepoFile.
func readClientSource(t *testing.T, name string) string {
	t.Helper()
	data, err := os.ReadFile(name)
	if err != nil {
		t.Fatalf("read %s: %v", name, err)
	}
	return string(data)
}
