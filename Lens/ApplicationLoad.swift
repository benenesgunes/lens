import Foundation

struct ApplicationLoad: Sendable, Equatable {
    enum ID: Hashable, Sendable {
        case app(String)
        case service(String)
    }

    struct Member: Sendable, Equatable {
        let pid: pid_t
        let executable: String
        let role: String
        let value: Double

        var tooltip: String { "\(executable) · PID \(pid)" }
    }

    let id: ID
    let name: String
    var members: [Member]
    let value: Double
}

// Owned by the page sampler. Only resolve paths once per process lifetime and
// localized names for groups that actually appear in the list.
struct ApplicationIndex {
    struct Process {
        let start: UInt64
        let executable: String
        let path: String?
        let bundle: String?
        let parent: pid_t

        init(start: UInt64, executable: String, path: String?, parent: pid_t) {
            self.start = start
            self.executable = executable
            self.path = path
            self.parent = parent
            // A renderer can be inside a helper.app under the main app.
            self.bundle = path.flatMap { path in
                guard let range = path.range(of: ".app/Contents/") else { return nil }
                return String(path[..<range.lowerBound]) + ".app"
            }
        }

        static func read(_ pid: pid_t, start: UInt64) -> Process {
            var buffer = [CChar](repeating: 0, count: 4096)
            let size = UInt32(buffer.count)
            let path = proc_pidpath(pid, &buffer, size) > 0 ? String(cString: buffer) : nil
            let name = path.map { ($0 as NSString).lastPathComponent }
                ?? (proc_name(pid, &buffer, size) > 0 ? String(cString: buffer) : "PID \(pid)")
            var bsd = proc_bsdshortinfo()
            let length = Int32(MemoryLayout.size(ofValue: bsd))
            let ok = proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &bsd, length) == length
            return Process(start: start, executable: name, path: path,
                           parent: ok ? pid_t(bitPattern: bsd.pbsi_ppid) : 0)
        }

        var friendlyName: String {
            if executable.hasPrefix("com.apple.Virtualization.Virtua") { return "Virtual Machine" }
            if executable.hasPrefix("com.apple.appkit.xpc.openAndSave") { return "Open & Save Dialogs" }
            switch executable {
            case "com.apple.WebKit.WebContent": return "WebKit Content"
            case "com.apple.WebKit.Networking": return "WebKit Networking"
            case "com.apple.WebKit.GPU": return "WebKit Graphics"
            case "WindowServer", "com.apple.WindowServer": return "Window Server"
            case "kernel_task": return "macOS Kernel"
            case "cloudd": return "iCloud"
            case "bird": return "iCloud Drive"
            case "nsurlsessiond": return "Background Transfers"
            case "NotificationCenter": return "Notification Center"
            case "ControlCenter": return "Control Center"
            case "runningboardd": return "App Lifecycle"
            case "powerd": return "Power Management"
            case "softwareupdated": return "Software Update"
            case "mdworker", "mdworker_shared": return "Spotlight Worker"
            case "mediaanalysisd": return "Media Analysis"
            case "photoanalysisd": return "Photo Analysis"
            case "backupd": return "Time Machine"
            case "sharingd": return "Sharing"
            case "trustd": return "Certificate Trust"
            case "bluetoothd": return "Bluetooth"
            case "fileproviderd": return "File Provider"
            case "loginwindow": return "Login Window"
            case "mds", "mds_stores": return "Spotlight Index"
            case "coreaudiod": return "Core Audio"
            default:
                guard executable.hasPrefix("com.") || executable.hasPrefix("org.") else { return executable }
                let parts = executable.split(separator: ".").dropFirst(2).filter { $0 != "xpc" }
                guard !parts.isEmpty else { return executable }
                let words = parts.joined(separator: " ")
                    .replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
                return words.prefix(1).uppercased() + words.dropFirst()
            }
        }

        func role(in app: String) -> String {
            if path?.hasPrefix(app + "/Contents/MacOS/") == true { return "Main process" }
            if let range = executable.range(of: "Helper ("), executable.hasSuffix(")") {
                return String(executable[range.upperBound...].dropLast())
            }
            if executable.hasSuffix(" Helper") { return "Helper" }
            return friendlyName
        }
    }

    private var cache: [pid_t: Process] = [:]
    private var names: [String: String] = [:]

    mutating func record(_ pid: pid_t, start: UInt64) {
        if cache[pid]?.start != start { cache[pid] = Process.read(pid, start: start) }
    }

    // Only use a real enclosing bundle or a live ancestor. Shared XPC services
    // launched by launchd are grouped by executable, never by a guessed client.
    static func owner(_ process: Process, in live: [pid_t: Process]) -> ApplicationLoad.ID {
        var current = process
        for _ in 0..<16 {
            if let bundle = current.bundle { return .app(bundle) }
            guard current.parent > 1, let parent = live[current.parent], parent.start <= current.start else { break }
            current = parent
        }
        return .service(process.path ?? process.executable)
    }

    mutating func leaders(_ loads: [pid_t: Double], keeping expanded: Set<ApplicationLoad.ID>) -> [ApplicationLoad] {
        cache = cache.filter { loads[$0.key] != nil }
        return rank(loads, processes: cache, keeping: expanded)
    }

    mutating func rank(_ loads: [pid_t: Double], processes: [pid_t: Process],
                       keeping expanded: Set<ApplicationLoad.ID>) -> [ApplicationLoad] {
        var totals: [ApplicationLoad.ID: Double] = [:]
        var members: [ApplicationLoad.ID: [pid_t]] = [:]
        for (pid, value) in loads {
            guard let process = processes[pid] else { continue }
            let id = Self.owner(process, in: processes)
            totals[id, default: 0] += value
            members[id, default: []].append(pid)
        }
        let order = totals.keys.filter { totals[$0, default: 0] > 0 || expanded.contains($0) }.sorted {
            let a = totals[$0, default: 0], b = totals[$1, default: 0]
            if a == b { return (members[$0]?.min() ?? 0) < (members[$1]?.min() ?? 0) }
            return a > b
        }
        // Keep an open disclosure readable when a brief CPU spike subsides.
        let selected = Set(order.prefix(5)).union(expanded)
        return order.filter { selected.contains($0) }.compactMap { id in
            guard let pids = members[id], let first = pids.first, let process = processes[first] else { return nil }
            let name: String
            switch id {
            case .app(let path):
                if let cached = names[path] {
                    name = cached
                } else {
                    let display = FileManager.default.displayName(atPath: path)
                    name = display.hasSuffix(".app") ? String(display.dropLast(4)) : display
                    names[path] = name
                }
            case .service:
                name = process.friendlyName
            }
            let children = pids.compactMap { pid -> ApplicationLoad.Member? in
                guard let process = processes[pid], let value = loads[pid] else { return nil }
                let role: String
                switch id {
                case .app(let path): role = process.role(in: path)
                case .service: role = process.friendlyName
                }
                return .init(pid: pid, executable: process.executable, role: role, value: value)
            }.sorted { $0.value == $1.value ? $0.pid < $1.pid : $0.value > $1.value }
            return ApplicationLoad(id: id, name: name, members: children, value: totals[id, default: 0])
        }
    }
}
