import Foundation

struct CodexRelayQuota {
    let status: Sub2APIStatus
    let snapshot: Sub2APIPoolSnapshot?

    init(status: Sub2APIStatus, snapshot: Sub2APIPoolSnapshot?) {
        self.status = status
        switch status {
        case .connected, .syncing, .failed: self.snapshot = snapshot
        case .disconnected, .connecting, .requiresTwoFactor: self.snapshot = nil
        }
    }

    var needsAttention: Bool {
        if case .failed = status { return true }
        guard let snapshot else { return !status.isBusy }
        return snapshot.displayedRemainingFraction == nil || snapshot.effectiveCapacity.availableAccounts == 0
            || snapshot.effectiveCapacity.windowLimitedAccounts > 0 || snapshot.unavailableAccounts > 0
    }

    func statusText(_ language: AppLanguage) -> String? {
        switch status {
        case .disconnected: return Localizer.text(.notConfigured, language: language)
        case .connecting, .syncing: return Localizer.text(.syncing, language: language)
        case .requiresTwoFactor: return language.quotaText("等待二次验证", "Awaiting verification")
        case .failed(let error):
            let prefix = snapshot == nil ? "" : language.quotaText("上次读数 · ", "Last reading · ")
            return prefix + error.message(language: language)
        case .connected:
            if snapshot?.requiresCapacityConfiguration == true {
                return Localizer.text(.unconfiguredCapacity, language: language)
            }
            return snapshot?.displayedRemainingFraction == nil ? Localizer.text(.noWindowData, language: language) : nil
        }
    }
}
