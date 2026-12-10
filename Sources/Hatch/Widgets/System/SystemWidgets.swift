import AppKit
import SwiftUI

@MainActor
enum WSystemWidgets {
    static func register() {
        wRegister("system.cpu", "CPU", WCat.system, symbol: "cpu",
                  summary: "Processor load with a live history graph.",
                  sizes: [.small, .wide, .large], view: { WCPUTile(ctx: $0) }, expanded: { _ in WCPUExpanded() })
        wRegister("system.memory", "Memory", WCat.system, symbol: "memorychip",
                  summary: "Memory pressure and how much RAM is in use.",
                  sizes: [.small, .wide], view: { WMemoryTile(ctx: $0) }, expanded: { _ in WMemoryExpanded() })
        wRegister("system.network", "Network", WCat.system, symbol: "arrow.up.arrow.down",
                  summary: "Live download and upload speed.",
                  sizes: [.small, .wide, .large], view: { WNetworkTile(ctx: $0) }, expanded: { _ in WNetworkExpanded() })
        wRegister("system.storage", "Storage", WCat.system, symbol: "internaldrive.fill",
                  summary: "Free space on your startup disk and external drives.",
                  sizes: [.small, .wide, .large], view: { WStorageTile(ctx: $0) }, expanded: { _ in WStorageExpanded() })
        wRegister("system.battery", "Battery", WCat.system, symbol: "battery.75percent",
                  summary: "Mac battery plus Bluetooth accessories like Magic Mouse and Keyboard.",
                  sizes: [.small, .wide, .large], view: { WBatteryTile(ctx: $0) }, expanded: { _ in WBatteryExpanded() })
        wRegister("system.topapps", "Top Apps", WCat.system, symbol: "chart.bar.fill",
                  summary: "Which apps are using the most CPU right now.",
                  sizes: [.small, .wide, .large], defaultSize: .wide,
                  view: { WTopAppsTile(ctx: $0) }, expanded: { _ in WTopAppsExpanded() })
        wRegister("system.thermal", "Thermal State", WCat.system, symbol: "thermometer.medium",
                  summary: "Whether your Mac is running hot and may be throttling.",
                  sizes: [.small, .wide], view: { WThermalTile(ctx: $0) })
        wRegister("system.uptime", "Uptime", WCat.system, symbol: "power",
                  summary: "Time since your Mac last started.",
                  sizes: [.small, .wide], view: { WUptimeTile(ctx: $0) })
    }
}

private func pct(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }

/// Ring + value used by several monitors in the small size.
struct WGauge: View {
    let m: WM
    let value: Double
    let color: Color
    let symbol: String
    var label: String? = nil

