import Foundation

// Read only the recent, complete quota records. Keep the filtered result, never the raw log.
struct LocalQuotaTailCache: Sendable {
    private struct Entry: Sendable {
        let modified: Date
        let size: Int
        let records: [String: [AgentQuotaWindow]]
    }
    private var cache: [URL: Entry] = [:]

    mutating func accounts(files: [URL], kind: LocalQuotaLog, profile: String) -> [AgentQuotaAccount] {
        var active: [URL: Entry] = [:]
        var readings: [String: [String: AgentQuotaWindow]] = [:]
        for file in files.prefix(4) {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
                attrs[.type] as? FileAttributeType == .typeRegular, let modified = attrs[.modificationDate] as? Date,
                let size = attrs[.size] as? Int
            else { continue }
            let entry: Entry
            if let old = cache[file], old.modified == modified, old.size == size {
                entry = old
            } else {
                guard let records = try? kind.read(file) else { continue }
                entry = Entry(modified: modified, size: size, records: records)
            }
            active[file] = entry
            for (identity, windows) in entry.records {
                for window in windows
                where readings[identity]?[window.id].map({ $0.observed >= window.observed }) != true {
                    readings[identity, default: [:]][window.id] = window
                }
            }
        }
        cache = active
        return readings.keys.sorted().map { key in
            AgentQuotaAccount(
                id: key.isEmpty ? profile : key, identified: !key.isEmpty,
                windows: (readings[key] ?? [:]).values.sorted { ($0.minutes ?? 0, $0.id) < ($1.minutes ?? 0, $1.id) })
        }
    }
}

enum LocalQuotaLog {
    case codex, copilot

    private struct Header: Decodable {
        struct Metadata: Decodable { let modelProvider: String? }
        let type: String
        let payload: Metadata?
    }
    private struct Record: Decodable {
        struct Payload: Decodable {
            struct Limits: Decodable {
                struct Window: Decodable {
                    let usedPercent: Double
                    let windowMinutes: Int?
                    let resetsAt: Double?
                }
                let limitId: String?
                let primary: Window?
                let secondary: Window?
                let planType: String?
            }
            let type: String?
            let rateLimits: Limits?
        }
        struct Copilot: Decodable {
            struct Budget: Decodable {
                let remainingPercentage: Double
                let resetDate: String?
                let isUnlimitedEntitlement: Bool?
            }
            let quotaSnapshots: [String: Budget]?
        }
        let type: String
        let timestamp: String
        let payload: Payload?
        let data: Copilot?
    }

    fileprivate func read(_ url: URL) throws -> [String: [AgentQuotaWindow]] {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let decoder = JSONDecoder()
        if self == .codex {
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            // session_meta can include large instructions. Only decode its provider field.
            let head = try handle.read(upToCount: 512 * 1024) ?? Data()
            guard let newline = head.firstIndex(of: 10),
                let header = try? decoder.decode(Header.self, from: head[..<newline]),
                header.type == "session_meta", header.payload?.modelProvider == "openai"
            else { return [:] }
        }
        let end = try handle.seekToEnd()
        let limit: UInt64 = 512 * 1024
        let offset = end > limit ? end - limit : 0
        try handle.seek(toOffset: offset)
        let tail = try handle.read(upToCount: Int(limit)) ?? Data()
        var lines = tail.split(separator: 10, omittingEmptySubsequences: false).dropLast()
        if offset > 0 { lines = lines.dropFirst() }
        var windows: [String: AgentQuotaWindow] = [:]
        let marker = Data((self == .codex ? "\"rate_limits\"" : "\"quotaSnapshots\"").utf8)
        for line in lines.reversed() where line.range(of: marker) != nil {
            guard let event = try? decoder.decode(Record.self, from: line),
                let date = LocalUsageValue.date(event.timestamp)
            else { continue }
            let parsed: [AgentQuotaWindow]
            switch self {
            case .codex:
                guard event.type == "event_msg", event.payload?.type == "token_count",
                    let limits = event.payload?.rateLimits,
                    let plan = limits.planType, !plan.isEmpty, plan != "unknown"
                else { continue }
                let bucket = limits.limitId ?? "codex"
                guard Self.safeBucket(bucket) else { continue }
                parsed = [limits.primary, limits.secondary].compactMap { raw in
                    guard let raw, let minutes = raw.windowMinutes, minutes > 0, (0...100).contains(raw.usedPercent)
                    else { return nil }
                    return .init(
                        bucket: bucket, minutes: minutes, remaining: 100 - raw.usedPercent,
                        reset: raw.resetsAt.map(Date.init(timeIntervalSince1970:)), observed: date)
                }
            case .copilot:
                guard event.type == "assistant.usage", let budgets = event.data?.quotaSnapshots else { continue }
                parsed = budgets.compactMap { key, raw in
                    guard Self.safeBucket(key), raw.isUnlimitedEntitlement != true,
                        (0...100).contains(raw.remainingPercentage)
                    else { return nil }
                    return .init(
                        bucket: key, minutes: nil, remaining: raw.remainingPercentage,
                        reset: LocalUsageValue.date(raw.resetDate), observed: date)
                }
            }
            for window in parsed where windows[window.id] == nil { windows[window.id] = window }
        }
        return windows.isEmpty ? [:] : ["": Array(windows.values)]
    }

    static func safeBucket(_ name: String) -> Bool {
        (1...48).contains(name.utf8.count)
            && name.utf8.allSatisfy { byte in
                (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte)
                    || [45, 95, 46].contains(byte)
            }
    }
}
