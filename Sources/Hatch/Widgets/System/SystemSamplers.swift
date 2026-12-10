import AppKit
import Darwin
import IOKit
import IOKit.ps
import SwiftUI

// One shared sampler per data source. Each runs only while a widget using it is on screen,
// does its syscalls off the main thread, and publishes results on the main actor.

private func wAppendHistory(_ history: inout [Double], _ v: Double, max: Int = 60) {
    history.append(v)
    if history.count > max { history.removeFirst(history.count - max) }
}

// MARK: - CPU

enum WCPUReader {
    /// Per-core [user, system, idle, nice] tick counters.
    static func ticks() -> [[Double]] {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount) == KERN_SUCCESS,
              let info else { return [] }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }
        var out: [[Double]] = []
        for i in 0..<Int(cpuCount) {
            let base = Int(CPU_STATE_MAX) * i
            out.append([Double(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)])),
                        Double(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)])),
                        Double(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)])),
                        Double(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))])
        }
        return out
    }

    static func loadAverage() -> [Double] {
        var loads = [Double](repeating: 0, count: 3)
        return getloadavg(&loads, 3) == 3 ? loads : []
    }
}

@MainActor
final class WCPUSampler: WPollingSampler {
    static let shared = WCPUSampler()

    @Published private(set) var usage: Double = 0
    @Published private(set) var user: Double = 0
    @Published private(set) var system: Double = 0
    @Published private(set) var cores: [Double] = []
    @Published private(set) var history: [Double] = []
    @Published private(set) var loadAverage: [Double] = []
    private var previous: [[Double]] = []

    override var interval: TimeInterval { WidgetPrefs.current.systemInterval }

    override func poll() {
        Task.detached(priority: .utility) {
            let now = WCPUReader.ticks()
            let load = WCPUReader.loadAverage()
            await WCPUSampler.shared.apply(now, load: load)
        }
    }

    private func apply(_ now: [[Double]], load: [Double]) {
        defer { previous = now }
        loadAverage = load
        guard previous.count == now.count, !now.isEmpty else { return }
        var totalUser = 0.0, totalSys = 0.0, totalAll = 0.0
        var perCore: [Double] = []
        for (a, b) in zip(previous, now) {
            let d = zip(a, b).map { max(0, $1 - $0) }
            let all = d.reduce(0, +)
            let busy = d[0] + d[1] + d[3]
            perCore.append(all > 0 ? busy / all : 0)
            totalUser += d[0] + d[3]
            totalSys += d[1]
            totalAll += all
        }
        guard totalAll > 0 else { return }
        user = totalUser / totalAll
        system = totalSys / totalAll
        usage = user + system
        cores = perCore
        wAppendHistory(&history, usage)
    }
}

// MARK: - Memory

struct WMemoryInfo: Equatable {
    var total: Double = Double(ProcessInfo.processInfo.physicalMemory)
    var app: Double = 0
    var wired: Double = 0
    var compressed: Double = 0
    var cached: Double = 0
    var free: Double = 0
    var swapUsed: Double = 0
    /// 0…1, from the kernel's memory-pressure level when available.
    var pressure: Double = 0
    var used: Double { app + wired + compressed }
}

enum WMemoryReader {
    static func read() -> WMemoryInfo {
        var info = WMemoryInfo()
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let ok = withUnsafeMutablePointer(to: &stats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        if ok == KERN_SUCCESS {
            let page = Double(vm_kernel_page_size)
            info.app = Double(Int64(stats.internal_page_count) - Int64(stats.purgeable_count)) * page
            info.wired = Double(stats.wire_count) * page
            info.compressed = Double(stats.compressor_page_count) * page
            info.cached = Double(stats.external_page_count + stats.purgeable_count) * page
            info.free = Double(stats.free_count) * page
        }
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_level", &level, &size, nil, 0) == 0, level > 0 {
            info.pressure = Double(100 - level) / 100
        } else {
            info.pressure = info.total > 0 ? info.used / info.total : 0
        }
        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 { info.swapUsed = Double(swap.xsu_used) }
        return info
    }
}

