package main

import (
	"os"
	"regexp"
	"strings"
	"testing"
)

// The macOS app has no Linux-buildable Swift test harness. Keep its background
// scheduling contract pinned here so a future edit cannot restore minute-by-minute
// GitHub and crew sweeps while the HUD is hidden.
func TestHiddenHUDUsesSlowBackgroundRefresh(t *testing.T) {
	data, err := os.ReadFile("../Sources/main.swift")
	if err != nil {
		t.Fatal(err)
	}
	src := string(data)
	checks := map[string]string{
		"GitHub background sweep": `refreshTimer\s*=\s*Timer\.scheduledTimer\(withTimeInterval:\s*5\s*\*\s*60,\s*repeats:\s*true\)[\s\S]*?Task\s*\{\s*await self\?\.store\.refresh\(\)\s*\}`,
		"crew background sweep":   `vibecodersTimer\s*=\s*Timer\.scheduledTimer\(withTimeInterval:\s*5\s*\*\s*60,\s*repeats:\s*true\)[\s\S]*?Task\s*\{\s*await self\?\.vibecoders\.refresh\(\)\s*\}`,
		"visible live refresh":    `liveTimer\s*=\s*Timer\.scheduledTimer\(withTimeInterval:\s*20,\s*repeats:\s*true\)[\s\S]*?store\.refreshLive\(\)`,
		"show freshens crew":      `private func showOverlay\(pinned: Bool\)[\s\S]*?Task\s*\{\s*await vibecoders\.refresh\(\)\s*\}`,
		"heartbeat timer":         `heartbeatTimer\s*=\s*Timer\.scheduledTimer\(withTimeInterval:\s*60,\s*repeats:\s*true\)[\s\S]*?heartbeatIfActive\(\)`,
	}
	for name, pattern := range checks {
		if !regexp.MustCompile(pattern).MatchString(src) {
			t.Errorf("%s scheduling contract missing", name)
		}
	}
	// A hidden refresh must not accidentally inherit the live refresh's 20s cadence.
	if !strings.Contains(src, "stopLiveRefresh()") {
		t.Error("overlay hide must stop the live refresh")
	}
}
