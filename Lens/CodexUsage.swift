import Foundation

struct CodexUsage {
    struct Window: Decodable {
        let usedPercent: Double
        let resetsAt: TimeInterval?
        let windowMinutes: Int?
        let windowDurationMins: Int?

        var minutes: Int? { windowMinutes ?? windowDurationMins }
        var remaining: Double { max(0, min(100, 100 - usedPercent)) }
        var reset: Date? { resetsAt.map(Date.init(timeIntervalSince1970:)) }

        func title(fallback: String) -> String {
            guard let minutes, minutes > 0 else { return fallback }
            if minutes == 10080 { return "Weekly" }
            if minutes == 1440 { return "Daily" }
            if minutes % 1440 == 0 { return "\(minutes / 1440)-day" }
            if minutes % 60 == 0 { return "\(minutes / 60)-hour" }
            return "\(minutes)-minute"
        }
    }

    struct Limits: Decodable {
        let limitId: String?
        let primary: Window?
        let secondary: Window?

        var isCodex: Bool {
            (limitId == nil || limitId == "codex") && (primary != nil || secondary != nil)
        }
    }

    let limits: Limits
    let date: Date
    let isLive: Bool

    var needsRefresh: Bool {
        let now = Date()
        return now.timeIntervalSince(date) >= 300 ||
            [limits.primary, limits.secondary].contains { window in
                guard let reset = window?.reset else { return false }
                return reset <= now
            }
    }
}

enum CodexReader {
    enum Failure: LocalizedError {
        case missing, unavailable, signIn, timeout
        var errorDescription: String? {
            switch self {
            case .missing: return "Install the Codex CLI or ChatGPT for Mac."
            case .unavailable: return "Couldn’t refresh Codex limits. Try again."
            case .signIn: return "Sign in to Codex with ChatGPT, then refresh."
            case .timeout: return "Codex timed out. Try again."
            }
        }
    }

    private static var home: URL {
        if let path = ProcessInfo.processInfo.environment["CODEX_HOME"], !path.isEmpty {
            return URL(fileURLWithPath: path)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    }

    private struct Event: Decodable {
        struct Payload: Decodable {
            let type: String
            let rateLimits: CodexUsage.Limits?
        }
        let type: String
        let timestamp: String
        let payload: Payload
    }

    // Read only bounded tails of recent rollouts. Decode usage events, discarding all other records.
    static func latestSession(in directory: URL = home.appendingPathComponent("sessions")) -> CodexUsage? {
        let calendar = Calendar(identifier: .gregorian)
        let now = Date()
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
        var recent: [(url: URL, modified: Date)] = []
        for offset in 0..<8 {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: now) else { continue }
            let parts = calendar.dateComponents([.year, .month, .day], from: day)
            let path = String(format: "%04d/%02d/%02d", parts.year!, parts.month!, parts.day!)
            let folder = directory.appendingPathComponent(path)
            guard let files = try? FileManager.default.contentsOfDirectory(at: folder,
                                          includingPropertiesForKeys: Array(keys)) else { continue }
            for file in files where file.pathExtension == "jsonl" && file.lastPathComponent.hasPrefix("rollout-") {
                guard let info = try? file.resourceValues(forKeys: keys),
                      info.isRegularFile == true, info.isSymbolicLink != true,
                      let modified = info.contentModificationDate else { continue }
                recent.append((file, modified))
            }
        }
        var latest: CodexUsage?
        for file in recent.sorted(by: { $0.modified > $1.modified }).prefix(5) {
            if let latest, file.modified < latest.date { break }
            if let sample = session(at: file.url), sample.date > (latest?.date ?? .distantPast) {
                latest = sample
            }
        }
        return latest
    }

    static func session(at file: URL) -> CodexUsage? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let count = min(size, 1024 * 1024)
        let data: Data
        do {
            try handle.seek(toOffset: size - count)
            guard let tail = try handle.read(upToCount: Int(count)) else { return nil }
            data = tail
        } catch {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let marker = Data("\"rate_limits\"".utf8)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for line in data.split(separator: 10).reversed() where line.range(of: marker) != nil {
            guard let record = try? decoder.decode(Event.self, from: line),
                  record.type == "event_msg", record.payload.type == "token_count",
                  let limits = record.payload.rateLimits, limits.isCodex,
                  let date = formatter.date(from: record.timestamp) ?? ISO8601DateFormatter().date(from: record.timestamp)
            else { continue }
            return CodexUsage(limits: limits, date: date, isLive: false)
        }
        return nil
    }

    private static func executable() throws -> URL {
        let bundled = "/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
        let paths = [
            "/Applications/ChatGPT.app" + bundled, "/Applications/Codex.app" + bundled,
            "/Applications/Codex.app/Contents/Resources/codex", "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex", FileManager.default.homeDirectoryForCurrentUser.path + "/.local/bin/codex"
        ]
        guard let path = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
        else { throw Failure.missing }
        return URL(fileURLWithPath: path)
    }

    private struct Response: Decodable {
        struct Result: Decodable {
            let rateLimits: CodexUsage.Limits?
            let rateLimitsByLimitId: [String: CodexUsage.Limits]?
        }
        struct RPCError: Decodable { let message: String }
        let id: Int
        let result: Result?
        let error: RPCError?
    }

    // A short-lived stdio client leaves sign-in and credential management to Codex.
    static func live(executableURL: URL? = nil) async throws -> CodexUsage {
        let process = Process()
        process.executableURL = try executableURL ?? executable()
        process.arguments = ["app-server"]
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let deadline = Date().addingTimeInterval(12)
        let timeout = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 12, execute: timeout)
        defer {
            timeout.cancel()
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
            if process.isRunning { process.terminate() }
        }

        func send(_ json: String) throws {
            try input.fileHandleForWriting.write(contentsOf: Data((json + "\n").utf8))
        }
        try send(#"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"lens","title":"Lens","version":"0.3"}}}"#)
        let decoder = JSONDecoder()
        for try await line in output.fileHandleForReading.bytes.lines {
            guard let response = try? decoder.decode(Response.self, from: Data(line.utf8)) else { continue }
            if let error = response.error {
                let message = error.message.lowercased()
                if ["auth", "login", "sign in", "401"].contains(where: message.contains) { throw Failure.signIn }
                throw Failure.unavailable
            }
            if response.id == 1 {
                try send(#"{"method":"initialized","params":{}}"#)
                try send(#"{"id":2,"method":"account/rateLimits/read","params":{}}"#)
            } else if response.id == 2 {
                guard let limits = response.result?.rateLimitsByLimitId?["codex"] ?? response.result?.rateLimits,
                      limits.isCodex else { throw Failure.unavailable }
                return CodexUsage(limits: limits, date: Date(), isLive: true)
            }
        }
        throw Date() >= deadline ? Failure.timeout : Failure.unavailable
    }
}
