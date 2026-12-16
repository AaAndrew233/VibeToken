import SwiftUI

struct CodexRelayQuotaCard: View {
    let relay: CodexRelayQuota
    let language: AppLanguage
    let compact: Bool
    let openRelay: () -> Void

    var body: some View {
        RelaySummaryCard(title: language.quotaText("Codex · 中转", "Codex · Relay"),
                         count: relay.snapshot.map {
                             let counts = "\($0.effectiveCapacity.availableAccounts) / \($0.displayedAvailableAccountTotal)"
                             return language.quotaText("可用 / 可调度 \(counts)", "Available / eligible \(counts)")
                         }, language: language, compact: compact, openRelay: openRelay) {
            if let pool = relay.snapshot, pool.totalCapacityAccounts > 0 {
                RelayBalanceSummary(
                    title: balanceTitle(pool),
                    effective: pool.displayedRemainingFraction.map { $0 * 100 },
                    short: pool.fiveHour.remainingFraction.map { $0 * 100 },
                    week: pool.sevenDay.remainingFraction.map { $0 * 100 }, language: language)
            }
            if let date = relay.snapshot?.effectiveCapacity.nextRecoveryAt {
                Text(Localizer.text(.nextRecovery, language: language) + " "
                    + Sub2APIQuotaResetFormatter.string(from: date, language: language))
                    .font(.caption).foregroundStyle(QuotaInk.muted)
            }
            if let message = relay.statusText(language) {
                Text(message).font(.callout).foregroundStyle(QuotaInk.muted)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func balanceTitle(_ pool: Sub2APIPoolSnapshot) -> String {
        if pool.pendingCapacityAccounts > 0, pool.displayedRemainingFraction != nil {
            return language.quotaText("有效剩余（部分估算）", "Effective remaining (partial est.)")
        }
        return pool.hasEstimatedWeights ? language.quotaText("有效剩余（估算）", "Effective remaining (est.)")
            : language.quotaText("有效剩余", "Effective remaining")
    }
}

struct RelaySummaryCard<Content: View>: View {
    let title: String
    let count: String?
    let language: AppLanguage
    let compact: Bool
    let openRelay: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        Button(action: openRelay) {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(title).font(InkType.row)
                    Spacer()
                    if let count {
                        Text(count).font(InkType.label).monospacedDigit().foregroundStyle(QuotaInk.muted)
                    }
                    Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(QuotaInk.muted)
                }
                content()
            }
            .padding(.horizontal, compact ? 0 : 24).padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityHint(language.quotaText("查看中转账号明细", "View relay account details"))
    }
}

struct RelayBalanceSummary: View {
    let title: String
    let effective: Double?
    let short: Double?
    let week: Double?
    let language: AppLanguage

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            QuotaMeter(title: title, percent: effective, longWindow: false, language: language)
            if short != nil || week != nil {
                HStack(spacing: 14) {
                    if let short { window("5h", short) }
                    if let week { window("7d", week) }
                }.font(.caption).monospacedDigit().foregroundStyle(QuotaInk.muted)
            }
        }
    }

    private func window(_ label: String, _ percent: Double) -> some View {
        Text("\(label) \((percent / 100).formatted(.percent.precision(.fractionLength(0...1))))")
    }
}
