import AppKit

// The same card and grouped row styles are used on the summary and drill-down pages.
struct SystemCard: Equatable {
    let title: String
    let value: String
    let caption: String
    let accent: NSColor
    var fill: Double?
    var page: SystemPage?
    var icon: String?

    init(_ title: String, _ value: String, _ caption: String, _ accent: NSColor,
         fill: Double? = nil, page: SystemPage? = nil, icon: String? = nil) {
        self.title = title
        self.value = value
        self.caption = caption
        self.accent = accent
        self.fill = fill
        self.page = page
        self.icon = icon
    }
}

struct SystemRow: Equatable {
    let label: String
    let value: String
    var percent: Double?
    var color: NSColor?

    init(_ label: String, _ value: String, percent: Double? = nil, color: NSColor? = nil) {
        self.label = label
        self.value = value
        self.percent = percent
        self.color = color
    }
}

enum SystemBlock {
    case pair(SystemCard, SystemCard)
    case group(String, [SystemRow])
    case applications([ApplicationLoad], cpu: Bool, initial: Bool)

    static func rowHeight(_ title: String) -> CGFloat { title.isEmpty ? 39 : 26 }
}

extension SystemReading {
    private static let blue = NSColor(srgbRed: 0.33, green: 0.69, blue: 1, alpha: 1)
    private static let violet = NSColor(srgbRed: 0.72, green: 0.62, blue: 1, alpha: 1)
    private static let green = NSColor(srgbRed: 0.33, green: 0.86, blue: 0.54, alpha: 1)
    private var pending: String { initial ? "…" : "—" }
    private var memoryTint: NSColor {
        switch memory?.pressure {
        case "Elevated": return .systemOrange
        case "Critical": return .systemRed
        default: return Self.blue
        }
    }

    private func pct(_ value: Double?) -> String {
        value.map { String(format: "%.0f%%", $0) } ?? pending
    }

    private func bytes(_ value: Double?) -> String {
        guard let value else { return "—" }
        return value < 1_073_741_824 ? String(format: "%.0f MB", value / 1_048_576)
                                     : String(format: "%.1f GB", value / 1_073_741_824)
    }

    private func speed(_ value: Double?) -> String {
        guard let value else { return pending }
        if value >= 1e6 { return String(format: "%.1f MB/s", value / 1e6) }
        if value >= 1e3 { return String(format: "%.0f KB/s", value / 1e3) }
        return String(format: "%.0f B/s", value)
    }

    private func watts(_ value: Double?) -> String {
        value.map { String(format: "%.1f W", abs($0)) } ?? "—"
    }

    private func duration(_ minutes: Int) -> String {
        if minutes >= 1440 { return "\(minutes / 1440)d \(minutes / 60 % 24)h" }
        if minutes >= 60 { return "\(minutes / 60)h \(minutes % 60)m" }
        return "\(minutes) min"
    }

    private var batteryCard: SystemCard {
        var caption = "Battery unavailable"
        var tint = Self.green
        if let b = battery {
            if b.charging {
                caption = b.minutes.map { "Charging · \(duration($0)) to full" } ?? "Charging"
            } else if b.connected {
                caption = b.full ? "Fully charged" : "Plugged in · On hold"
            } else {
                caption = b.minutes.map { "\(duration($0)) remaining" } ?? "On battery"
                if b.percent <= 20 { tint = .systemOrange }
                if b.percent <= 10 { tint = .systemRed }
            }
        }
        return SystemCard("Battery", pct(battery?.percent), caption, tint,
                          fill: battery.map { $0.percent / 100 }, page: .battery)
    }

    private var memoryCard: SystemCard {
        let amount = memory.map { String(format: "%.1f / %.0f GB", $0.used / 1_073_741_824,
                                         $0.total / 1_073_741_824) } ?? "—"
        let detail = memory?.pressure.map { $0 + " pressure" }
            ?? memory.map { bytes($0.compressed) + " compressed" } ?? "Unavailable"
        return SystemCard("Memory", amount, detail, memoryTint,
                          fill: memory.map { $0.used / $0.total }, page: .memory)
    }

    // Assign rounding remainder to the user share so both parts add up to the displayed total.
    private var userShare: Double? { cpu.map { $0.busy.rounded() - $0.system.rounded() } }

