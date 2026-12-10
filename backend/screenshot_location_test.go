package main

import (
	"os"
	"regexp"
	"testing"
)

// The Swift app cannot run on Linux; pin the preference selection that decides
// which folder the opt-in watcher opens. macOS 27 renamed the screenshot key.
func TestScreenshotShelfReadsLocationForRunningMacOS(t *testing.T) {
	data, err := os.ReadFile("../Sources/Screenshots.swift")
	if err != nil {
		t.Fatal(err)
	}
	src := string(data)
	checks := map[string]string{
		"macOS 27 location":      `if #available\(macOS 27, \*\)\s*\{\s*return "location-screenshot"`,
		"older macOS location":   `return "location"`,
		"active key read":        `CFPreferencesCopyAppValue\(locationKey as CFString, domain\)`,
		"rearm on folder change": `self\.dir\?\.standardizedFileURL\.path != ScreenCapturePrefs\.location\(\)\.standardizedFileURL\.path`,
	}
	for name, pattern := range checks {
		if !regexp.MustCompile(pattern).MatchString(src) {
			t.Errorf("%s: screenshot folder contract missing", name)
		}
	}
}
