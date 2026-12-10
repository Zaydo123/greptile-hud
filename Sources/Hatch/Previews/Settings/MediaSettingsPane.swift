import AppKit
import SwiftUI

/// Settings › Media Controls.
struct MediaSettingsPane: View {
    @ObservedObject private var store = PreviewStores.media

    var body: some View {
        SettingsPage(title: "Media Controls") {
            SettingsGroup(title: "Now Playing",
                          footer: "Shown when you hover Music or Spotify in the Dock while a track is loaded. macOS asks once for permission to control each player (Automation).") {
                ToggleRow(title: "Show playback controls in Dock previews", isOn: $store.value.enabled)
                PickerRow(title: "Position", selection: $store.value.placement, options: MediaPlacement.allCases) { Text($0.displayName) }
                ToggleRow(title: "Show album artwork", isOn: $store.value.showArtwork)
                ToggleRow(title: "Scroll over the player to change volume", isOn: $store.value.scrollChangesVolume)
            }

            SettingsGroup(title: "Online extras",
                          footer: "Off by default. Lyrics are looked up on lrclib.net using the track title, artist, album and length. Spotify artwork is downloaded from Spotify's image servers. Nothing else is sent.") {
                ToggleRow(title: "Synced lyrics (online)", help: "Highlights the current line as the song plays.",
                          isOn: $store.value.lyricsEnabled)
                ToggleRow(title: "Spotify album artwork (online)", help: "Music artwork is read locally and always available.",
                          isOn: $store.value.onlineArtwork)
            }

            SettingsGroup(title: "Pinned player",
                          footer: "Click the pin on the Now Playing card to keep a small player on your desktop. Drag it anywhere; it reopens where you left it.") {
                HStack(spacing: 10) {
                    ForEach(MediaPlayerKind.allCases, id: \.self) { kind in
                        Button("Pin \(kind.displayName) Player") { MediaPinnedPlayer.shared.pin(kind, near: nil) }
                            .disabled(NSWorkspace.shared.urlForApplication(withBundleIdentifier: kind.bundleID) == nil)
                    }
                    Spacer()
                    Button("Close Pinned Player") { MediaPinnedPlayer.shared.close() }
                        .disabled(store.value.pinnedBundleID == nil)
                }
                Button("Reset Position") { store.value.pinnedOrigin = nil }
                    .disabled(store.value.pinnedOrigin == nil)
            }
        }
    }
}
