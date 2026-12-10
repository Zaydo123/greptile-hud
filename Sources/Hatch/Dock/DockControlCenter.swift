import AppKit
import CoreAudio
import SwiftUI

// MARK: - App index

struct DockAppIndexEntry: Identifiable, Hashable, Sendable {
    let name: String
    let path: String
    var id: String { path }
    var url: URL { URL(fileURLWithPath: path) }
}

/// Apps installed in the standard folders (scanned once in the background, refreshed on demand).
@MainActor
final class DockAppIndex: ObservableObject {
    static let shared = DockAppIndex()
    @Published private(set) var apps: [DockAppIndexEntry] = []
    private var lastScan = Date.distantPast
    private var scanning = false

    func refreshIfNeeded() {
        guard !scanning, Date().timeIntervalSince(lastScan) > 60 else { return }
        scanning = true
        DispatchQueue.global(qos: .userInitiated).async {
            let found = Self.scan()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.apps = found
                    self.lastScan = Date()
                    self.scanning = false
                }
            }
        }
    }

    nonisolated private static func scan() -> [DockAppIndexEntry] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let roots = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
                     home + "/Applications", "/System/Library/CoreServices/Finder.app"]
        var seen = Set<String>()
        var out: [DockAppIndexEntry] = []
        func add(_ path: String) {
            guard seen.insert(path).inserted else { return }
            var name = fm.displayName(atPath: path)
            if name.hasSuffix(".app") { name = String(name.dropLast(4)) }
            out.append(DockAppIndexEntry(name: name, path: path))
        }
        for root in roots {
            if root.hasSuffix(".app") {
                if fm.fileExists(atPath: root) { add(root) }
                continue
            }
            guard let items = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for item in items where !item.hasPrefix(".") {
                let path = (root as NSString).appendingPathComponent(item)
                if item.hasSuffix(".app") {
                    add(path)
                } else if root == "/Applications" || root == home + "/Applications" {
                    // One level of sub-folders (e.g. "/Applications/Microsoft Office").
                    var isDir: ObjCBool = false
                    guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue, item != "Utilities" else { continue }
                    for sub in (try? fm.contentsOfDirectory(atPath: path)) ?? [] where sub.hasSuffix(".app") {
                        add((path as NSString).appendingPathComponent(sub))
                    }
                }
            }
        }
        return out.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func search(_ query: String) -> [DockAppIndexEntry] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        return apps.compactMap { a in FuzzyMatch.score(q, in: a.name).map { (a, $0) } }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.name < $1.0.name }
            .prefix(8)
            .map(\.0)
    }
}

// MARK: - Audio

struct DockAudioDevice: Identifiable, Hashable {
    let id: AudioDeviceID
    let name: String
}

/// Default output device, its volume and mute state via CoreAudio.
enum DockAudio {
    private static let system = AudioObjectID(kAudioObjectSystemObject)

    private static func address(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                                element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func outputDevices() -> [DockAudioDevice] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.filter(hasOutput).map { DockAudioDevice(id: $0, name: name(of: $0)) }
    }

    private static func hasOutput(_ id: AudioDeviceID) -> Bool {
        var addr = address(kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeOutput)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr && size > 0
    }

