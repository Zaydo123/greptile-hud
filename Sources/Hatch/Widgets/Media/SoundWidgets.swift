import AppKit
import AVFoundation
import SwiftUI

@MainActor
enum WMediaWidgets {
    static func register() {
        wRegister("media.nowplaying", "Now Playing", WCat.media, symbol: "music.note",
                  summary: "Apple Music or Spotify: artwork, play/pause, skip. Scroll over it to change the volume.",
                  sizes: [.small, .wide, .large], defaultSize: .wide, permission: "Automation",
                  view: { WNowPlayingTile(ctx: $0) }, expanded: { _ in WNowPlayingExpanded() })
        wRegister("media.volume", "Volume", WCat.media, symbol: "speaker.wave.2.fill",
                  summary: "Output volume. Click to mute, scroll or drag to adjust.",
                  sizes: [.small, .wide, .large], view: { WVolumeTile(ctx: $0) })
        wRegister("media.mic", "Mic Mute", WCat.media, symbol: "mic.fill",
                  summary: "Mute or unmute the default microphone with one click.",
                  sizes: [.small, .wide], view: { WMicTile(ctx: $0) })
        wRegister("media.voicememo", "Voice Memos", WCat.media, symbol: "waveform.circle.fill",
                  summary: "Record quick audio notes to ~/Music/Hatch Voice Memos and play them back.",
                  sizes: [.small, .wide], permission: "Microphone",
                  view: { WVoiceMemoTile(ctx: $0) }, expanded: { _ in WVoiceMemoExpanded() })
        wRegister("media.ambient", "Ambient Sounds", WCat.media, symbol: "cloud.rain.fill",
                  summary: "White, pink and brown noise or rain, generated live on your Mac.",
                  sizes: [.small, .wide], view: { WAmbientTile(ctx: $0) }, expanded: { _ in WAmbientExpanded() })
    }
}

// MARK: - Volume

struct WVolumeTile: View {
    let ctx: WidgetContext
    @ObservedObject private var out = WAudioDevice.output

