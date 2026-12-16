import Foundation

struct CodexRelayQuota {
    let status: Sub2APIStatus
    let snapshot: Sub2APIPoolSnapshot?
    private let lastSuccessfulRefreshAt: Date?

    init(status: Sub2APIStatus, snapshot: Sub2APIPoolSnapshot?, lastSuccessfulRefreshAt: Date? = nil) {
        self.status = status
        self.lastSuccessfulRefreshAt = lastSuccessfulRefreshAt
        switch status {
        case .connected, .syncing, .failed: self.snapshot = snapshot
        case .disconnected, .connecting, .requiresTwoFactor: self.snapshot = nil
        }
    }

    var needsAttention: Bool {
        if case .failed = status { return true }
        guard let snapshot else { return !status.isBusy }
        return snapshot.pendingCapacityAccounts > 0 || snapshot.displayedRemainingFraction == nil
            || snapshot.effectiveCapacity.availableAccounts == 0
            || snapshot.effectiveCapacity.windowLimitedAccounts > 0 || snapshot.unavailableAccounts > 0
    }

    func statusText(_ language: AppLanguage) -> String? {
        switch status {
        case .disconnected: return Localizer.text(.notConfigured, language: language)
        case .connecting, .syncing: return readingStatus(Localizer.text(.syncing, language: language), language)
        case .requiresTwoFactor: return language.quotaText("等待二次验证", "Awaiting verification")
        case .failed(.usageRefreshIncomplete(let refreshed, let total)) where snapshot?.isPartialReadback == true:
            let label = language.quotaText("部分更新", "Partial update")
            return readingStatus("\(label) \(refreshed)/\(total)", language, isPartial: true)
        case .failed(let error): return readingStatus(error.message(language: language), language)
        case .connected:
            if let pending = snapshot?.pendingText(language) { return pending }
            return snapshot?.displayedRemainingFraction == nil ? Localizer.text(.noWindowData, language: language) : nil
        }
    }

    private func readingStatus(_ message: String, _ language: AppLanguage, isPartial: Bool = false) -> String {
        guard let snapshot else { return message }
        let date = snapshot.isPartialReadback ? snapshot.fetchedAt : lastSuccessfulRefreshAt ?? snapshot.fetchedAt
        let time = Sub2APIQuotaResetFormatter.string(from: date, language: language)
        let reading = isPartial ? time : language.quotaText("上次读数 ", "Last reading ") + time
        return [snapshot.pendingText(language), message, reading]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

extension Sub2APIPoolSnapshot {
    var windowText: String? {
        let windows = [("5h", fiveHour), ("7d", sevenDay)].compactMap { label, window in
            window.remainingFraction.map { label + " " + $0.formatted(.percent.precision(.fractionLength(0...1))) }
        }
        return windows.isEmpty ? nil : windows.joined(separator: " · ")
    }

    func pendingText(_ language: AppLanguage) -> String? {
        guard pendingCapacityAccounts > 0 else { return nil }
        var messages: [String] = []
        let waiting = missingWindowAccounts + staleWindowAccounts
        if waiting > 0 {
            messages.append(language.quotaText("部分账号待更新（\(waiting)）", "Pending updates: \(waiting)"))
        }
        if requiresCapacityConfiguration {
            messages.append(Localizer.text(.unconfiguredCapacity, language: language) + " \(unconfiguredCapacityAccounts)")
        }
        return messages.joined(separator: " · ")
    }
}
