import Foundation

struct AgentQuotaWindow: Identifiable, Equatable, Sendable {
    let bucket: String
    let minutes: Int?
    let remaining: Double
    let reset: Date?
    let observed: Date
    var capacity: Double? = nil
    // A provider may rename a model group while keeping its quota bucket unchanged.
    var bucketKey: String? = nil

    var id: String { "\(bucketKey ?? bucket):\(minutes ?? 0)" }

    func isCurrent(at now: Date) -> Bool {
        let age = now.timeIntervalSince(observed)
        return (0..<3600).contains(age) && (reset.map { $0 > now } ?? true)
    }
}

struct AgentQuotaAccount: Identifiable, Equatable, Sendable {
    // Source-issued identity, or a local profile when the identity cannot be verified.
    let id: String
    let identified: Bool
    let windows: [AgentQuotaWindow]
    var usageAllowed: Bool? = nil

    func status(at now: Date) -> QuotaReadingStatus {
        let current = windows.filter { $0.isCurrent(at: now) }
        if let usageAllowed {
            guard !current.isEmpty, current.count == windows.count else { return .pending }
            return usageAllowed ? .available : .limited
        }
        if current.contains(where: { $0.remaining == 0 }) { return .limited }
        return !current.isEmpty && current.count == windows.count ? .available : .pending
    }
}

enum QuotaReadingStatus { case available, limited, pending }

struct AgentQuotaGroup: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let supported: Bool
    let accounts: [AgentQuotaAccount]

    var knownAccounts: Int { accounts.filter(\.identified).count }
    func available(at now: Date) -> Int { accounts.filter { $0.identified && $0.status(at: now) == .available }.count }
    func needsAttention(at now: Date) -> Bool {
        supported && (accounts.isEmpty || accounts.contains { $0.status(at: now) != .available })
    }

    func firstReset(at now: Date) -> (index: Int, window: AgentQuotaWindow)? {
        accounts.enumerated().flatMap { index, account in
            account.windows.filter { $0.isCurrent(at: now) && $0.reset != nil }.map { (index, $0) }
        }.min { ($0.1.reset ?? .distantFuture) < ($1.1.reset ?? .distantFuture) }
    }

    // Only combine complete, comparable windows with explicit independent identities and capacities.
    func combinedWindows(at now: Date) -> [AgentQuotaWindow]? {
        guard accounts.count > 1 else { return accounts.first?.windows ?? [] }
        guard accounts.allSatisfy(\.identified), let first = accounts.first, !first.windows.isEmpty else { return nil }
        let ids = Set(first.windows.map(\.id))
        guard accounts.allSatisfy({ Set($0.windows.map(\.id)) == ids }) else { return nil }
        var result: [AgentQuotaWindow] = []
        for window in first.windows {
            let values = accounts.flatMap(\.windows).filter { $0.id == window.id }
            guard values.count == accounts.count, values.allSatisfy({ $0.isCurrent(at: now) && ($0.capacity ?? 0) > 0 })
            else { return nil }
            let total = values.reduce(0) { $0 + ($1.capacity ?? 0) }
            let remaining = values.reduce(0) { $0 + $1.remaining * (($1.capacity ?? 0) / total) }
            guard total.isFinite, remaining.isFinite else { return nil }
            result.append(
                .init(
                    bucket: window.bucket, minutes: window.minutes, remaining: remaining,
                    reset: values.compactMap(\.reset).min(), observed: values.map(\.observed).min() ?? now))
        }
        return result
    }
}

extension AgentQuotaWindow {
    func title(_ language: AppLanguage) -> String {
        let period: String
        switch minutes {
        case 300: period = language.quotaText("5 小时", "5 hours")
        case 10080: period = language.quotaText("7 天", "7 days")
        case 1440: period = language.quotaText("24 小时", "24 hours")
        case let m?: period = language.quotaText("\(m) 分钟", "\(m) min")
        case nil: return bucket.replacingOccurrences(of: "_", with: " ")
        }
        switch bucket {
        case "codex", "claude": return period
        case "gemini-5h", "gemini-weekly": return "Gemini · \(period)"
        case "3p-5h", "3p-weekly": return "Claude / GPT · \(period)"
        default: return "\(bucket) · \(period)"
        }
    }
}

extension AgentQuotaAccount {
    var isActiveAntigravityProfile: Bool { !identified && id == AntigravityQuotaReader.currentProfileID }

    func label(index: Int, language: AppLanguage) -> String {
        if isActiveAntigravityProfile { return language.quotaText("当前桌面账号", "Active desktop account") }
        if identified {
            let number = id.hasPrefix("account-") ? String(id.dropFirst(8)) : String(index + 1)
            return language.quotaText("账号 \(number)", "Account \(number)")
        }
        return language.quotaText("本地配置 \(index + 1)", "Profile \(index + 1)")
    }
}
