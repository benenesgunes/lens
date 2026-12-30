import Foundation

struct UsageLimit: Equatable {
    let title: String
    var remaining: Double?
    var count: Int?
    var reset: Date?
    var detail: String?

    var expired: Bool { reset.map { $0 <= Date() } ?? false }
}

extension CodexUsage {
    var rows: [UsageLimit] {
        [(limits.primary, "Primary"), (limits.secondary, "Secondary")].compactMap { window, name in
            guard let window else { return nil }
            return UsageLimit(title: window.title(fallback: name) + " limit",
                              remaining: window.remaining, reset: window.reset)
        }
    }
}

enum AntigravityReader {
    enum Failure: LocalizedError {
        case missing, unavailable, timeout, noQuota
        var errorDescription: String? {
            switch self {
            case .missing: return "Install the Antigravity CLI (agy) and sign in to see limits."
            case .unavailable: return "Couldn’t read Antigravity limits. Check your sign-in with agy usage in Terminal."
            case .timeout: return "Antigravity timed out. Try refreshing."
            case .noQuota: return "Antigravity returned no account quotas. Check your plan and sign-in with agy usage."
            }
        }
    }

    private struct Response: Decodable {
        struct Command: Decodable {
            struct Payload: Decodable {
                struct Group: Decodable {
                    struct Bucket: Decodable {
                        let name: String?
                        let window: String?
                        let remainingFraction: Double?
                        let remainingCount: Int?
                        let resetTime: String?
                    }
                    let name: String
                    let description: String?
                    let buckets: [Bucket]
                }
                let groups: [Group]
            }
            let name: String
            let data: Payload
        }
        let status: String?
        let command: Command
    }

    static func parse(_ data: Data) throws -> [UsageLimit] {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let response = try? decoder.decode(Response.self, from: data),
              response.command.name == "usage", response.status == nil || response.status == "SUCCESS"
        else { throw Failure.unavailable }
        let iso = ISO8601DateFormatter()
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var rows = [UsageLimit]()
        for group in response.command.data.groups {
            for bucket in group.buckets {
                let fraction = bucket.remainingFraction.flatMap { (0...1).contains($0) ? $0 : nil }
                let count = bucket.remainingCount.flatMap { $0 >= 0 ? $0 : nil }
                guard fraction != nil || count != nil else { continue }
                let reset = bucket.resetTime.flatMap { iso.date(from: $0) ?? precise.date(from: $0) }
                let name = bucket.name?.replacingOccurrences(of: " Remaining", with: "", options: .caseInsensitive)
                let window = name ?? bucket.window?.capitalized ?? "Limit"
                let detail = group.description?.replacingOccurrences(of: "Models within this group: ", with: "")
                rows.append(.init(title: "\(group.name) · \(window)", remaining: fraction.map { $0 * 100 },
                                  count: count, reset: reset, detail: detail))
            }
        }
        guard !rows.isEmpty else { throw Failure.noQuota }
        return rows
    }

    static func read(executable: URL? = nil) throws -> [UsageLimit] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let paths = [home.path + "/.gemini/bin/agy", home.path + "/.local/bin/agy",
                     "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
        let urls = paths.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath() }
        guard let cli = executable ?? urls.first(where: {
            FileManager.default.isExecutableFile(atPath: $0.path) && !$0.path.contains(".app/Contents/Resources/app/bin/")
        }) else { throw Failure.missing }
        let process = Process()
        process.executableURL = cli
        process.arguments = ["usage", "--json"]
        process.currentDirectoryURL = home
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        do { try process.run() } catch { throw Failure.unavailable }
        let deadline = Date().addingTimeInterval(15)
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 15, execute: timeout)
        defer {
            timeout.cancel()
            try? pipe.fileHandleForReading.close()
            if process.isRunning { process.terminate() }
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Date() >= deadline ? Failure.timeout : Failure.unavailable
        }
        return try parse(data)
    }
}