@MainActor
final class WMemorySampler: WPollingSampler {
    static let shared = WMemorySampler()
    @Published private(set) var info = WMemoryInfo()
    @Published private(set) var history: [Double] = []

    override var interval: TimeInterval { max(2, WidgetPrefs.current.systemInterval) }

    override func poll() {
        Task.detached(priority: .utility) {
            let info = WMemoryReader.read()
            await MainActor.run {
                let me = WMemorySampler.shared
                me.info = info
                wAppendHistory(&me.history, info.pressure)
            }
        }
    }
}

// MARK: - Network

enum WNetworkReader {
    /// Total bytes in/out across non-loopback interfaces (64-bit counters via NET_RT_IFLIST2).
    static func totals() -> (inBytes: UInt64, outBytes: UInt64) {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var len = 0
        guard sysctl(&mib, 6, nil, &len, nil, 0) == 0, len > 0 else { return (0, 0) }
        var buf = [UInt8](repeating: 0, count: len)
        guard sysctl(&mib, 6, &buf, &len, nil, 0) == 0 else { return (0, 0) }
        var inB: UInt64 = 0, outB: UInt64 = 0
        buf.withUnsafeBytes { raw in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= len {
                let hdr = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                if Int32(hdr.ifm_type) == RTM_IFINFO2, offset + MemoryLayout<if_msghdr2>.size <= len {
                    let h2 = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    if h2.ifm_flags & IFF_LOOPBACK == 0 {
                        inB &+= h2.ifm_data.ifi_ibytes
                        outB &+= h2.ifm_data.ifi_obytes
                    }
                }
                guard hdr.ifm_msglen > 0 else { break }
                offset += Int(hdr.ifm_msglen)
            }
        }
        return (inB, outB)
    }

    /// Active IPv4 addresses by interface (e.g. ["en0": "192.168.1.20"]).
    static func addresses() -> [(String, String)] {
        var out: [(String, String)] = []
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return [] }
        defer { freeifaddrs(ifap) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            let flags = Int32(cur.pointee.ifa_flags)
            if let addr = cur.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
               flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    out.append((String(cString: cur.pointee.ifa_name), String(cString: host)))
                }
            }
            p = cur.pointee.ifa_next
        }
        return out
    }
}

@MainActor
final class WNetworkSampler: WPollingSampler {
    static let shared = WNetworkSampler()
    @Published private(set) var down: Double = 0     // bytes/s
    @Published private(set) var up: Double = 0
    @Published private(set) var downHistory: [Double] = []
    @Published private(set) var upHistory: [Double] = []
    @Published private(set) var sessionDown: Double = 0
    @Published private(set) var sessionUp: Double = 0
    @Published private(set) var addresses: [(String, String)] = []
    private var last: (UInt64, UInt64, Date)?

    override var interval: TimeInterval { WidgetPrefs.current.systemInterval }

    override func poll() {
        Task.detached(priority: .utility) {
            let t = WNetworkReader.totals()
            let addrs = WNetworkReader.addresses()
            await WNetworkSampler.shared.apply(t.inBytes, t.outBytes, addrs)
        }
    }

    private func apply(_ inB: UInt64, _ outB: UInt64, _ addrs: [(String, String)]) {
        let now = Date()
        addresses = addrs
        defer { last = (inB, outB, now) }
        guard let (pi, po, pt) = last else { return }
        let dt = max(0.1, now.timeIntervalSince(pt))
        let di = inB >= pi ? Double(inB - pi) : 0
        let dout = outB >= po ? Double(outB - po) : 0
        down = di / dt
        up = dout / dt
        sessionDown += di
        sessionUp += dout
        wAppendHistory(&downHistory, down)
        wAppendHistory(&upHistory, up)
    }

    override func end() {
        super.end()
        last = nil
    }
}

// MARK: - Storage

struct WVolumeInfo: Identifiable, Equatable {
    let url: URL
    let name: String
    let total: Double
    let available: Double
    let isRoot: Bool
    let ejectable: Bool
    var id: URL { url }
    var used: Double { max(0, total - available) }
    var fraction: Double { total > 0 ? used / total : 0 }
}