    static func name(of id: AudioDeviceID) -> String {
        var addr = address(kAudioObjectPropertyName)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &name) == noErr, let name else { return "Output \(id)" }
        return name.takeRetainedValue() as String
    }

    static var defaultOutput: AudioDeviceID {
        get {
            var addr = address(kAudioHardwarePropertyDefaultOutputDevice)
            var id = AudioDeviceID(0)
            var size = UInt32(MemoryLayout<AudioDeviceID>.size)
            AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &id)
            return id
        }
        set {
            var addr = address(kAudioHardwarePropertyDefaultOutputDevice)
            var id = newValue
            AudioObjectSetPropertyData(system, &addr, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &id)
        }
    }

    private static func scalar(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector, element: UInt32) -> Float32? {
        var addr = address(selector, scope: kAudioDevicePropertyScopeOutput, element: element)
        guard AudioObjectHasProperty(device, &addr) else { return nil }
        var value = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func isSettable(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector, element: UInt32) -> Bool {
        var addr = address(selector, scope: kAudioDevicePropertyScopeOutput, element: element)
        guard AudioObjectHasProperty(device, &addr) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(device, &addr, &settable) == noErr && settable.boolValue
    }

    /// Volume 0...1, from the main element or the average of the first two channels. Nil if fixed.
    static func volume(_ device: AudioDeviceID) -> Float? {
        if let v = scalar(device, kAudioDevicePropertyVolumeScalar, element: kAudioObjectPropertyElementMain) { return v }
        let channels = [UInt32(1), 2].compactMap { scalar(device, kAudioDevicePropertyVolumeScalar, element: $0) }
        return channels.isEmpty ? nil : channels.reduce(0, +) / Float(channels.count)
    }

    static func setVolume(_ device: AudioDeviceID, _ v: Float) {
        var value = Float32(min(max(v, 0), 1))
        let size = UInt32(MemoryLayout<Float32>.size)
        if isSettable(device, kAudioDevicePropertyVolumeScalar, element: kAudioObjectPropertyElementMain) {
            var addr = address(kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeOutput)
            AudioObjectSetPropertyData(device, &addr, 0, nil, size, &value)
            return
        }
        for ch in [UInt32(1), 2] where isSettable(device, kAudioDevicePropertyVolumeScalar, element: ch) {
            var addr = address(kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeOutput, element: ch)
            AudioObjectSetPropertyData(device, &addr, 0, nil, size, &value)
        }
    }

    static func isMuted(_ device: AudioDeviceID) -> Bool? {
        var addr = address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput)
        guard AudioObjectHasProperty(device, &addr) else { return nil }
        var value = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &value) == noErr ? value != 0 : nil
    }

    static func setMuted(_ device: AudioDeviceID, _ muted: Bool) {
        var addr = address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput)
        guard AudioObjectHasProperty(device, &addr) else { return }
        var value = UInt32(muted ? 1 : 0)
        AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    }
}

@MainActor
final class DockAudioModel: ObservableObject {
    @Published var devices: [DockAudioDevice] = []
    @Published var current: AudioDeviceID = 0
    @Published var volume: Double = 0
    @Published var hasVolume = false
    @Published var muted = false
    @Published var hasMute = false

    func refresh() {
        let devs = DockAudio.outputDevices()
        if devs != devices { devices = devs }
        let cur = DockAudio.defaultOutput
        if cur != current { current = cur }
        let v = DockAudio.volume(cur)
        hasVolume = v != nil
        if let v, abs(Double(v) - volume) > 0.005 { volume = Double(v) }
        let m = DockAudio.isMuted(cur)
        hasMute = m != nil
        if let m, m != muted { muted = m }
    }

    func setVolume(_ v: Double) {
        volume = v
        DockAudio.setVolume(current, Float(v))
        if muted && v > 0 { setMuted(false) }
    }

    func setMuted(_ m: Bool) {
        muted = m
        DockAudio.setMuted(current, m)
    }

    func select(_ id: AudioDeviceID) {
        DockAudio.defaultOutput = id
        refresh()
    }
}

// MARK: - Power

@MainActor
enum DockPower {
    static func sleep() { run("/usr/bin/pmset", ["sleepnow"]) }

    static func lock() {
        typealias LockFn = @convention(c) () -> Void
        if let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
           let sym = dlsym(handle, "SACLockScreenImmediate") {
            unsafeBitCast(sym, to: LockFn.self)()
            return
        }
        run("/usr/bin/pmset", ["displaysleepnow"])
    }

    static func restart() {
        guard confirm("Are you sure you want to restart your computer now?", button: "Restart") else { return }
        DockScript.run("tell application \"System Events\" to restart")
    }

    static func shutDown() {
        guard confirm("Are you sure you want to shut down your computer now?", button: "Shut Down") else { return }
        DockScript.run("tell application \"System Events\" to shut down")
    }