    var body: some View {
        let m = WM(ctx)
        let level = out.muted ? 0 : Double(out.volume)
        WTile(ctx, padding: m.short * 0.1) {
            if m.isSmall {
                Button { out.toggleMute() } label: {
                    ZStack {
                        WRing(progress: level, color: out.muted ? .secondary : .blue, lineWidth: m.short * 0.07)
                        Image(systemName: out.symbol).font(m.font(0.24)).foregroundStyle(out.muted ? Color.secondary : Color.primary)
                    }
                    .padding(m.short * 0.03)
                }
                .buttonStyle(WPressStyle())
            } else {
                m.axis(spacing: m.pad) {
                    Button { out.toggleMute() } label: {
                        Image(systemName: out.symbol)
                            .font(m.font(0.24))
                            .foregroundStyle(out.muted ? Color.secondary : Color.primary)
                            .frame(width: m.short * 0.5, height: m.short * 0.5)
                            .background(Circle().fill(Color.primary.opacity(0.08)))
                    }
                    .buttonStyle(WPressStyle())
                    VStack(alignment: .leading, spacing: m.short * 0.06) {
                        if m.horizontal {
                            HStack {
                                Text(out.name).font(m.font(0.13, .semibold)).lineLimit(1)
                                Spacer(minLength: 2)
                                Text(out.muted ? "Muted" : "\(Int(level * 100))%").font(m.font(0.13, .medium)).monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                        WSlider(value: level, tint: out.muted ? .secondary : .blue, vertical: !m.horizontal, thickness: m.short * 0.12) {
                            out.setVolume(Float($0))
                        }
                        .frame(height: m.horizontal ? m.short * 0.2 : nil)
                        .frame(width: m.horizontal ? nil : m.short * 0.3)
                        .disabled(!out.canSetVolume)
                    }
                }
            }
        }
        .wOnScroll { out.nudge(Float($0) * 0.004) }
        .help(out.canSetVolume ? "\(out.name): \(Int(level * 100))%" : "\(out.name) has no software volume control")
        .wSubscribe(out)
    }
}

// MARK: - Mic mute

struct WMicTile: View {
    let ctx: WidgetContext
    @ObservedObject private var mic = WAudioDevice.input

    var body: some View {
        let m = WM(ctx)
        Button { mic.toggleMute() } label: {
            WTile(ctx, tint: mic.muted ? .red : nil, padding: m.short * 0.1) {
                if !mic.available {
                    WTileMessage(m: m, symbol: "mic.slash", text: "No microphone")
                } else {
                    m.axis(spacing: m.pad * 0.8) {
                        Image(systemName: mic.symbol)
                            .font(m.font(m.isSmall ? 0.36 : 0.3))
                            .foregroundStyle(mic.muted ? Color.red : Color.primary)
                            .compatSymbolReplace()
                            .frame(width: m.short * 0.55, height: m.short * 0.55)
                            .background(Circle().fill(mic.muted ? Color.red.opacity(0.15) : Color.green.opacity(0.15)))
                        if !m.isSmall {
                            VStack(alignment: m.horizontal ? .leading : .center, spacing: 1) {
                                Text(mic.muted ? "Muted" : "Live").font(m.font(0.19, .bold))
                                    .foregroundStyle(mic.muted ? Color.red : Color.green)
                                Text(mic.name).font(m.font(0.12, .medium)).foregroundStyle(.secondary).lineLimit(2)
                                    .multilineTextAlignment(m.horizontal ? .leading : .center)
                            }
                            .frame(maxWidth: .infinity, alignment: m.horizontal ? .leading : .center)
                        }
                    }
                }
            }
        }
        .buttonStyle(WPressStyle())
        .help(mic.muted ? "Unmute microphone" : "Mute microphone")
        .wSubscribe(mic)
    }
}

// MARK: - Voice memos

@MainActor
final class WVoiceMemos: NSObject, ObservableObject, AVAudioPlayerDelegate, AVAudioRecorderDelegate {
    static let shared = WVoiceMemos()

    struct Memo: Identifiable, Equatable {
        let url: URL
        let date: Date
        let duration: TimeInterval
        var id: URL { url }
        var name: String { url.deletingPathExtension().lastPathComponent }
    }

    @Published private(set) var memos: [Memo] = []
    @Published private(set) var recordingStart: Date?
    @Published private(set) var playing: URL?
    @Published private(set) var permissionDenied = false
    @Published private(set) var level: Float = 0

    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private var meterTimer: Timer?

    static let folder: URL = {
        let music = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music")
        return music.appendingPathComponent("Hatch Voice Memos", isDirectory: true)
    }()

    var isRecording: Bool { recordingStart != nil }

    func reload() {
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: [.creationDateKey],
                                                options: [.skipsHiddenFiles])) ?? []
        Task.detached(priority: .utility) {
            let memos: [Memo] = urls.filter { ["m4a", "caf", "wav", "aac"].contains($0.pathExtension.lowercased()) }.map { url in
                let date = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                let duration = (try? AVAudioPlayer(contentsOf: url).duration) ?? 0
                return Memo(url: url, date: date, duration: duration)
            }
            .sorted { $0.date > $1.date }
            await MainActor.run { WVoiceMemos.shared.memos = memos }
        }
    }

    func toggleRecording() {
        if isRecording { stopRecording() } else { startRecording() }
    }

    /// Identifies the click that asked for microphone access; `stopAll()` (Hatch switched off)
    /// invalidates it so a late grant can't start a recording nobody is looking at.
    private var pendingRequest: UUID?