enum WStorageReader {
    static func volumes() -> [WVolumeInfo] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
                                      .volumeAvailableCapacityKey, .volumeIsRootFileSystemKey, .volumeIsEjectableKey,
                                      .volumeIsRemovableKey, .volumeIsInternalKey, .volumeIsBrowsableKey, .volumeIsLocalKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        var out: [WVolumeInfo] = []
        for url in urls {
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            let isRoot = v.volumeIsRootFileSystem ?? (url.path == "/")
            guard isRoot || (v.volumeIsBrowsable ?? true) else { continue }
            guard isRoot || v.volumeIsInternal == false || v.volumeIsEjectable == true || v.volumeIsRemovable == true else { continue }
            let total = Double(v.volumeTotalCapacity ?? 0)
            guard total > 0 else { continue }
            let important = v.volumeAvailableCapacityForImportantUsage.map(Double.init)
            let available = important.flatMap { $0 > 0 ? $0 : nil } ?? Double(v.volumeAvailableCapacity ?? 0)
            out.append(WVolumeInfo(url: url, name: isRoot ? (v.volumeName ?? "Macintosh HD") : (v.volumeName ?? url.lastPathComponent),
                                   total: total, available: available, isRoot: isRoot,
                                   ejectable: !isRoot && ((v.volumeIsEjectable ?? false) || (v.volumeIsRemovable ?? false) || v.volumeIsInternal == false)))
        }
        return out.sorted { ($0.isRoot ? 0 : 1, $0.name) < ($1.isRoot ? 0 : 1, $1.name) }
    }
}

@MainActor
final class WStorageSampler: WPollingSampler {
    static let shared = WStorageSampler()
    @Published private(set) var volumes: [WVolumeInfo] = []
    private var observers: [NSObjectProtocol] = []

    override var interval: TimeInterval { 30 }

    override func begin() {
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.poll() }
            })
        }
        super.begin()
    }

    override func end() {
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
        super.end()
    }

    override func poll() {
        Task.detached(priority: .utility) {
            let v = WStorageReader.volumes()
            await MainActor.run { WStorageSampler.shared.volumes = v }
        }
    }

    func eject(_ v: WVolumeInfo) {
        Task.detached(priority: .userInitiated) {
            try? NSWorkspace.shared.unmountAndEjectDevice(at: v.url)
            await MainActor.run { WStorageSampler.shared.poll() }
        }
    }
}

// MARK: - Battery

struct WBatteryDevice: Identifiable, Equatable {
    enum Kind: Equatable { case mac, mouse, keyboard, trackpad, headphones, other }
    let id: String
    let name: String
    let percent: Int
    let charging: Bool
    let kind: Kind
    var timeRemaining: Int? = nil   // minutes
    var onAC = false

    var symbol: String {
        switch kind {
        case .mac: return "laptopcomputer"
        case .mouse: return "magicmouse.fill"
        case .keyboard: return "keyboard.fill"
        case .trackpad: return "rectangle.and.hand.point.up.left.fill"
        case .headphones: return "headphones"
        case .other: return "dot.radiowaves.left.and.right"
        }
    }

    var batterySymbol: String {
        if charging { return "battery.100percent.bolt" }
        switch percent {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    var color: Color { charging ? .green : (percent <= 20 ? .red : (percent <= 35 ? .orange : .green)) }
}

enum WBatteryReader {
    static func internalBattery() -> (device: WBatteryDevice?, onAC: Bool) {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return (nil, true) }
        var onAC = true
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any] else { continue }
            guard (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            let cur = d[kIOPSCurrentCapacityKey] as? Int ?? 0
            let max = d[kIOPSMaxCapacityKey] as? Int ?? 100
            let state = d[kIOPSPowerSourceStateKey] as? String
            onAC = state == kIOPSACPowerValue
            let charging = d[kIOPSIsChargingKey] as? Bool ?? false
            let tte = d[kIOPSTimeToEmptyKey] as? Int ?? -1
            let ttf = d[kIOPSTimeToFullChargeKey] as? Int ?? -1
            let remaining = charging ? (ttf > 0 ? ttf : nil) : (!onAC && tte > 0 ? tte : nil)
            var dev = WBatteryDevice(id: "internal", name: Host.current().localizedName ?? "This Mac",
                                     percent: max > 0 ? Int((Double(cur) / Double(max) * 100).rounded()) : cur,
                                     charging: charging, kind: .mac, timeRemaining: remaining)
            dev.onAC = onAC
            return (dev, onAC)
        }
        return (nil, onAC)
    }