    private static func confirm(_ message: String, button: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = "Apps will be asked to quit; unsaved changes may prompt you first."
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runAboveHUD() == .alertFirstButtonReturn
    }

    private static func run(_ tool: String, _ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        try? p.run()
    }
}

// MARK: - View

/// Opened from the profile button at the end of the dock.
struct DockControlCenterView: View {
    let profileID: UUID?
    let screenID: String

    @ObservedObject private var index = DockAppIndex.shared
    @ObservedObject private var store = DockStores.profiles
    @ObservedObject private var manager = DockProfileManager.shared
    @StateObject private var audio = DockAudioModel()
    @State private var query = ""
    @State private var selection = 0
    @State private var runningApps: [NSRunningApplication] = []
    @FocusState private var searchFocused: Bool
    @Environment(\.dockPopoverClose) private var close

    private let refresh = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    private var profile: DockProfile? { manager.profile(profileID) ?? manager.activeProfile }

    var body: some View {
        let results = index.search(query)
        VStack(alignment: .leading, spacing: 14) {
            searchField(results)
            if !query.isEmpty {
                searchResults(results)
            } else {
                pinnedGrid
                profilesSection
                soundSection
                runningSection
                powerSection
            }
        }
        .frame(width: 380)
        .onAppear {
            index.refreshIfNeeded()
            audio.refresh()
            runningApps = WindowManager.regularApps()
            DispatchQueue.main.async { searchFocused = true }
        }
        .onReceive(refresh) { _ in
            audio.refresh()
            runningApps = WindowManager.regularApps()
        }
    }

    // MARK: Search