    func startRecording() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            let token = UUID()
            pendingRequest = token
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                Task { @MainActor in
                    let vm = WVoiceMemos.shared
                    guard vm.pendingRequest == token else { return }
                    vm.pendingRequest = nil
                    if ok { vm.startRecording() } else { vm.permissionDenied = true }
                }
            }
            return
        default:
            permissionDenied = true
            return
        }
        permissionDenied = false
        stopPlayback()
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let url = Self.folder.appendingPathComponent("Memo \(f.string(from: Date())).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        guard let r = try? AVAudioRecorder(url: url, settings: settings) else { return }
        r.delegate = self
        r.isMeteringEnabled = true
        guard r.record() else { return }
        recorder = r
        recordingStart = Date()
        meterTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard let r = WVoiceMemos.shared.recorder else { return }
                r.updateMeters()
                let db = r.averagePower(forChannel: 0)
                WVoiceMemos.shared.level = max(0, min(1, (db + 50) / 50))
            }
        }
    }

    func stopRecording() {
        recorder?.stop()
        recorder = nil
        recordingStart = nil
        meterTimer?.invalidate()
        meterTimer = nil
        level = 0
        reload()
    }

    func togglePlay(_ memo: Memo) {
        if playing == memo.url { stopPlayback(); return }
        stopPlayback()
        guard let p = try? AVAudioPlayer(contentsOf: memo.url) else { return }
        p.delegate = self
        p.play()
        player = p
        playing = memo.url
    }

    func stopPlayback() {
        player?.stop()
        player = nil
        playing = nil
    }

    func delete(_ memo: Memo) {
        if playing == memo.url { stopPlayback() }
        NSWorkspace.shared.recycle([memo.url]) { _, _ in Task { @MainActor in WVoiceMemos.shared.reload() } }
    }

    func stopAll() {
        pendingRequest = nil
        if isRecording { stopRecording() }
        stopPlayback()
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in WVoiceMemos.shared.playing = nil }
    }
}

struct WVoiceMemoTile: View {
    let ctx: WidgetContext
    @ObservedObject private var vm = WVoiceMemos.shared
    @Environment(\.wPreview) private var preview

    var body: some View {
        let m = WM(ctx)
        TimelineView(.periodic(from: .now, by: 0.5)) { tl in
            WTile(ctx, tint: vm.isRecording ? .red : nil, padding: m.short * 0.1) {
                if m.isSmall {
                    VStack(spacing: m.short * 0.04) {
                        recordGlyph(m: m, size: m.short * 0.44)
                        Text(vm.isRecording ? elapsed(tl.date) : "\(vm.memos.count) memos")
                            .font(m.font(0.13, .semibold)).monospacedDigit().foregroundStyle(vm.isRecording ? .red : .secondary)
                            .lineLimit(1).minimumScaleFactor(0.6)
                    }
                } else {
                    m.axis(spacing: m.pad) {
                        Button { vm.toggleRecording() } label: { recordGlyph(m: m, size: m.short * 0.56) }
                            .buttonStyle(WPressStyle())
                            .help(vm.isRecording ? "Stop recording" : "Record a memo")
                        VStack(alignment: m.horizontal ? .leading : .center, spacing: 1) {
                            if vm.isRecording {
                                Text(elapsed(tl.date)).font(m.font(0.22, .semibold)).monospacedDigit().foregroundStyle(.red)
                                WMeter(value: Double(vm.level), color: .red).frame(height: m.short * 0.07)
                            } else if vm.permissionDenied {
                                Text("Mic access off").font(m.font(0.14, .semibold)).foregroundStyle(.orange)
                            } else {
                                Text("Voice Memo").font(m.font(0.16, .semibold))
                                Text(vm.memos.isEmpty ? "Tap to record" : "\(vm.memos.count) saved")
                                    .font(m.font(0.13, .medium)).foregroundStyle(.secondary)
                            }
                        }
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .frame(maxWidth: .infinity, alignment: m.horizontal ? .leading : .center)
                    }
                }
            }
        }
        .onAppear { if !preview { vm.reload() } }
    }

    private func recordGlyph(m: WM, size: CGFloat) -> some View {
        ZStack {
            Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: size * 0.07)
            if vm.isRecording {
                RoundedRectangle(cornerRadius: size * 0.08).fill(Color.red).frame(width: size * 0.36, height: size * 0.36)
            } else {
                Circle().fill(Color.red).padding(size * 0.16)
            }
        }
        .frame(width: size, height: size)
    }

    private func elapsed(_ now: Date) -> String {
        WidgetFormat.clock(vm.recordingStart.map { now.timeIntervalSince($0) } ?? 0)
    }
}