    /// Bluetooth HID accessories (Magic Mouse/Keyboard/Trackpad, many others) that report BatteryPercent.
    static func accessories() -> [WBatteryDevice] {
        var out: [WBatteryDevice] = []
        var seen = Set<String>()
        for className in ["AppleDeviceManagementHIDEventService", "IOBluetoothDevice"] {
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iterator) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(iterator) }
            var service = IOIteratorNext(iterator)
            while service != 0 {
                defer { IOObjectRelease(service); service = IOIteratorNext(iterator) }
                func prop(_ key: String) -> Any? {
                    IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
                }
                guard let percent = prop("BatteryPercent") as? Int else { continue }
                let name = (prop("Product") as? String) ?? (prop("Name") as? String) ?? "Accessory"
                let key = name + ((prop("DeviceAddress") as? String) ?? "")
                guard !seen.contains(key), !seen.contains(name) else { continue }
                seen.insert(key)
                seen.insert(name)
                let lower = name.lowercased()
                let kind: WBatteryDevice.Kind = lower.contains("mouse") ? .mouse : lower.contains("keyboard") ? .keyboard
                    : lower.contains("trackpad") ? .trackpad
                    : (lower.contains("airpods") || lower.contains("beats") || lower.contains("headphone")) ? .headphones : .other
                let flags = prop("BatteryStatusFlags") as? Int ?? 0
                out.append(WBatteryDevice(id: key, name: name, percent: max(0, min(100, percent)),
                                          charging: flags & 0x2 != 0, kind: kind))
            }
        }
        return out.sorted { $0.name < $1.name }
    }
}

@MainActor
final class WBatterySampler: WPollingSampler {
    static let shared = WBatterySampler()
    @Published private(set) var internalBattery: WBatteryDevice?
    @Published private(set) var onAC = true
    @Published private(set) var accessories: [WBatteryDevice] = []
    private var runLoopSource: CFRunLoopSource?

    override var interval: TimeInterval { 60 }

    var all: [WBatteryDevice] { (internalBattery.map { [$0] } ?? []) + accessories }

    override func begin() {
        // Power-source changes (plug/unplug, percentage) arrive immediately via IOKit.
        if let src = IOPSNotificationCreateRunLoopSource({ _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { WBatterySampler.shared.poll() } }
        }, nil)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
            runLoopSource = src
        }
        super.begin()
    }

    override func end() {
        if let src = runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .defaultMode) }
        runLoopSource = nil
        super.end()
    }

    override func poll() {
        Task.detached(priority: .utility) {
            let b = WBatteryReader.internalBattery()
            let acc = WBatteryReader.accessories()
            await MainActor.run {
                let me = WBatterySampler.shared
                me.internalBattery = b.device
                me.onAC = b.onAC
                me.accessories = acc
            }
        }
    }
}

// MARK: - Top processes

struct WProcessUsage: Identifiable, Equatable {
    let id: String          // bundle path or process name
    let name: String
    let cpu: Double         // fraction of one core (1.0 = 100%)
    let bundleURL: URL?
    let pids: [pid_t]
}

final class WProcessReader: @unchecked Sendable {
    private var previous: [pid_t: UInt64] = [:]
    private var lastSample: UInt64 = 0
    private var pathCache: [pid_t: String] = [:]

