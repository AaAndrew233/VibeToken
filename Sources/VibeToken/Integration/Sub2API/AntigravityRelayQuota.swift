import Foundation

struct AntigravityRelayAccount: Identifiable, Sendable, Equatable {
    let id: Int64
    let name: String?
    var runtime: Sub2APIAccountRuntimeStatus
    var windows: [AgentQuotaWindow] = []
}

enum AntigravityRelayQuota: Equatable, Sendable {
    case accounts([AntigravityRelayAccount])
    case failed(Sub2APIError)

    var accounts: [AntigravityRelayAccount] {
        if case .accounts(let accounts) = self { return accounts }
        return []
    }

    var isVisible: Bool { self != .accounts([]) }

    func poolEstimates(at now: Date) -> [AntigravityPoolEstimate] {
        var groups: [String: AntigravityPoolEstimate] = [:]
        var seenAccounts = Set<Int64>()
        for account in accounts where seenAccounts.insert(account.id).inserted {
            var counted = Set<String>()
            var shortByGroup: [String: Double] = [:]
            var weekByGroup: [String: Double] = [:]
            for window in account.windows where window.minutes == 300 || window.minutes == 10_080 {
                let key = window.bucketKey ?? window.bucket
                if groups[key] == nil { groups[key] = .init(id: key, name: window.bucket) }
                guard window.isCurrent(at: now), (0...100).contains(window.remaining),
                      counted.insert(window.id).inserted else { continue }
                let remaining = account.runtime == .available ? window.remaining : 0
                if window.minutes == 300 {
                    shortByGroup[key] = remaining
                    groups[key]?.fiveHour.include(remaining, reset: window.reset)
                } else {
                    weekByGroup[key] = remaining
                    groups[key]?.sevenDay.include(remaining, reset: window.reset)
                }
            }
            // The limiting window belongs to this account, not to the pool averages.
            for (key, short) in shortByGroup {
                if let week = weekByGroup[key] {
                    groups[key]?.effective.include(min(short, week), reset: nil)
                }
            }
        }
        return groups.values.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }
}

struct AntigravityPoolEstimate: Identifiable {
    let id: String
    let name: String
    var effective = Window()
    var fiveHour = Window()
    var sevenDay = Window()

    struct Window {
        private var sum = 0.0
        private(set) var count = 0
        private(set) var earliestReset: Date?
        var percent: Double? { count == 0 ? nil : sum / Double(count) }

        fileprivate mutating func include(_ remaining: Double, reset: Date?) {
            sum += remaining
            count += 1
            if let reset { earliestReset = min(earliestReset ?? reset, reset) }
        }
    }
}

// Decode quota fields only. In particular, do not retain raw upstream error bodies.
struct AntigravityRelayUsage: Decodable, Sendable {
    struct Group: Decodable {
        let key: String?
        let name: String?
        let windows: [Window]?
    }
    struct Window: Decodable {
        let window: String?
        let utilization: Double?
        let resets_at: String?
    }
    struct Model: Decodable {
        let utilization: Double?
        let reset_time: String?
    }
    let updated_at: String?
    let antigravity_quota_groups: [Group]?
    let antigravity_quota: [String: Model]?
    let is_forbidden: Bool?
    let error_code: String?

    func apply(to account: inout AntigravityRelayAccount, receivedAt: Date) {
        if is_forbidden == true { account.runtime = .unavailable }
        guard is_forbidden != true, error_code?.isEmpty != false else { return }
        let observed = updated_at.flatMap(Sub2APIAccountPayload.parseDate) ?? receivedAt
        func reading(_ name: String, _ minutes: Int?, _ used: Double?, _ reset: String?) -> AgentQuotaWindow? {
            guard !name.isEmpty, let used, used.isFinite, (0...100).contains(used) else { return nil }
            return .init(bucket: name, minutes: minutes, remaining: 100 - used,
                         reset: reset.flatMap(Sub2APIAccountPayload.parseDate), observed: observed)
        }
        var seen = Set<String>()
        for group in antigravity_quota_groups ?? [] {
            let name = group.name.flatMap { $0.isEmpty ? nil : $0 } ?? group.key ?? ""
            for window in group.windows ?? [] {
                let minutes: Int
                switch window.window {
                case "5h": minutes = 300
                case "weekly": minutes = 10_080
                default: continue
                }
                if var item = reading(name, minutes, window.utilization, window.resets_at) {
                    item.bucketKey = group.key.flatMap { $0.isEmpty ? nil : $0 }
                    if seen.insert(item.id).inserted { account.windows.append(item) }
                }
            }
        }
        // Older servers only report per-model values, without an identifiable window length.
        if account.windows.isEmpty, let models = antigravity_quota {
            for (name, model) in models.sorted(by: { $0.key < $1.key }) {
                if let item = reading(name, nil, model.utilization, model.reset_time) { account.windows.append(item) }
            }
        }
    }
}