struct WVoiceMemoExpanded: View {
    @ObservedObject private var vm = WVoiceMemos.shared
    @Environment(\.wPreview) private var preview

    var body: some View {
        WPopover("Voice Memos", symbol: "waveform.circle.fill", color: .red, subtitle: "\(vm.memos.count) recordings", accessory: {
            WCircleButton(symbol: "folder", size: 26, help: "Show in Finder") {
                try? FileManager.default.createDirectory(at: WVoiceMemos.folder, withIntermediateDirectories: true)
                NSWorkspace.shared.activateFileViewerSelecting([WVoiceMemos.folder])
            }
        }) {
            VStack(spacing: 12) {
                TimelineView(.periodic(from: .now, by: 0.25)) { tl in
                    HStack(spacing: 14) {
                        Button { vm.toggleRecording() } label: {
                            ZStack {
                                Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 3)
                                if vm.isRecording {
                                    RoundedRectangle(cornerRadius: 4).fill(Color.red).frame(width: 18, height: 18)
                                } else {
                                    Circle().fill(Color.red).padding(7)
                                }
                            }
                            .frame(width: 50, height: 50)
                        }
                        .buttonStyle(WPressStyle())
                        VStack(alignment: .leading, spacing: 4) {
                            Text(vm.isRecording ? WidgetFormat.clock(vm.recordingStart.map { tl.date.timeIntervalSince($0) } ?? 0) : "Ready")
                                .font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit()
                                .foregroundStyle(vm.isRecording ? .red : .primary)
                            WMeter(value: Double(vm.level), color: .red).frame(height: 5)
                        }
                    }
                }
                if vm.permissionDenied {
                    HStack {
                        Text("Microphone access is off for Hatch.").font(.system(size: 11)).foregroundStyle(.orange)
                        Spacer()
                        WPillButton(title: "Settings") { WSystem.openPrivacyPane("Privacy_Microphone") }
                    }
                }
                Divider()
                if vm.memos.isEmpty {
                    WPopoverMessage(symbol: "waveform", title: "No memos yet", message: "Recordings are saved as .m4a files in Music › Hatch Voice Memos.")
                } else {
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(vm.memos) { memo in
                                HStack(spacing: 8) {
                                    WCircleButton(symbol: vm.playing == memo.url ? "stop.fill" : "play.fill", size: 26,
                                                  tint: .red) { vm.togglePlay(memo) }
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(memo.date.formatted(date: .abbreviated, time: .shortened)).font(.system(size: 12, weight: .medium))
                                        Text(WidgetFormat.clock(memo.duration)).font(.system(size: 10.5)).foregroundStyle(.secondary).monospacedDigit()
                                    }
                                    Spacer()
                                    Button { vm.delete(memo) } label: {
                                        Image(systemName: "trash").font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 20, height: 20)
                                    }
                                    .buttonStyle(WPressStyle())
                                    .help("Move to Trash")
                                }
                                .padding(6)
                                .background(WRowCard(radius: 8))
                                .onDrag { NSItemProvider(contentsOf: memo.url) ?? NSItemProvider() }
                            }
                        }
                    }
                    .scrollIndicators(.never)
                }
            }
        }
        .onAppear { if !preview { vm.reload() } }
    }
}

// MARK: - Ambient sounds

/// Shared between the main thread and the realtime render thread. Plain value fields only.
private final class WNoiseBox: @unchecked Sendable {
    var generator: WidgetNoise
    var requestedKind: Int32
    var gain: Float = 0
    var targetGain: Float = 0

    init(kind: WidgetNoise.Kind, sampleRate: Double) {
        generator = WidgetNoise(kind: kind, sampleRate: sampleRate)
        requestedKind = Int32(WidgetNoise.Kind.allCases.firstIndex(of: kind) ?? 0)
    }
}

@MainActor
final class WAmbient: ObservableObject {
    static let shared = WAmbient()

    @Published private(set) var playing = false
    @Published private(set) var stopAt: Date?
    private var engine: AVAudioEngine?
    private var box: WNoiseBox?
    private var stopTimer: Timer?