    /// CPU usage per app since the previous call (first call returns []).
    func sample() -> [WProcessUsage] {
        let count = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) / MemoryLayout<pid_t>.size + 32)
        let bytes = proc_listpids(UInt32(PROC_ALL_PIDS), 0, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        let n = Int(bytes) / MemoryLayout<pid_t>.size
        let now = mach_absolute_time()
        var current: [pid_t: UInt64] = [:]
        var groups: [String: (name: String, ticks: UInt64, url: URL?, pids: [pid_t])] = [:]
        for pid in pids.prefix(n) where pid > 0 {
            var info = proc_taskinfo()
            let size = Int32(MemoryLayout<proc_taskinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { continue }
            let total = info.pti_total_user &+ info.pti_total_system
            current[pid] = total
            guard let prev = previous[pid], total > prev else { continue }
            let delta = total - prev
            let (key, name, url) = identity(pid)
            var g = groups[key] ?? (name, 0, url, [])
            g.ticks &+= delta
            g.pids.append(pid)
            groups[key] = g
        }
        let elapsedTicks = lastSample > 0 ? now - lastSample : 0
        previous = current
        lastSample = now
        pathCache = pathCache.filter { current[$0.key] != nil }
        guard elapsedTicks > 0 else { return [] }
        // pti_total_* are in mach absolute time units, same as mach_absolute_time → ratio is unit-free.
        return groups.map { key, g in
            WProcessUsage(id: key, name: g.name, cpu: Double(g.ticks) / Double(elapsedTicks), bundleURL: g.url, pids: g.pids)
        }
        .sorted { $0.cpu > $1.cpu }
    }

    private func identity(_ pid: pid_t) -> (String, String, URL?) {
        let path: String
        if let p = pathCache[pid] { path = p } else {
            var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
            path = proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : ""
            pathCache[pid] = path
        }
        if let r = path.range(of: ".app/") {
            let bundle = String(path[..<r.lowerBound]) + ".app"
            let name = (bundle as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "")
            return (bundle, name, URL(fileURLWithPath: bundle))
        }
        var nameBuf = [CChar](repeating: 0, count: 256)
        proc_name(pid, &nameBuf, UInt32(nameBuf.count))
        let name = String(cString: nameBuf)
        let display = name.isEmpty ? (path as NSString).lastPathComponent : name
        return ("proc:" + display, display.isEmpty ? "pid \(pid)" : display, nil)
    }
}

@MainActor
final class WTopAppsSampler: WPollingSampler {
    static let shared = WTopAppsSampler()
    @Published private(set) var top: [WProcessUsage] = []
    private let reader = WProcessReader()
    private var busy = false
    private var iconCache: [String: NSImage] = [:]

    override var interval: TimeInterval { max(2, WidgetPrefs.current.systemInterval) }

    override func poll() {
        guard !busy else { return }
        busy = true
        let reader = reader
        Task.detached(priority: .utility) {
            let result = Array(reader.sample().prefix(12))
            await MainActor.run {
                let me = WTopAppsSampler.shared
                me.busy = false
                if !result.isEmpty { me.top = result }
            }
        }
    }

    func icon(_ p: WProcessUsage) -> NSImage {
        if let i = iconCache[p.id] { return i }
        let img: NSImage
        if let url = p.bundleURL {
            img = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            img = NSWorkspace.shared.icon(for: .unixExecutable)
        }
        iconCache[p.id] = img
        return img
    }

    func activate(_ p: WProcessUsage) {
        for pid in p.pids {
            if let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular {
                app.activate()
                return
            }
        }
        if let url = p.bundleURL { NSWorkspace.shared.open(url) }
    }
}

// MARK: - Thermal & uptime

@MainActor
final class WThermal: WSampler {
    static let shared = WThermal()
    @Published private(set) var state = ProcessInfo.processInfo.thermalState
    private var observer: NSObjectProtocol?

    override func begin() {
        state = ProcessInfo.processInfo.thermalState
        observer = NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil,
                                                          queue: .main) { _ in
            MainActor.assumeIsolated { WThermal.shared.state = ProcessInfo.processInfo.thermalState }
        }
    }

    override func end() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }
}

enum WUptime {
    static var bootDate: Date? {
        var tv = timeval()
        var size = MemoryLayout<timeval>.size
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&mib, 2, &tv, &size, nil, 0) == 0, tv.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1e6)
    }
}
