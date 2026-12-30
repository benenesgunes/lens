import Foundation

// Claude Code sends status line input on stdin. Decode only its quota fields.
// The short-lived command runs before NSApplication starts.
struct ClaudeUsage: Codable {
    struct Window: Codable {
        let usedPercentage: Double
        let resetsAt: Double?

        func row(_ label: String) -> UsageLimit? {
            guard (0...100).contains(usedPercentage) else { return nil }
            let reset = resetsAt.flatMap { (0...32_503_680_000).contains($0) ? Date(timeIntervalSince1970: $0) : nil }
            return UsageLimit(title: label, remaining: 100 - usedPercentage, reset: reset)
        }
    }
    let fiveHour: Window?
    let sevenDay: Window?

    var rows: [UsageLimit] {
        [fiveHour?.row("5-hour limit"), sevenDay?.row("Weekly limit")].compactMap { $0 }
    }

    static func decode(_ data: Data) -> ClaudeUsage? {
        struct Input: Decodable { let rateLimits: ClaudeUsage? }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let usage = try? decoder.decode(Input.self, from: data).rateLimits,
              !usage.rows.isEmpty else { return nil }
        return usage
    }
}

struct ClaudeConnection {
    enum State: Equatable {
        case missing, available, connected, unsupported
    }

    private let settings: URL
    private let cache: URL
    private let binary: String
    private let installed: Bool
    private let marker = " --lens-claude-status"
    private var command: String { "'" + binary.replacingOccurrences(of: "'", with: "'\\''") + "'" + marker }

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
         environment: [String: String] = ProcessInfo.processInfo.environment,
         binary: String = Bundle.main.executableURL?.path ?? CommandLine.arguments[0]) {
        self.binary = binary
        let custom = environment["CLAUDE_CONFIG_DIR"].flatMap { $0.hasPrefix("/") ? $0 : nil }
        let directory = custom.map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".claude")
        settings = directory.appendingPathComponent("settings.json")
        cache = home.appendingPathComponent("Library/Application Support/Lens/claude-limits.json")
        let paths = [".local/bin/claude", ".claude/local/claude", ".volta/bin/claude"]
            .map { home.appendingPathComponent($0).path } + ["/usr/local/bin/claude", "/opt/homebrew/bin/claude"]
        installed = FileManager.default.fileExists(atPath: directory.path)
            || paths.contains { FileManager.default.isExecutableFile(atPath: $0) }
    }

    func receive(_ data: Data, forward: Bool) {
        if forward { FileHandle.standardOutput.write(data) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let usage = ClaudeUsage.decode(data), let json = try? encoder.encode(usage) else { return }
        do {
            try FileManager.default.createDirectory(at: cache.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            // Claude invokes its status command frequently, even when quota is unchanged.
            if (try? Data(contentsOf: cache)) != json {
                try json.write(to: cache, options: .atomic)
            }
        } catch { return }
        if !forward {
            let values = usage.rows.compactMap { row -> String? in
                guard let left = row.remaining, !row.expired else { return nil }
                return row.title.replacingOccurrences(of: " limit", with: "") + String(format: " %.0f%% left", left)
            }
            if !values.isEmpty { print(values.joined(separator: " · ")) }
        }
    }

    func latest() -> (rows: [UsageLimit], date: Date)? {
        guard let date = try? cache.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              let data = try? Data(contentsOf: cache),
              let usage = try? JSONDecoder().decode(ClaudeUsage.self, from: data) else { return nil }
        return (usage.rows, date)
    }

    private func configuration() throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: settings.path) else { return [:] }
        guard let object = try JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as? [String: Any]
        else { throw CocoaError(.fileReadCorruptFile) }
        return object
    }

    private let pipe = " --forward | (\n"
    private let suffix = "\n)"

    func state() -> State {
        guard installed else { return .missing }
        guard let config = try? configuration() else { return .unsupported }
        guard let setting = config["statusLine"] else { return .available }
        guard let line = setting as? [String: Any], line["type"] as? String == "command",
              let current = line["command"] as? String else { return .unsupported }
        if current == command || (current.hasPrefix(command + pipe) && current.hasSuffix(suffix)) {
            return .connected
        }
        return current.contains(marker) ? .unsupported : .available
    }

    // Called only by an explicit button press. Wrap an existing command so it
    // receives the original stdin unchanged. Disconnect unwraps only our prefix.
    func setConnected(_ enabled: Bool) throws {
        var config = try configuration()
        let existing = config["statusLine"] as? [String: Any]
        var line = existing ?? ["type": "command"]
        let current = line["command"] as? String
        if enabled {
            guard installed, config["statusLine"] == nil ||
                    (line["type"] as? String == "command" && current?.contains(marker) == false)
            else { throw CocoaError(.fileWriteUnknown) }
            line["command"] = current.map { command + pipe + $0 + suffix } ?? command
            config["statusLine"] = line
        } else if current == command {
            config.removeValue(forKey: "statusLine")
        } else if let current, current.hasPrefix(command + pipe), current.hasSuffix(suffix) {
            line["command"] = String(current.dropFirst((command + pipe).count).dropLast(suffix.count))
            config["statusLine"] = line
        } else {
            throw CocoaError(.fileWriteUnknown)
        }
        let data = try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: settings.resolvingSymlinksInPath(), options: .atomic)
        if !enabled { try? FileManager.default.removeItem(at: cache) }
    }
}
