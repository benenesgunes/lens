import Foundation
import IOKit
import IOKit.ps

enum SystemPage: String, CaseIterable, Sendable {
    case overview = "System", cpu = "CPU", gpu = "GPU", memory = "Memory", battery = "Battery"
}

struct SystemReading: Sendable {
    struct CPU {
        let user, system: Double
        var busy: Double { user + system }
        var performance, efficiency: Double?
    }

    struct Memory {
        let used, total, wired, compressed: Double
        let pressure: String?
        let swap: Double?
    }

    struct GPU {
        var device, renderer, tiler, sharedBytes: Double?
    }

    struct Battery {
        let percent: Double
        let charging, connected, full: Bool
        var minutes, cycles: Int?
        var health, netWatts, systemWatts, inputWatts: Double?
    }

    var cpu: CPU?
    var gpu: GPU?
    var memory: Memory?
    var battery: Battery?
    var storage: (free: Double, total: Double)?
    var network: (down: Double, up: Double)?
    var uptime: TimeInterval = 0
    var thermal: ProcessInfo.ThermalState = .nominal
    var lensCPU, lensBytes: Double?
    var applications: [ApplicationLoad] = []
    var initial = true
}

// A fresh sampler lives only for the visible page. Mach and IOKit reads never
// block AppKit, and the interval counters never span a hidden session.
actor SystemSampler {
    private var ticks: [Ticks] = []
    private var clusters: [Int: UInt8]?
    private var interfaces: [String: Traffic] = [:]
    private var previousTime: UInt64?
    private var processTimes: [pid_t: (start: UInt64, time: UInt64)] = [:]
    private var applications = ApplicationIndex()
    private var storage: (free: Double, total: Double)?
    private var diskChecked: TimeInterval = -.infinity

    func sample(_ page: SystemPage, keeping expanded: Set<ApplicationLoad.ID> = []) -> SystemReading {
        var result = SystemReading()
        let now = mach_absolute_time()
        let elapsed = previousTime.map { Double(now - $0) }
        result.initial = previousTime == nil
        previousTime = now
        if page == .overview || page == .cpu { result.cpu = cpu(detail: page == .cpu) }
        if page == .overview || page == .gpu { result.gpu = Self.gpu() }
        if page == .overview || page == .memory { result.memory = Self.memory(detail: page == .memory) }
        if page == .overview || page == .battery { result.battery = Self.battery(detail: page == .battery) }
        if page == .overview {
            result.thermal = ProcessInfo.processInfo.thermalState
            result.uptime = Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1e9
            if result.uptime - diskChecked >= 30 {
                storage = Self.disk()
                diskChecked = result.uptime
            }
            result.storage = storage
            result.network = network()
            if let usage = Self.usage(getpid()) {
                result.lensBytes = Double(usage.ri_phys_footprint)
                result.lensCPU = percent(getpid(), usage, elapsed)
            }
        }
        if page == .cpu || page == .memory {
            result.applications = leaders(cpu: page == .cpu, elapsed: elapsed, keeping: expanded)
        }
        return result
    }

    private struct Ticks {
        var user: UInt32, system: UInt32, idle: UInt32, nice: UInt32
    }

    private func cpu(detail: Bool) -> SystemReading.CPU? {
        var cores: natural_t = 0
        var data: processor_info_array_t?
        var count: mach_msg_type_number_t = 0
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cores, &data, &count) == KERN_SUCCESS,
              let data else { return nil }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: data),
                          vm_size_t(Int(count) * MemoryLayout<integer_t>.stride))
        }
        guard cores > 0, count >= cores * 4 else { return nil }
        let current = (0..<Int(cores)).map { i in
            let p = data + 4 * i
            return Ticks(user: UInt32(bitPattern: p[0]), system: UInt32(bitPattern: p[1]),
                         idle: UInt32(bitPattern: p[2]), nice: UInt32(bitPattern: p[3]))
        }
        let prior = ticks
        ticks = current
        guard prior.count == current.count else { return nil }
        if detail && clusters == nil { clusters = Self.coreTypes() }
        func load(_ cluster: UInt8? = nil) -> SystemReading.CPU? {
            var user = 0.0, system = 0.0, idle = 0.0
            for i in current.indices {
                if let cluster, clusters?[i] != cluster { continue }
                let a = current[i], b = prior[i]
                user += Double(a.user &- b.user) + Double(a.nice &- b.nice)
                system += Double(a.system &- b.system)
                idle += Double(a.idle &- b.idle)
            }
            let total = user + system + idle
            guard total > 0 else { return nil }
            return .init(user: user * 100 / total, system: system * 100 / total)
        }
        var all = load()
        if detail {
            all?.performance = load(UInt8(ascii: "P"))?.busy
            all?.efficiency = load(UInt8(ascii: "E"))?.busy
        }
        return all
    }

    // Logical CPU ordering differs between chips. Match the device tree by ID.
    private static func coreTypes() -> [Int: UInt8] {
        let cpus = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        guard cpus != 0 else { return [:] }
        defer { IOObjectRelease(cpus) }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(cpus, kIODeviceTreePlane, &iterator) == KERN_SUCCESS else { return [:] }
        defer { IOObjectRelease(iterator) }
        var types: [Int: UInt8] = [:]
        while true {
            let core = IOIteratorNext(iterator)
            guard core != 0 else { break }
            defer { IOObjectRelease(core) }
            if let id = property(core, "logical-cpu-id") as? Int,
               let type = property(core, "cluster-type") as? Data { types[id] = type.first }
        }
        return types
    }

    private static func memory(detail: Bool) -> SystemReading.Memory? {
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: stats) / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let status = withUnsafeMutablePointer(to: &stats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return nil }
        let page = Double(vm_kernel_page_size)
        let total = Double(ProcessInfo.processInfo.physicalMemory)
        let wired = Double(stats.wire_count) * page
        let compressed = Double(stats.compressor_page_count) * page
        let app = max(0, Double(stats.internal_page_count) - Double(stats.purgeable_count)) * page
        var level: Int32 = 0
        var size = MemoryLayout.size(ofValue: level)
        var pressure: String?
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 {
            pressure = [1: "Normal", 2: "Elevated", 4: "Critical"][Int(level)]
        }
        var swap = xsw_usage()
        size = MemoryLayout.size(ofValue: swap)
        let valid = detail && sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0
        return .init(used: min(total, app + wired + compressed), total: total, wired: wired,
                     compressed: compressed, pressure: pressure, swap: valid ? Double(swap.xsu_used) : nil)
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, nil, 0)?.takeRetainedValue()
    }

    private static func gpu() -> SystemReading.GPU? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard let stats = property(service, "PerformanceStatistics") as? [String: Any] else { return nil }
        func percent(_ key: String) -> Double? {
            guard let n = (stats[key] as? NSNumber)?.doubleValue, (0...100).contains(n) else { return nil }
            return n
        }
        return .init(device: percent("Device Utilization %"), renderer: percent("Renderer Utilization %"),
                     tiler: percent("Tiler Utilization %"),
                     sharedBytes: (stats["In use system memory"] as? NSNumber)?.doubleValue)
    }

    private static func battery(detail: Bool) -> SystemReading.Battery? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = d[kIOPSCurrentCapacityKey] as? Int,
                  let maxCharge = d[kIOPSMaxCapacityKey] as? Int, maxCharge > 0 else { continue }
            let charging = d[kIOPSIsChargingKey] as? Bool == true
            let connected = d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            let minutes = d[charging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey] as? Int
            var result = SystemReading.Battery(percent: Double(current) * 100 / Double(maxCharge),
                                               charging: charging, connected: connected, full: current >= maxCharge)
            if let minutes, minutes > 0, minutes < 65535, charging || !connected { result.minutes = minutes }
            guard detail else { return result }
            let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
            guard service != 0 else { return result }
            defer { IOObjectRelease(service) }
            let battery = property(service, "BatteryData") as? [String: Any]
            func number(_ key: String) -> Double? {
                ((battery?[key] ?? property(service, key)) as? NSNumber)?.doubleValue
            }
            result.cycles = property(service, "CycleCount") as? Int
            if let nominal = number("NominalChargeCapacity") ?? number("FullChargeCapacity"),
               let design = number("DesignCapacity"), design > 0, nominal > 0 {
                result.health = min(100, 100 * nominal / design)
            }
            let power = property(service, "PowerTelemetryData") as? [String: NSNumber]
            func watts(_ key: String) -> Double? {
                guard let raw = power?[key]?.int64Value else { return nil }
                return Double(raw) / 1000
            }
            result.systemWatts = watts("SystemLoad")
            result.inputWatts = watts("SystemPowerIn")
            result.netWatts = watts("BatteryPower")
            if result.netWatts == nil, let mv = number("Voltage"),
               let ma = property(service, "InstantAmperage") as? NSNumber {
                result.netWatts = mv * Double(ma.int64Value) / 1e6
            }
            return result
        }
        return nil
    }

    private static func disk() -> (Double, Double)? {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        guard let v = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
              let total = v.volumeTotalCapacity, total > 0, let available = v.volumeAvailableCapacity else { return nil }
        return (Double(available), Double(total))
    }

    private struct Traffic {
        let received, sent: UInt32
        let time: TimeInterval
    }

    private func network() -> (Double, Double)? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let head else { return nil }
        defer { freeifaddrs(head) }
        let now = ProcessInfo.processInfo.systemUptime
        var next: [String: Traffic] = [:]
        var down = 0.0, up = 0.0
        var measured = false
        for ptr in sequence(first: head, next: { $0.pointee.ifa_next }) {
            let entry = ptr.pointee
            guard entry.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), entry.ifa_flags & UInt32(IFF_UP) != 0,
                  let data = entry.ifa_data?.assumingMemoryBound(to: if_data.self).pointee else { continue }
            let name = String(cString: entry.ifa_name)
            // Physical interfaces only, so VPN tunnels don't count traffic twice.
            guard name.hasPrefix("en") else { continue }
            next[name] = Traffic(received: data.ifi_ibytes, sent: data.ifi_obytes, time: now)
            if let old = interfaces[name], now > old.time {
                down += Double(data.ifi_ibytes &- old.received) / (now - old.time)
                up += Double(data.ifi_obytes &- old.sent) / (now - old.time)
                measured = true
            }
        }
        interfaces = next
        return measured ? (down, up) : nil
    }

    private static func usage(_ pid: pid_t) -> rusage_info_v2? {
        var info = rusage_info_v2()
        let status = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
            }
        }
        return status == 0 ? info : nil
    }

    // Like Activity Monitor, process percentages use one logical core as 100%.
    private func percent(_ pid: pid_t, _ info: rusage_info_v2, _ elapsed: Double?) -> Double? {
        let time = info.ri_user_time + info.ri_system_time
        let start = info.ri_proc_start_abstime
        guard let previous = processTimes.updateValue((start, time), forKey: pid),
              previous.start == start, time >= previous.time,
              let elapsed, elapsed > 0 else { return nil }
        return Double(time - previous.time) * 100 / elapsed
    }

    private func leaders(cpu: Bool, elapsed: Double?, keeping expanded: Set<ApplicationLoad.ID>) -> [ApplicationLoad] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var ids = [pid_t](repeating: 0, count: Int(count) + 64)
        let bytes = Int32(ids.count * MemoryLayout<pid_t>.stride)
        let actual = proc_listallpids(&ids, bytes)
        guard actual > 0 else { return [] }
        let live = ids.prefix(Int(actual))
        if cpu {
            let included = Set(live)
            processTimes = processTimes.filter { included.contains($0.key) }
        }
        var loads: [pid_t: Double] = [:]
        for pid in live where pid > 0 {
            if Task.isCancelled { return [] }
            guard let info = Self.usage(pid) else { continue }
            let value = cpu ? percent(pid, info, elapsed) : Double(info.ri_phys_footprint)
            applications.record(pid, start: info.ri_proc_start_abstime)
            loads[pid] = value ?? 0
        }
        return applications.leaders(loads, keeping: expanded)
    }
}
