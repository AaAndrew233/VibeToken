import SwiftUI

struct RelayPlatformPicker: View {
    @Binding var antigravity: Bool
    let quota: AntigravityRelayQuota
    var body: some View {
        Picker("", selection: $antigravity) {
            Text(verbatim: "Codex").tag(false)
            Text(verbatim: quota.accounts.isEmpty ? "Antigravity" : "Antigravity · \(quota.accounts.count)").tag(true)
        }.pickerStyle(.segmented).labelsHidden().fixedSize()
    }
}

struct AntigravityRelayCard: View {
    let quota: AntigravityRelayQuota
    let language: AppLanguage
    let compact: Bool
    let now: Date
    let openRelay: () -> Void

    var body: some View {
        let accounts = quota.accounts
        let estimates = quota.poolEstimates(at: now)
        let counts = "\(accounts.count { $0.runtime == .available }) / \(accounts.count)"
        RelaySummaryCard(title: language.quotaText("Antigravity · 中转", "Antigravity · Relay"),
                         count: language.quotaText("可调度 / 总账号 \(counts)", "Eligible / total \(counts)"),
                         language: language, compact: compact, openRelay: openRelay) {
            if estimates.isEmpty {
                Text(language.quotaText("暂无 5 小时或 7 天读数", "No 5-hour or weekly readings"))
                    .font(.callout).foregroundStyle(QuotaInk.muted)
            }
            ForEach(estimates) { group in
                AntigravityGroupBalance(group: group, totalAccounts: accounts.count, language: language)
            }
        }
    }
}

private struct AntigravityGroupBalance: View {
    let group: AntigravityPoolEstimate
    let totalAccounts: Int
    let language: AppLanguage

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            RelayBalanceSummary(title: group.name + " · " + language.quotaText("有效剩余（等权估算）", "Effective remaining (est.)"),
                               effective: group.effective.percent, short: group.fiveHour.percent, week: group.sevenDay.percent,
                               language: language)
            if group.effective.count < totalAccounts {
                let counts = "\(group.effective.count)/\(totalAccounts)"
                Text(language.quotaText("双窗口覆盖 \(counts) 个账号", "Both windows reported: \(counts) accounts"))
                    .font(.caption).foregroundStyle(QuotaInk.muted)
            }
        }
    }
}

struct AntigravityRelayPanel: View {
    let quota: AntigravityRelayQuota
    let language: AppLanguage

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { tick in
            LazyVStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(language.quotaText("Antigravity · 中转", "Antigravity · Relay")).font(InkType.row)
                        .accessibilityIdentifier("antigravity-relay-details")
                    Spacer()
                    if !quota.accounts.isEmpty {
                        Text(language.quotaText("\(quota.accounts.count) 个账号", "Accounts: \(quota.accounts.count)"))
                            .font(InkType.label).foregroundStyle(QuotaInk.muted)
                    }
                }
                if case .failed(let error) = quota {
                    Text(error.message(language: language)).font(.callout).foregroundStyle(QuotaInk.clay)
                }
                let estimates = quota.poolEstimates(at: tick.date)
                if !quota.accounts.isEmpty {
                    poolSummary(estimates)
                }
                ForEach(quota.accounts) { account in
                    AntigravityRelayAccountRow(account: account, now: tick.date, language: language)
                }
            }
        }
    }

    private func poolSummary(_ estimates: [AntigravityPoolEstimate]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(language.quotaText("中转池汇总", "Pool summary")).font(InkType.row)
                Spacer()
            }
            if estimates.isEmpty {
                Text(language.quotaText("暂无可汇总的 5 小时或 7 天读数", "No 5-hour or weekly readings to combine"))
                    .font(.caption).foregroundStyle(QuotaInk.muted)
            }
            ForEach(estimates) { group in
                VStack(alignment: .leading, spacing: 4) {
                    AntigravityGroupBalance(group: group, totalAccounts: quota.accounts.count, language: language)
                    HStack(alignment: .top, spacing: 16) {
                        windowNotes(group.fiveHour, weekly: false)
                        windowNotes(group.sevenDay, weekly: true)
                    }
                }
            }
        }.padding(.vertical, 4)
    }

    private func windowNotes(_ window: AntigravityPoolEstimate.Window, weekly: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            let coverage = "\(window.count)/\(quota.accounts.count)"
            Text((weekly ? "7d" : "5h") + " · " + language.quotaText("覆盖 \(coverage) 个账号", "Coverage: \(coverage) accounts"))
            if let reset = window.earliestReset {
                Text(language.quotaText("最早重置 ", "First reset ") + Sub2APIQuotaResetFormatter.string(from: reset, language: language))
            }
        }.font(.caption).foregroundStyle(QuotaInk.muted).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct AntigravityRelayAccountRow: View {
    let account: AntigravityRelayAccount
    let now: Date
    let language: AppLanguage

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(account.name ?? "\(Localizer.text(.account, language: language)) #\(account.id)")
                    .font(InkType.row).lineLimit(1)
                if account.runtime != .available {
                    Text(Localizer.text(account.runtime == .rateLimited ? .accountRateLimited : .accountUnavailable,
                                        language: language)).font(.caption).foregroundStyle(QuotaInk.ochre)
                }
            }
            if account.windows.isEmpty {
                Text(Localizer.text(.noWindowData, language: language)).font(.caption).foregroundStyle(QuotaInk.muted)
            } else {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 8) {
                    ForEach(account.windows) { window in
                        VStack(alignment: .leading, spacing: 3) {
                            QuotaMeter(title: window.title(language), percent: window.isCurrent(at: now) ? window.remaining : nil,
                                       longWindow: window.minutes == 10_080, language: language)
                            if let reset = window.reset {
                                Text(language.quotaText("重置 ", "Resets ") + Sub2APIQuotaResetFormatter.string(from: reset, language: language))
                                    .font(.caption).foregroundStyle(QuotaInk.muted)
                            }
                        }
                    }
                }
            }
        }.padding(10).inkPanel()
    }
}