    private var cpuCard: SystemCard {
        let detail = cpu.map { "\(pct($0.system.rounded())) system · \(pct(userShare)) user" }
        return SystemCard("CPU", pct(cpu?.busy), detail ?? (initial ? "Measuring…" : "Unavailable"),
                          Self.blue, fill: cpu.map { $0.busy / 100 }, page: .cpu)
    }

    private var overview: [SystemBlock] {
        let gpuCard = SystemCard("GPU", pct(gpu?.device), gpu?.device == nil ? "Unavailable" : "Device utilization",
                                 Self.violet, fill: gpu?.device.map { $0 / 100 }, page: .gpu)
        let networkCard = SystemCard("Network", "↓ " + speed(network?.down), "↑ " + speed(network?.up) + " upload",
                                     .systemTeal, icon: "arrow.up.arrow.down")
        let disk = SystemCard("Storage", storage.map { String(format: "%.0f GB", $0.free / 1e9) } ?? "—",
                              storage.map { String(format: "Free of %.0f GB", $0.total / 1e9) } ?? "Unavailable",
                              .systemOrange, icon: "internaldrive")
        let state: (String, NSColor)
        switch thermal {
        case .nominal: state = ("Normal", Self.green)
        case .fair: state = ("Warm", .systemYellow)
        case .serious: state = ("Serious", .systemOrange)
        case .critical: state = ("Critical", .systemRed)
        @unknown default: state = ("Unknown", .lightGray)
        }
        let temp = SystemCard("Thermal", state.0, "Uptime · " + duration(Int(uptime / 60)),
                              state.1, icon: "thermometer.medium")
        let lens = SystemCard("Lens", lensCPU.map { String(format: "%.1f%% CPU", $0) } ?? pending,
                              bytes(lensBytes) + " memory", Self.blue, icon: "waveform.path.ecg")
        return [.pair(cpuCard, gpuCard), .pair(memoryCard, batteryCard), .pair(networkCard, disk), .pair(temp, lens)]
    }

    func content(_ page: SystemPage) -> [SystemBlock] {
        func meter(_ title: String, _ value: Double?, _ color: NSColor) -> SystemRow {
            SystemRow(title, pct(value), percent: value, color: color)
        }
        switch page {
        case .overview: return overview
        case .cpu:
            return [
                .group("", [meter("Overall usage", cpu?.busy, Self.blue),
                            meter("Performance cores", cpu?.performance, Self.blue),
                            meter("Efficiency cores", cpu?.efficiency, .systemTeal),
                            SystemRow("System  /  User", pct(cpu?.system.rounded()) + "  /  " + pct(userShare))]),
                .applications(applications, cpu: true, initial: initial)
            ]
        case .gpu:
            return [
                .group("", [meter("Device utilization", gpu?.device, Self.violet),
                            meter("Renderer", gpu?.renderer, Self.violet),
                            meter("Tiler", gpu?.tiler, .systemIndigo),
                            SystemRow("Shared memory in use", bytes(gpu?.sharedBytes))])
            ]
        case .memory:
            return [
                .group("", [SystemRow("Memory used", memoryCard.value),
                            SystemRow("Memory pressure", memory?.pressure ?? "Unavailable", color: memoryTint),
                            SystemRow("Wired  /  Compressed", bytes(memory?.wired) + "  /  " + bytes(memory?.compressed)),
                            SystemRow("Swap used", bytes(memory?.swap))]),
                .applications(applications, cpu: false, initial: initial)
            ]
        case .battery:
            let flow = battery?.netWatts ?? 0
            return [
                .group("", [SystemRow(batteryCard.caption, batteryCard.value, color: batteryCard.accent),
                            SystemRow("System power draw", watts(battery?.systemWatts)),
                            SystemRow(flow > 0 ? "Charging power" : (flow < 0 ? "Battery draw" : "Battery power"),
                                      watts(battery?.netWatts)),
                            SystemRow("Adapter input", watts(battery?.inputWatts))]),
                .group("Battery health", [SystemRow("Estimated maximum capacity", battery?.health.map { pct($0) } ?? "—"),
                                         SystemRow("Cycle count", battery?.cycles.map(String.init) ?? "—")])
            ]
        }
    }
}