    var body: some View {
        ZStack {
            WRing(progress: value, color: color, lineWidth: m.short * 0.075)
            VStack(spacing: 0) {
                Image(systemName: symbol).font(.system(size: m.short * 0.13, weight: .semibold)).foregroundStyle(.secondary)
                Text(label ?? pct(value)).font(m.font(0.2, .bold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
            }
            .padding(m.short * 0.12)
        }
    }
}

/// Header label + value used in wide/large monitors.
struct WStatLabel: View {
    let m: WM
    let title: String
    let value: String
    var color: Color = .primary
    var alignment: HorizontalAlignment = .leading

    var body: some View {
        VStack(alignment: alignment, spacing: 0) {
            Text(title.uppercased()).font(m.font(0.12, .bold)).foregroundStyle(.secondary)
            Text(value).font(m.font(0.24, .semibold)).monospacedDigit().foregroundStyle(color)
        }
        .lineLimit(1).minimumScaleFactor(0.5)
    }
}

// MARK: - CPU

struct WCPUTile: View {
    let ctx: WidgetContext
    @ObservedObject private var cpu = WCPUSampler.shared

    var body: some View {
        let m = WM(ctx)
        WTile(ctx, padding: m.short * 0.1) {
            if m.isSmall {
                WGauge(m: m, value: cpu.usage, color: .wLoad(cpu.usage), symbol: "cpu")
            } else if m.horizontal {
                HStack(spacing: m.pad) {
                    WStatLabel(m: m, title: "CPU", value: pct(cpu.usage), color: .wLoad(cpu.usage))
                        .frame(width: m.short * 0.62, alignment: .leading)
                    WSparkline(values: cpu.history, color: .blue)
                    if m.isLarge {
                        coreBars(m: m).frame(width: m.short * 1.4)
                    }
                }
            } else {
                VStack(spacing: m.pad) {
                    WStatLabel(m: m, title: "CPU", value: pct(cpu.usage), color: .wLoad(cpu.usage), alignment: .center)
                    WSparkline(values: cpu.history, color: .blue)
                    if m.isLarge { coreBars(m: m).frame(height: m.short * 0.9) }
                }
            }
        }
        .wSubscribe(cpu)
    }

    private func coreBars(m: WM) -> some View {
        HStack(alignment: .bottom, spacing: 1.5) {
            ForEach(Array(cpu.cores.enumerated()), id: \.offset) { _, v in
                WMeter(value: v, color: .wLoad(v), vertical: true)
            }
        }
    }
}

struct WCPUExpanded: View {
    @ObservedObject private var cpu = WCPUSampler.shared
    @ObservedObject private var top = WTopAppsSampler.shared

    var body: some View {
        WPopover("CPU", symbol: "cpu", color: .blue, subtitle: "\(cpu.cores.count) cores") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 18) {
                    stat("Total", pct(cpu.usage), .wLoad(cpu.usage))
                    stat("User", pct(cpu.user), .blue)
                    stat("System", pct(cpu.system), .red)
                    if cpu.loadAverage.count == 3 { stat("Load", String(format: "%.2f", cpu.loadAverage[0]), .primary) }
                }
                WSparkline(values: cpu.history, color: .blue, lineWidth: 2)
                    .frame(height: 54)
                    .padding(8).background(WRowCard())
                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(Array(cpu.cores.enumerated()), id: \.offset) { _, v in
                        WMeter(value: v, color: .wLoad(v), vertical: true).frame(maxWidth: 8)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 30)
                Text("TOP PROCESSES").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                VStack(spacing: 0) {
                    ForEach(top.top.prefix(3)) { WProcessRow(p: $0) }
                }
            }
        }
        .wSubscribe(cpu, top)
    }

    private func stat(_ t: String, _ v: String, _ c: Color) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(t).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            Text(v).font(.system(size: 17, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(c)
        }
    }
}

struct WProcessRow: View {
    let p: WProcessUsage
    @ObservedObject private var top = WTopAppsSampler.shared

    var body: some View {
        Button { top.activate(p) } label: {
            HStack(spacing: 8) {
                Image(nsImage: top.icon(p)).resizable().frame(width: 18, height: 18)
                Text(p.name).font(.system(size: 12)).lineLimit(1)
                Spacer()
                WMeter(value: min(1, p.cpu), color: .wLoad(min(1, p.cpu / 2))).frame(width: 50, height: 4)
                Text(String(format: "%.0f%%", p.cpu * 100)).font(.system(size: 11, weight: .medium)).monospacedDigit()
                    .frame(width: 38, alignment: .trailing)
            }
            .padding(.vertical, 3).padding(.horizontal, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(WPressStyle())
    }
}

// MARK: - Memory

struct WMemoryTile: View {
    let ctx: WidgetContext
    @ObservedObject private var mem = WMemorySampler.shared

    var body: some View {
        let m = WM(ctx)
        let i = mem.info
        WTile(ctx, padding: m.short * 0.1) {
            if m.isSmall {
                WGauge(m: m, value: i.pressure, color: .wLoad(i.pressure), symbol: "memorychip")
            } else {
                m.axis(spacing: m.pad) {
                    WGauge(m: m, value: i.pressure, color: .wLoad(i.pressure), symbol: "memorychip")
                        .frame(width: m.short * 0.82, height: m.short * 0.82)
                    VStack(alignment: m.horizontal ? .leading : .center, spacing: 1) {
                        Text("MEMORY").font(m.font(0.12, .bold)).foregroundStyle(.secondary)
                        Text(WidgetFormat.bytes(i.used)).font(m.font(0.22, .semibold)).monospacedDigit()
                        Text("of " + WidgetFormat.bytes(i.total)).font(m.font(0.13, .medium)).foregroundStyle(.secondary)
                    }
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .frame(maxWidth: .infinity, alignment: m.horizontal ? .leading : .center)
                }
            }
        }
        .wSubscribe(mem)
    }
}

struct WMemoryExpanded: View {
    @ObservedObject private var mem = WMemorySampler.shared

    var body: some View {
        let i = mem.info
        WPopover("Memory", symbol: "memorychip", color: .green, subtitle: WidgetFormat.bytes(i.total) + " installed") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Pressure").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                        Text(pct(i.pressure)).font(.system(size: 26, weight: .semibold, design: .rounded)).foregroundStyle(Color.wLoad(i.pressure))
                    }
                    Spacer()
                    WSparkline(values: mem.history, color: .wLoad(i.pressure), lineWidth: 2).frame(width: 150, height: 44)
                }
                GeometryReader { geo in
                    HStack(spacing: 1) {
                        seg(i.app, i.total, .blue, geo.size.width)
                        seg(i.wired, i.total, .orange, geo.size.width)
                        seg(i.compressed, i.total, .purple, geo.size.width)
                        seg(i.cached, i.total, .gray, geo.size.width)
                        Spacer(minLength: 0)
                    }
                }
                .frame(height: 12)
                .background(Capsule().fill(Color.primary.opacity(0.08)))
                .clipShape(Capsule())
                VStack(spacing: 6) {
                    row("App memory", i.app, .blue)
                    row("Wired", i.wired, .orange)
                    row("Compressed", i.compressed, .purple)
                    row("Cached files", i.cached, .gray)
                    row("Swap used", i.swapUsed, .red)
                }
                .padding(10).background(WRowCard())
            }
        }
        .wSubscribe(mem)
    }

    private func seg(_ v: Double, _ total: Double, _ c: Color, _ width: CGFloat) -> some View {
        Rectangle().fill(c).frame(width: max(0, width * CGFloat(total > 0 ? v / total : 0)))
    }

    private func row(_ t: String, _ v: Double, _ c: Color) -> some View {
        HStack {
            Circle().fill(c).frame(width: 8, height: 8)
            Text(t).font(.system(size: 12))
            Spacer()
            Text(WidgetFormat.bytes(v)).font(.system(size: 12, weight: .medium)).monospacedDigit()
        }
    }
}

