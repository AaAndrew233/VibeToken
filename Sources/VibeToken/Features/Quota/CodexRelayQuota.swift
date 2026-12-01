import SwiftUI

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

struct CodexRelayQuotaCard: View {
    let relay: CodexRelayQuota
    let language: AppLanguage
    let compact: Bool
    let openRelay: () -> Void

    var body: some View {
        Button(action: openRelay) {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(language.quotaText("Codex · 中转", "Codex · Relay")).font(InkType.row)
                    Spacer()
                    if let pool = relay.snapshot {
                        let counts = "\(pool.effectiveCapacity.availableAccounts) / \(pool.displayedAvailableAccountTotal)"
                        Text(language.quotaText("可用 / 可调度 \(counts)", "Available / eligible \(counts)"))
                            .font(InkType.label).monospacedDigit().foregroundStyle(QuotaInk.muted)
                    }
                    Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(QuotaInk.muted)
                }
                if let pool = relay.snapshot, let balance = pool.displayedRemainingFraction {
                    QuotaMeter(
                        title: pool.hasEstimatedWeights ? language.quotaText("有效剩余（估算）", "Effective remaining (est.)")
                            : language.quotaText("有效剩余", "Effective remaining"),
                        percent: balance * 100, longWindow: false, language: language)
                    HStack(spacing: 14) {
                        if let short = pool.fiveHour.remainingFraction { window("5h", short) }
                        if let week = pool.sevenDay.remainingFraction { window("7d", week) }
                    }.font(.caption).monospacedDigit().foregroundStyle(QuotaInk.muted)
                }
                if let date = relay.snapshot?.effectiveCapacity.nextRecoveryAt {
                    Text(Localizer.text(.nextRecovery, language: language) + " "
                        + Sub2APIQuotaResetFormatter.string(from: date, language: language))
                        .font(.caption).foregroundStyle(QuotaInk.muted)
                }
                if let message = relay.statusText(language) {
                    Text(message).font(.callout).foregroundStyle(QuotaInk.muted)
                }
            }
            .padding(.horizontal, compact ? 0 : 24).padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityHint(language.quotaText("查看中转账号明细", "View relay account details"))
    }

    private func window(_ label: String, _ fraction: Double) -> some View {
        Text("\(label) \(fraction.formatted(.percent.precision(.fractionLength(0...1))))")
    }
}