    var kind: WidgetNoise.Kind { WidgetPrefs.current.ambientKind }

    func toggle() { playing ? stop() : play() }

    func play() {
        let prefs = WidgetPrefs.current
        if engine == nil { buildEngine(kind: prefs.ambientKind) }
        guard let engine, let box else { return }
        box.targetGain = Float(prefs.ambientVolume)
        if !engine.isRunning {
            do { try engine.start() } catch { Log.general.error("Ambient: \(error.localizedDescription)"); return }
        }
        playing = true
        scheduleSleep(minutes: prefs.ambientSleepMinutes)
    }

    func stop() {
        guard let box else { playing = false; return }
        box.targetGain = 0
        playing = false
        stopAt = nil
        stopTimer?.invalidate()
        // Let the fade-out finish, then release the audio hardware.
        stopTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { _ in
            MainActor.assumeIsolated {
                let me = WAmbient.shared
                guard !me.playing else { return }
                me.engine?.stop()
                me.engine = nil
                me.box = nil
            }
        }
    }

    func setKind(_ k: WidgetNoise.Kind) {
        WidgetPrefs.store.value.ambientKind = k
        box?.requestedKind = Int32(WidgetNoise.Kind.allCases.firstIndex(of: k) ?? 0)
        if !playing { play() }
    }

    /// Changes the sound without starting playback (Settings).
    func setKindQuietly(_ k: WidgetNoise.Kind) {
        WidgetPrefs.store.value.ambientKind = k
        box?.requestedKind = Int32(WidgetNoise.Kind.allCases.firstIndex(of: k) ?? 0)
    }

    func setVolume(_ v: Double) {
        WidgetPrefs.store.value.ambientVolume = v
        if playing { box?.targetGain = Float(v) }
    }

    func scheduleSleep(minutes: Double) {
        stopTimer?.invalidate()
        guard minutes > 0, playing else { stopAt = nil; return }
        stopAt = Date().addingTimeInterval(minutes * 60)
        stopTimer = Timer.scheduledTimer(withTimeInterval: minutes * 60, repeats: false) { _ in
            MainActor.assumeIsolated { WAmbient.shared.stop() }
        }
    }

    private func buildEngine(kind: WidgetNoise.Kind) {
        let engine = AVAudioEngine()
        let format = engine.outputNode.outputFormat(forBus: 0)
        let sampleRate = format.sampleRate > 0 ? format.sampleRate : 48_000
        let box = WNoiseBox(kind: kind, sampleRate: sampleRate)
        let kinds = WidgetNoise.Kind.allCases
        let monoFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)
        let node = AVAudioSourceNode(format: monoFormat!) { _, _, frameCount, bufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(bufferList)
            let wanted = Int(box.requestedKind)
            if wanted >= 0, wanted < kinds.count, kinds[wanted] != box.generator.kind {
                box.generator = WidgetNoise(kind: kinds[wanted], sampleRate: sampleRate)
            }
            let step: Float = 1 / Float(sampleRate * 0.4)   // ~0.4 s fades
            for frame in 0..<Int(frameCount) {
                if box.gain < box.targetGain { box.gain = min(box.targetGain, box.gain + step) }
                else if box.gain > box.targetGain { box.gain = max(box.targetGain, box.gain - step) }
                let sample = box.generator.next() * box.gain * box.gain
                for buffer in abl {
                    buffer.mData?.assumingMemoryBound(to: Float.self)[frame] = sample
                }
            }
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: monoFormat)
        self.engine = engine
        self.box = box
    }
}

struct WAmbientTile: View {
    let ctx: WidgetContext
    @ObservedObject private var amb = WAmbient.shared
    @ObservedObject private var prefs = WidgetPrefs.store