// MARK: - Network

struct WNetworkTile: View {
    let ctx: WidgetContext
    @ObservedObject private var net = WNetworkSampler.shared

    var body: some View {
        let m = WM(ctx)
        WTile(ctx, padding: m.short * 0.1) {
            if m.isSmall {
                VStack(alignment: .leading, spacing: m.short * 0.06) {
                    rate("arrow.down", net.down, .blue, m: m)
                    rate("arrow.up", net.up, .pink, m: m)
                }
            } else {
                m.axis(spacing: m.pad) {
                    VStack(alignment: .leading, spacing: m.short * 0.08) {
                        rate("arrow.down", net.down, .blue, m: m)
                        rate("arrow.up", net.up, .pink, m: m)
                    }
                    .frame(width: m.horizontal ? m.short * 1.05 : nil, alignment: .leading)
                    ZStack {
                        WSparkline(values: net.downHistory, color: .blue, maxValue: 1, lineWidth: 1.2)
                        if m.isLarge || !m.horizontal {
                            WSparkline(values: net.upHistory, color: .pink, maxValue: max(1, net.downHistory.max() ?? 1), lineWidth: 1)
                                .opacity(0.8)
                        }
                    }
                }
            }
        }
        .wSubscribe(net)
    }

    private func rate(_ symbol: String, _ v: Double, _ c: Color, m: WM) -> some View {
        HStack(spacing: m.short * 0.04) {
            Image(systemName: symbol).font(.system(size: m.short * 0.13, weight: .heavy)).foregroundStyle(c)
            Text(WidgetFormat.rate(v)).font(m.font(m.isSmall ? 0.15 : 0.16, .semibold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.5)
        }
    }
}

struct WNetworkExpanded: View {
    @ObservedObject private var net = WNetworkSampler.shared

    var body: some View {
        WPopover("Network", symbol: "arrow.up.arrow.down", color: .blue) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 24) {
                    big("Download", net.down, .blue, "arrow.down")
                    big("Upload", net.up, .pink, "arrow.up")
                }
                ZStack {
                    WSparkline(values: net.downHistory, color: .blue, maxValue: 1, lineWidth: 2)
                    WSparkline(values: net.upHistory, color: .pink, maxValue: max(1, net.downHistory.max() ?? 1), lineWidth: 1.5)
                }
                .frame(height: 80).padding(8).background(WRowCard())
                VStack(spacing: 6) {
                    HStack { Text("Received since shown"); Spacer(); Text(WidgetFormat.bytes(net.sessionDown)).monospacedDigit() }
                    HStack { Text("Sent since shown"); Spacer(); Text(WidgetFormat.bytes(net.sessionUp)).monospacedDigit() }
                    ForEach(net.addresses, id: \.0) { a in
                        HStack { Text(a.0).foregroundStyle(.secondary); Spacer(); Text(a.1).monospacedDigit().textSelection(.enabled) }
                    }
                }
                .font(.system(size: 12))
                .padding(10).background(WRowCard())
            }
        }
        .wSubscribe(net)
    }

    private func big(_ t: String, _ v: Double, _ c: Color, _ s: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Label(t, systemImage: s).font(.system(size: 10, weight: .semibold)).foregroundStyle(c)
            Text(WidgetFormat.rate(v)).font(.system(size: 20, weight: .semibold, design: .rounded)).monospacedDigit()
        }
    }
}