    private func searchField(_ results: [DockAppIndexEntry]) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search apps", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .focused($searchFocused)
                .compatOnChange(of: query) { _, _ in selection = 0 }
                .onSubmit { if results.indices.contains(selection) { launch(results[selection].url) } }
                .compatArrowKeys(up: { if !results.isEmpty { selection = (selection - 1 + results.count) % results.count } },
                                 down: { if !results.isEmpty { selection = (selection + 1) % results.count } })
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.07)))
    }

    @ViewBuilder private func searchResults(_ results: [DockAppIndexEntry]) -> some View {
        if results.isEmpty {
            Text(index.apps.isEmpty ? "Looking for apps…" : "No apps match “\(query)”")
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 50)
        } else {
            VStack(spacing: 2) {
                ForEach(Array(results.enumerated()), id: \.element.id) { i, app in
                    HStack(spacing: 10) {
                        Image(nsImage: DockIcons.file(app.path)).resizable().frame(width: 28, height: 28)
                        Text(app.name).lineLimit(1)
                        Spacer()
                        if i == selection { Text("↩").foregroundStyle(.secondary) }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(i == selection ? Color.accentColor.opacity(0.22) : .clear))
                    .contentShape(Rectangle())
                    .onTapGesture { launch(app.url) }
                    .onHover { if $0 { selection = i } }
                }
            }
        }
    }

    // MARK: Sections

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CardBackground(selected: false, cornerRadius: 12))
    }

    @ViewBuilder private var pinnedGrid: some View {
        let apps = (profile?.items ?? []).compactMap(\.appRef)
        if !apps.isEmpty {
            section("Pinned") {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(48), spacing: 8), count: 6), spacing: 8) {
                    ForEach(apps.prefix(18), id: \.self) { ref in
                        let running = ref.runningApp(in: runningApps)
                        Button {
                            if let running { close(); WindowManager.shared.activate(running) } else if let url = ref.url { launch(url) }
                        } label: {
                            Image(nsImage: DockIcons.app(ref, running: running)).resizable().interpolation(.high)
                                .frame(width: 40, height: 40)
                        }
                        .buttonStyle(DockTileButtonStyle())
                        .help(ref.name)
                    }
                }
            }
        }
    }

    private var profilesSection: some View {
        section("Profiles") {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(manager.profiles) { p in
                        let active = p.id == (profile?.id)
                        Button { manager.activate(p.id) } label: {
                            HStack(spacing: 5) {
                                Image(systemName: p.symbol)
                                Text(p.name).lineLimit(1)
                            }
                            .font(.callout.weight(active ? .semibold : .regular))
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Capsule().fill(active ? Appearance.current.highlightColor.opacity(0.85) : Color.primary.opacity(0.08)))
                            .foregroundStyle(active ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                        .help(p.shortcut.map { "\(p.name) (\($0.display))" } ?? p.name)
                    }
                    Button { close(); SettingsWindowController.shared.show(pane: "dock-profiles") } label: {
                        Image(systemName: "plus").padding(6).background(Circle().fill(Color.primary.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    .help("Edit profiles")
                }
            }
            if DockStores.settings.value.displays[screenID]?.profileID != nil {
                Text("This display is pinned to a profile in Settings › Profiles.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var soundSection: some View {
        section("Sound") {
            HStack(spacing: 8) {
                Button { audio.setMuted(!audio.muted) } label: {
                    Image(systemName: audio.muted || audio.volume == 0 ? "speaker.slash.fill" : volumeSymbol)
                        .frame(width: 20)
                }
                .buttonStyle(.plain)
                .disabled(!audio.hasMute)
                .help(audio.muted ? "Unmute" : "Mute")
                Slider(value: Binding(get: { audio.volume }, set: { audio.setVolume($0) }), in: 0...1)
                    .disabled(!audio.hasVolume)
                Text("\(Int((audio.muted ? 0 : audio.volume) * 100))%")
                    .monospacedDigit().foregroundStyle(.secondary).frame(width: 38, alignment: .trailing)
            }
            if audio.devices.count > 1 {
                Picker("Output", selection: Binding(get: { audio.current }, set: { audio.select($0) })) {
                    ForEach(audio.devices) { d in Text(d.name).tag(d.id) }
                }
                .pickerStyle(.menu)
            } else if let d = audio.devices.first {
                Text(d.name).font(.caption).foregroundStyle(.secondary)
            }
            if !audio.hasVolume {
                Text("This output's volume can't be changed here.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var volumeSymbol: String {
        audio.volume < 0.34 ? "speaker.wave.1.fill" : audio.volume < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }

    private var runningSection: some View {
        section("Running") {
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(runningApps, id: \.processIdentifier) { app in
                        DockRunningAppRow(app: app) { runningApps.removeAll { $0 == app } }
                    }
                }
            }
            .frame(height: min(CGFloat(max(runningApps.count, 1)) * 32, 192))
        }
    }

    private var powerSection: some View {
        HStack(spacing: 8) {
            powerButton("Sleep", "moon.fill") { close(); DockPower.sleep() }
            powerButton("Lock", "lock.fill") { close(); DockPower.lock() }
            powerButton("Restart", "arrow.clockwise") { close(); DockPower.restart() }
            powerButton("Shut Down", "power") { close(); DockPower.shutDown() }
        }
    }

    private func powerButton(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 15, weight: .semibold))
                Text(title).font(.caption)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(CardBackground(selected: false, cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func launch(_ url: URL) {
        close()
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config)
    }
}

private struct DockRunningAppRow: View {
    let app: NSRunningApplication
    let onQuit: () -> Void
    @State private var hovering = false
    @Environment(\.dockPopoverClose) private var close

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: app.icon ?? NSImage()).resizable().frame(width: 22, height: 22)
            Text(app.localizedName ?? "App").lineLimit(1)
            Spacer()
            Button {
                if NSEvent.modifierFlags.contains(.option) { app.forceTerminate() } else { app.terminate() }
                onQuit()
            } label: {
                Image(systemName: "xmark.circle.fill").symbolRenderingMode(.hierarchical)
            }
            .buttonStyle(.plain)
            .opacity(hovering ? 1 : 0.45)
            .help("Quit (⌥ to force quit)")
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(hovering ? 0.07 : 0)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { close(); WindowManager.shared.activate(app) }
    }
}