    var body: some View {
        let m = WM(ctx)
        let kind = prefs.value.ambientKind
        WTile(ctx, tint: amb.playing ? .teal : nil, padding: m.short * 0.1) {
            if m.isSmall {
                VStack(spacing: m.short * 0.04) {
                    Image(systemName: kind.symbol).font(m.font(0.32)).foregroundStyle(amb.playing ? Color.teal : Color.secondary)
                        .compatVariableColor(isActive: amb.playing)
                    Text(amb.playing ? kind.title : "Off").font(m.font(0.13, .semibold)).foregroundStyle(.secondary)
                }
            } else {
                m.axis(spacing: m.pad) {
                    Button { amb.toggle() } label: {
                        Image(systemName: amb.playing ? "pause.fill" : "play.fill")
                            .font(m.font(0.22)).foregroundStyle(.white)
                            .frame(width: m.short * 0.52, height: m.short * 0.52)
                            .background(Circle().fill(Color.teal.gradient))
                    }
                    .buttonStyle(WPressStyle())
                    VStack(alignment: m.horizontal ? .leading : .center, spacing: m.short * 0.05) {
                        HStack(spacing: 3) {
                            Image(systemName: kind.symbol)
                            Text(kind.title)
                        }
                        .font(m.font(0.15, .semibold))
                        if m.horizontal {
                            WSlider(value: prefs.value.ambientVolume, tint: .teal, thickness: m.short * 0.09) { amb.setVolume($0) }
                                .frame(height: m.short * 0.18)
                        } else {
                            Text("\(Int(prefs.value.ambientVolume * 100))%").font(m.font(0.13, .medium)).foregroundStyle(.secondary)
                        }
                    }
                    .lineLimit(1).minimumScaleFactor(0.6)
                }
            }
        }
        .wOnScroll { amb.setVolume(min(1, max(0, prefs.value.ambientVolume + Double($0) * 0.004))) }
    }
}

struct WAmbientExpanded: View {
    @ObservedObject private var amb = WAmbient.shared
    @ObservedObject private var prefs = WidgetPrefs.store

    var body: some View {
        WPopover("Ambient Sounds", symbol: "cloud.rain.fill", color: .teal, subtitle: "Generated live · no downloads") {
            VStack(spacing: 14) {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach(WidgetNoise.Kind.allCases) { k in
                        let selected = prefs.value.ambientKind == k
                        Button { amb.setKind(k) } label: {
                            VStack(spacing: 6) {
                                Image(systemName: k.symbol).font(.system(size: 22))
                                    .compatVariableColor(isActive: selected && amb.playing)
                                Text(k.title + (k == .rain ? "" : " noise")).font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundStyle(selected ? Color.white : Color.primary)
                            .frame(maxWidth: .infinity).frame(height: 66)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(selected ? AnyShapeStyle(Color.teal.gradient) : AnyShapeStyle(Color.primary.opacity(0.06))))
                        }
                        .buttonStyle(WPressStyle())
                    }
                }
                HStack(spacing: 10) {
                    WCircleButton(symbol: amb.playing ? "pause.fill" : "play.fill", size: 38, tint: .teal, filled: true) { amb.toggle() }
                    Image(systemName: "speaker.fill").font(.system(size: 10)).foregroundStyle(.secondary)
                    WSlider(value: prefs.value.ambientVolume, tint: .teal, thickness: 6) { amb.setVolume($0) }.frame(height: 16)
                    Image(systemName: "speaker.wave.3.fill").font(.system(size: 10)).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Sleep timer").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        ForEach([0.0, 15, 30, 60, 90], id: \.self) { mins in
                            let selected = prefs.value.ambientSleepMinutes == mins
                            Button {
                                prefs.value.ambientSleepMinutes = mins
                                amb.scheduleSleep(minutes: mins)
                            } label: {
                                Text(mins == 0 ? "Off" : "\(Int(mins))m").font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(selected ? Color.white : Color.primary)
                                    .padding(.horizontal, 10).padding(.vertical, 5)
                                    .background(Capsule().fill(selected ? AnyShapeStyle(Color.teal) : AnyShapeStyle(Color.primary.opacity(0.07))))
                            }
                            .buttonStyle(WPressStyle())
                        }
                    }
                    if let stopAt = amb.stopAt {
                        Text("Stops at \(WTime.short(stopAt, use24: prefs.value.use24Hour))").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