// MARK: - Storage

struct WStorageTile: View {
    let ctx: WidgetContext
    @ObservedObject private var st = WStorageSampler.shared

    var body: some View {
        let m = WM(ctx)
        let vols = st.volumes
        WTile(ctx, padding: m.short * 0.1) {
            if let root = vols.first {
                if m.isSmall {
                    WGauge(m: m, value: root.fraction, color: .wLoad(root.fraction), symbol: "internaldrive",
                           label: shortBytes(root.available))
                } else {
                    let shown = Array(vols.prefix(m.isLarge ? 3 : 1))
                    m.axis(spacing: m.pad) {
                        ForEach(shown) { v in
                            VStack(alignment: .leading, spacing: m.short * 0.05) {
                                HStack(spacing: 3) {
                                    Image(systemName: v.isRoot ? "internaldrive.fill" : "externaldrive.fill").foregroundStyle(.secondary)
                                    Text(v.name).lineLimit(1)
                                }
                                .font(m.font(0.13, .semibold))
                                Text(WidgetFormat.bytes(v.available) + " free").font(m.font(0.19, .semibold)).monospacedDigit()
                                    .lineLimit(1).minimumScaleFactor(0.5)
                                WMeter(value: v.fraction, color: .wLoad(v.fraction)).frame(height: m.short * 0.09)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                }
            } else {
                WTileMessage(m: m, symbol: "internaldrive", text: "Reading…")
            }
        }
        .wSubscribe(st)
    }

    private func shortBytes(_ v: Double) -> String {
        WidgetFormat.bytes(v).replacingOccurrences(of: " ", with: "")
    }
}

struct WStorageExpanded: View {
    @ObservedObject private var st = WStorageSampler.shared

    var body: some View {
        WPopover("Storage", symbol: "internaldrive.fill", color: .gray, subtitle: "\(st.volumes.count) volumes", scroll: true) {
            VStack(spacing: 8) {
                ForEach(st.volumes) { v in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: v.url.path)).resizable().frame(width: 26, height: 26)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(v.name).font(.system(size: 13, weight: .semibold))
                                Text("\(WidgetFormat.bytes(v.available)) free of \(WidgetFormat.bytes(v.total))")
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if v.ejectable {
                                WCircleButton(symbol: "eject.fill", size: 24, help: "Eject") { st.eject(v) }
                            }
                            WCircleButton(symbol: "folder", size: 24, help: "Open") { NSWorkspace.shared.open(v.url) }
                        }
                        WMeter(value: v.fraction, color: .wLoad(v.fraction)).frame(height: 8)
                    }
                    .padding(10).background(WRowCard())
                }
            }
        }
        .wSubscribe(st)
    }
}

// MARK: - Battery

struct WBatteryRing: View {
    let m: WM
    let d: WBatteryDevice
    var size: CGFloat

    var body: some View {
        ZStack {
            WRing(progress: Double(d.percent) / 100, color: d.color, lineWidth: size * 0.09)
            VStack(spacing: 0) {
                Image(systemName: d.charging ? "bolt.fill" : d.symbol)
                    .font(.system(size: size * 0.2, weight: .semibold)).foregroundStyle(d.charging ? Color.green : Color.secondary)
                Text("\(d.percent)%").font(.system(size: size * 0.22, weight: .bold, design: .rounded)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.5)
            }
            .padding(size * 0.14)
        }
        .frame(width: size, height: size)
    }
}

struct WBatteryTile: View {
    let ctx: WidgetContext
    @ObservedObject private var bat = WBatterySampler.shared
    @Environment(\.wPreview) private var preview

