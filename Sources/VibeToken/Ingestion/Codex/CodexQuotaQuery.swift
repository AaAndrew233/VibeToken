import Darwin
import Foundation

// A short-lived stdio client. Only the Codex executable handles authentication.
enum CodexQuotaQuery {
    enum Failure: Error { case missingCLI, offline, timeout, notSignedIn }

    static func read(home: URL) async throws -> AgentQuotaAccount {
        let candidates = [
            "/Applications/Codex.app/Contents/Resources/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/codex").path,
        ]
        guard let path = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw Failure.missingCLI
        }
        return try await Task.detached(priority: .utility) {
            try query(executable: URL(fileURLWithPath: path), home: home)
        }.value
    }

    static func query(executable: URL, home: URL, timeout: TimeInterval = 8) throws -> AgentQuotaAccount {
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = executable
        // Subscription limits belong to the ChatGPT account even when inference uses a custom provider.
        // Scope the override to this read-only query process; Codex keeps the user's routing configuration.
        process.arguments = ["app-server", "-c", "model_provider=\"openai\""]
        var environment = ProcessInfo.processInfo.environment
        environment["CODEX_HOME"] = home.path
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer {
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            try? output.fileHandleForReading.close()
        }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var pending = Data()
        var received = 0
        func send(_ message: [String: Any]) throws {
            var data = try JSONSerialization.data(withJSONObject: message)
            data.append(10)
            try input.fileHandleForWriting.write(contentsOf: data)
        }
        func response(_ id: Int) throws -> [String: Any] {
            while ProcessInfo.processInfo.systemUptime < deadline {
                while let split = pending.firstIndex(of: 10) {
                    let line = pending[..<split]
                    pending = Data(pending.dropFirst(line.count + 1))
                    guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                        json["id"] as? Int == id
                    else { continue }
                    guard let result = json["result"] as? [String: Any] else { throw Failure.offline }
                    return result
                }
                var descriptor = pollfd(
                    fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
                let wait = max(1, Int32((deadline - ProcessInfo.processInfo.systemUptime) * 1000))
                let polled = poll(&descriptor, 1, wait)
                if polled < 0 && errno == EINTR { continue }
                guard polled > 0 else { throw polled == 0 ? Failure.timeout : Failure.offline }
                var bytes = [UInt8](repeating: 0, count: 8192)
                let count = Darwin.read(descriptor.fd, &bytes, bytes.count)
                guard count > 0 else { throw Failure.offline }
                received += count
                guard received <= 512 * 1024 else { throw Failure.offline }
                pending.append(contentsOf: bytes.prefix(count))
            }
            throw Failure.timeout
        }
        try send(["id": 1, "method": "initialize", "params": ["clientInfo": ["name": "vibetoken", "version": "1"]]])
        _ = try response(1)
        try send(["method": "initialized"])
        try send(["id": 2, "method": "account/read", "params": ["refreshToken": false]])
        guard let account = try response(2)["account"] as? [String: Any], account["type"] as? String == "chatgpt" else {
            throw Failure.notSignedIn
        }
        try send(["id": 3, "method": "account/rateLimits/read"])
        return try decode(
            try JSONSerialization.data(withJSONObject: response(3)), profile: StableHash.string(home.path), now: Date())
    }

    static func decode(_ data: Data, profile: String, now: Date) throws -> AgentQuotaAccount {
        struct Result: Decodable {
            struct Limit: Decodable {
                struct Window: Decodable {
                    let usedPercent: Double
                    let windowDurationMins: Int?
                    let resetsAt: Double?
                }
                let limitId: String?
                let primary: Window?
                let secondary: Window?
            }
            let accountId: String?
            let ordinaryUsageAllowed: Bool?
            let rateLimits: Limit?
            let rateLimitsByLimitId: [String: Limit]?
        }
        let result = try JSONDecoder().decode(Result.self, from: data)
        var buckets = result.rateLimitsByLimitId ?? [:]
        if let legacy = result.rateLimits {
            let id = legacy.limitId ?? "codex"
            if buckets[id] == nil { buckets[id] = legacy }
        }
        var windows: [AgentQuotaWindow] = []
        for key in buckets.keys.sorted() where LocalQuotaLog.safeBucket(key) {
            guard let bucket = buckets[key] else { continue }
            for raw in [bucket.primary, bucket.secondary].compactMap({ $0 }) {
                guard let minutes = raw.windowDurationMins, minutes > 0, (0...100).contains(raw.usedPercent) else {
                    continue
                }
                let window = AgentQuotaWindow(
                    bucket: key, minutes: minutes, remaining: 100 - raw.usedPercent,
                    reset: raw.resetsAt.map(Date.init(timeIntervalSince1970:)), observed: now)
                if !windows.contains(where: { $0.id == window.id }) { windows.append(window) }
            }
        }
        let identity = result.accountId.flatMap { $0.isEmpty ? nil : StableHash.string($0) }
        return .init(
            id: identity ?? profile, identified: identity != nil, windows: windows,
            usageAllowed: result.ordinaryUsageAllowed)
    }
}
