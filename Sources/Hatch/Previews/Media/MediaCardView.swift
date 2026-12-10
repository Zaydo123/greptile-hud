import AppKit
import SwiftUI

/// Now Playing card: artwork, track info, transport, scrubber, volume and optional lyrics.
struct MediaCardView: View {
    enum Style { case embedded, pinned }

    @ObservedObject var session: MediaSession
    let style: Style
    var onPin: (() -> Void)?
    var onClose: (() -> Void)?

    @ObservedObject private var settings = PreviewStores.media
    @ObservedObject private var appearance = Appearance.store
    @State private var scrubFraction: Double?

    var body: some View {
        VStack(spacing: 8) {
            if let np = session.nowPlaying {
                HStack(alignment: .center, spacing: 12) {
                    artwork
                    VStack(alignment: .leading, spacing: 5) {
                        titleRow(np)
                        scrubber(np)
                        controls(np)
                    }
                }
                if settings.value.lyricsEnabled {
                    MediaLyricsView(session: session)
                        .frame(height: 44)
                }
            } else {
                placeholder
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CardBackground(selected: false, cornerRadius: style == .pinned ? 18 : 14))
    }

    // MARK: Pieces

    private var artwork: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return ZStack {
            if settings.value.showArtwork, let art = session.artwork {
                Image(nsImage: art).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
            } else {
                shape.fill(LinearGradient(colors: [Color.pink.opacity(0.55), Color.purple.opacity(0.55)],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: "music.note").font(.system(size: 26, weight: .semibold)).foregroundStyle(.white.opacity(0.9))
            }
        }
        .frame(width: 72, height: 72)
        .clipShape(shape)
        .overlay(alignment: .bottomTrailing) {
            if let icon = session.appIcon {
                Image(nsImage: icon).resizable().frame(width: 20, height: 20).offset(x: 5, y: 5)
            }
        }
        .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
    }

    private func titleRow(_ np: MediaNowPlaying) -> some View {
        HStack(alignment: .top, spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(np.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
                Text([np.artist, np.album].filter { !$0.isEmpty }.joined(separator: " — "))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 2)
            if style == .embedded, let onPin {
                MediaIconButton(symbol: "pin", size: 11, help: "Pin Player to Desktop", action: onPin)
            }
            if style == .pinned, let onClose {
                MediaIconButton(symbol: "xmark", size: 10, help: "Close", action: onClose)
            }
        }
    }

    private func scrubber(_ np: MediaNowPlaying) -> some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let position = session.position(at: context.date)
            let fraction = scrubFraction ?? (np.duration > 0 ? position / np.duration : 0)
            let shown = scrubFraction.map { $0 * np.duration } ?? position
            HStack(spacing: 6) {
                Text(MediaTime.format(shown))
                    .frame(width: 34, alignment: .trailing)
                MediaBar(fraction: fraction, enabled: np.duration > 0,
                         onChange: { scrubFraction = $0 },
                         onCommit: { f in
                             session.seek(to: f * np.duration)
                             scrubFraction = nil
                         })
                Text(np.duration > 0 ? "-" + MediaTime.format(max(0, np.duration - shown)) : "∞")
                    .frame(width: 38, alignment: .leading)
            }
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .frame(height: 14)
    }