    var body: some View {
        let m = WM(ctx)
        let devices = bat.all
        WTile(ctx, padding: m.short * 0.09) {
            if devices.isEmpty {
                VStack(spacing: m.short * 0.04) {
                    Image(systemName: "powerplug.fill").font(m.font(0.3)).foregroundStyle(.green)
                    if !m.isSmall || m.short >= 60 { Text("Power adapter").font(m.font(0.12, .medium)).foregroundStyle(.secondary) }
                }
            } else if m.isSmall {
                WBatteryRing(m: m, d: devices[0], size: m.short * 0.84)
            } else {
                let count = m.isLarge ? 4 : 2
                m.axis(spacing: m.pad * 0.8) {
                    ForEach(devices.prefix(count)) { d in
                        if devices.count == 1 && m.horizontal {
                            WBatteryRing(m: m, d: d, size: m.short * 0.82)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(d.name).font(m.font(0.14, .semibold)).lineLimit(1)
                                Text(status(d)).font(m.font(0.13, .medium)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .minimumScaleFactor(0.6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            WBatteryRing(m: m, d: d, size: m.short * 0.82).frame(maxWidth: .infinity)
                        }
                    }
                }
            }
        }
        .wSubscribe(bat)
    }

    private func status(_ d: WBatteryDevice) -> String {
        if d.charging { return d.timeRemaining.map { "Full in " + WidgetFormat.compactDuration(Double($0) * 60) } ?? "Charging" }
        if d.onAC { return "On power adapter" }
        return d.timeRemaining.map { WidgetFormat.compactDuration(Double($0) * 60) + " left" } ?? "On battery"
    }
}

struct WBatteryExpanded: View {
    @ObservedObject private var bat = WBatterySampler.shared

    var body: some View {
        WPopover("Battery", symbol: "battery.75percent", color: .green,
                 subtitle: bat.onAC ? "On power adapter" : "On battery", scroll: true) {
            VStack(spacing: 6) {
                if bat.all.isEmpty {
                    WPopoverMessage(symbol: "powerplug", title: "No batteries found",
                                    message: "This Mac runs on mains power and no accessories report a battery level.")
                }
                ForEach(bat.all) { d in
                    HStack(spacing: 10) {
                        Image(systemName: d.symbol).font(.system(size: 16)).frame(width: 26)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(d.name).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                            if d.kind == .mac {
                                Text(d.charging ? "Charging" : (d.onAC ? "Not charging" : (d.timeRemaining.map {
                                    WidgetFormat.compactDuration(Double($0) * 60) + " remaining" } ?? "On battery")))
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Image(systemName: d.batterySymbol).foregroundStyle(d.color)
                        Text("\(d.percent)%").font(.system(size: 13, weight: .semibold)).monospacedDigit().frame(width: 40, alignment: .trailing)
                    }
                    .padding(10).background(WRowCard())
                }
                Text("Bluetooth accessories appear when they report a battery level to macOS (AirPods don't).")
                    .font(.system(size: 10.5)).foregroundStyle(.tertiary).padding(.top, 4)
            }
        }
        .wSubscribe(bat)
    }
}

// MARK: - Top apps

struct WTopAppsTile: View {
    let ctx: WidgetContext
    @ObservedObject private var top = WTopAppsSampler.shared

    var body: some View {
        let m = WM(ctx)
        let count = m.isSmall ? 1 : (m.isWide ? 2 : 4)
        let items = Array(top.top.prefix(count))
        WTile(ctx, padding: m.short * 0.1) {
            if items.isEmpty {
                WTileMessage(m: m, symbol: "chart.bar.fill", text: m.isSmall ? nil : "Measuring…")
            } else if m.isSmall, let p = items.first {
                VStack(spacing: m.short * 0.03) {
                    Image(nsImage: top.icon(p)).resizable().frame(width: m.short * 0.46, height: m.short * 0.46)
                    Text(String(format: "%.0f%%", p.cpu * 100)).font(m.font(0.17, .bold)).monospacedDigit()
                        .foregroundStyle(Color.wLoad(min(1, p.cpu / 2)))
                }
            } else {
                m.axis(spacing: m.pad * 0.6) {
                    ForEach(items) { p in
                        VStack(spacing: m.short * 0.02) {
                            Image(nsImage: top.icon(p)).resizable().frame(width: m.short * 0.42, height: m.short * 0.42)
                            Text(String(format: "%.0f%%", p.cpu * 100)).font(m.font(0.14, .bold)).monospacedDigit()
                                .foregroundStyle(Color.wLoad(min(1, p.cpu / 2)))
                            Text(p.name).font(m.font(0.1, .medium)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .help("\(p.name): \(String(format: "%.1f", p.cpu * 100))% CPU")
                    }
                }
            }
        }
        .wSubscribe(top)
    }
}

struct WTopAppsExpanded: View {
    @ObservedObject private var top = WTopAppsSampler.shared

    var body: some View {
        WPopover("Top Apps", symbol: "chart.bar.fill", color: .purple, subtitle: "CPU, 100% = one core", accessory: {
            WCircleButton(symbol: "gauge.with.dots.needle.33percent", size: 26, help: "Open Activity Monitor") {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
            }
        }) {
            VStack(spacing: 2) {
                ForEach(top.top.prefix(10)) { WProcessRow(p: $0) }
                Spacer(minLength: 0)
            }
        }
        .wSubscribe(top)
    }
}

// MARK: - Thermal

struct WThermalTile: View {
    let ctx: WidgetContext
    @ObservedObject private var th = WThermal.shared

    private var info: (String, String, Color, Double) {
        switch th.state {
        case .nominal: return ("Normal", "Running cool", .green, 0.25)
        case .fair: return ("Warm", "Slightly elevated", .yellow, 0.5)
        case .serious: return ("Hot", "Performance reduced", .orange, 0.75)
        case .critical: return ("Critical", "Heavily throttled", .red, 1)
        @unknown default: return ("Unknown", "", .gray, 0)
        }
    }

    var body: some View {
        let m = WM(ctx)
        let (title, detail, color, level) = info
        WTile(ctx, tint: th.state == .nominal ? nil : color, padding: m.short * 0.1) {
            m.axis(spacing: m.pad) {
                VStack(spacing: m.short * 0.03) {
                    Image(systemName: level > 0.6 ? "thermometer.high" : (level > 0.3 ? "thermometer.medium" : "thermometer.low"))
                        .font(m.font(0.32)).foregroundStyle(color)
                    if m.isSmall { Text(title).font(m.font(0.14, .semibold)) }
                }
                if !m.isSmall {
                    VStack(alignment: m.horizontal ? .leading : .center, spacing: 2) {
                        Text(title).font(m.font(0.2, .bold)).foregroundStyle(color)
                        Text(detail).font(m.font(0.12, .medium)).foregroundStyle(.secondary)
                            .multilineTextAlignment(m.horizontal ? .leading : .center)
                    }
                    .lineLimit(2).minimumScaleFactor(0.6)
                    .frame(maxWidth: .infinity, alignment: m.horizontal ? .leading : .center)
                }
            }
        }
        .help("Thermal state: \(title). macOS reports this; it's not a temperature reading.")
        .wSubscribe(th)
    }
}

// MARK: - Uptime

struct WUptimeTile: View {
    let ctx: WidgetContext
    @ObservedObject private var prefs = WidgetPrefs.store

    var body: some View {
        let m = WM(ctx)
        let boot = WUptime.bootDate
        TimelineView(.periodic(from: .now, by: 30)) { tl in
            let up = boot.map { tl.date.timeIntervalSince($0) } ?? ProcessInfo.processInfo.systemUptime
            WTile(ctx, padding: m.short * 0.1) {
                m.axis(spacing: m.pad) {
                    VStack(spacing: m.short * 0.02) {
                        Image(systemName: "power").font(m.font(m.isSmall ? 0.2 : 0.26)).foregroundStyle(.teal)
                        if m.isSmall {
                            Text(WidgetFormat.compactDuration(up)).font(m.font(0.18, .bold)).monospacedDigit()
                                .lineLimit(1).minimumScaleFactor(0.5)
                            Text("uptime").font(m.font(0.11, .medium)).foregroundStyle(.secondary)
                        }
                    }
                    if !m.isSmall {
                        VStack(alignment: m.horizontal ? .leading : .center, spacing: 1) {
                            Text("UP").font(m.font(0.12, .bold)).foregroundStyle(.secondary)
                            Text(WidgetFormat.compactDuration(up)).font(m.font(0.22, .semibold)).monospacedDigit()
                            if let boot {
                                Text("since " + (up > 6 * 86_400 ? WTime.template("MMMd").string(from: boot)
                                                   : WEventFormat.dayName(boot) + " " + WTime.short(boot, use24: prefs.value.use24Hour)))
                                    .font(m.font(0.11, .medium)).foregroundStyle(.secondary)
                            }
                        }
                        .lineLimit(1).minimumScaleFactor(0.5)
                        .frame(maxWidth: .infinity, alignment: m.horizontal ? .leading : .center)
                    }
                }
            }
        }
    }
}