    private func controls(_ np: MediaNowPlaying) -> some View {
        HStack(spacing: 14) {
            MediaIconButton(symbol: "backward.fill", size: 13, help: "Previous") { session.previous() }
            MediaIconButton(symbol: np.isPlaying ? "pause.fill" : "play.fill", size: 17,
                            help: np.isPlaying ? "Pause" : "Play") { session.playPause() }
            MediaIconButton(symbol: "forward.fill", size: 13, help: "Next") { session.next() }
            Spacer(minLength: 4)
            Image(systemName: volumeSymbol(np.volume))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 16)
            MediaBar(fraction: np.volume / 100, enabled: true,
                     onChange: { session.setVolume($0 * 100) },
                     onCommit: { session.setVolume($0 * 100) })
                .frame(width: 74)
        }
        .frame(height: 22)
    }

    private func volumeSymbol(_ v: Double) -> String {
        switch v {
        case ..<1: return "speaker.slash.fill"
        case ..<34: return "speaker.wave.1.fill"
        case ..<67: return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }

    private var placeholder: some View {
        HStack(spacing: 12) {
            if let icon = session.appIcon {
                Image(nsImage: icon).resizable().frame(width: 44, height: 44)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(session.accessDenied ? "Hatch can’t control \(session.player.displayName)" : "Nothing playing")
                    .font(.system(size: 13, weight: .semibold))
                Text(session.accessDenied
                     ? "Allow it in System Settings › Privacy & Security › Automation."
                     : (session.isRunning ? "Start something in \(session.player.displayName)." : "\(session.player.displayName) isn’t running."))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
            if !session.isRunning {
                Button("Open") {
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: session.player.bundleID) {
                        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                    }
                }
                .buttonStyle(PreviewPillButtonStyle(prominent: true))
            }
            if style == .pinned, let onClose {
                MediaIconButton(symbol: "xmark", size: 10, help: "Close", action: onClose)
            }
        }
    }
}

/// Two lines of synced lyrics: the current one highlighted, the next one dimmed.
private struct MediaLyricsView: View {
    @ObservedObject var session: MediaSession
    @ObservedObject private var appearance = Appearance.store

    var body: some View {
        Group {
            switch session.lyrics {
            case .lines(let lines):
                TimelineView(.periodic(from: .now, by: 0.25)) { context in
                    let index = MediaLyricsService.currentIndex(in: lines, at: session.position(at: context.date))
                    let current = index.map { lines[$0].text } ?? ""
                    let next = lines.indices.contains((index ?? -1) + 1) ? lines[(index ?? -1) + 1].text : ""
                    VStack(alignment: .leading, spacing: 2) {
                        Text(current.isEmpty ? "♪" : current)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(appearance.value.highlightColor)
                            .lineLimit(1)
                            .id("cur-\(index ?? -1)")
                            .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
                        Text(next)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .id("next-\(index ?? -1)")
                            .transition(.opacity)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .animation(appearance.value.animation(.easeOut(duration: 0.25)), value: index)
                }
            case .loading:
                label("Looking up lyrics…")
            case .unavailable:
                label("No synced lyrics for this track")
            case .off:
                EmptyView()
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
        .clipped()
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.system(size: 11.5)).foregroundStyle(.secondary)
    }
}

/// A thin draggable progress bar (scrubber / volume). Drawn by hand so it works the same in
/// non-activating panels as anywhere else.
struct MediaBar: View {
    let fraction: Double
    var enabled = true
    let onChange: (Double) -> Void
    let onCommit: (Double) -> Void
    @State private var hovering = false
    @State private var dragging = false

    var body: some View {
        GeometryReader { g in
            let f = min(1, max(0, fraction.isFinite ? fraction : 0))
            let thick: CGFloat = hovering || dragging ? 6 : 4
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.15))
                Capsule().fill(Color.primary.opacity(enabled ? 0.75 : 0.3)).frame(width: max(thick, g.size.width * f))
            }
            .frame(height: thick)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        guard enabled else { return }
                        dragging = true
                        onChange(min(1, max(0, v.location.x / max(g.size.width, 1))))
                    }
                    .onEnded { v in
                        guard enabled else { return }
                        dragging = false
                        onCommit(min(1, max(0, v.location.x / max(g.size.width, 1))))
                    }
            )
        }
        .frame(height: 14)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering || dragging)
    }
}

struct MediaIconButton: View {
    let symbol: String
    let size: CGFloat
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .frame(width: size + 12, height: size + 10)
                .background(Circle().fill(Color.primary.opacity(hovering ? 0.12 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { hovering = $0 }
    }
}

enum MediaTime {
    static func format(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}
