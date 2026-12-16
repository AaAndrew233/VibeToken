import SwiftUI

struct RelayQuotaPage: View {
    @Bindable var state: AppState
    @Binding var platform: RelayPlatform
    let configure: () -> Void
    @State private var available = true
    private var language: AppLanguage { state.language }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if state.antigravityRelayQuota.isVisible {
                RelayPlatformPicker(antigravity: Binding(get: { platform == .antigravity }, set: { platform = $0 ? .antigravity : .codex }),
                                    quota: state.antigravityRelayQuota)
                    .padding(.horizontal, 24).padding(.bottom, 12)
            }
            if platform == .antigravity {
                ScrollView { AntigravityRelayPanel(quota: state.antigravityRelayQuota, language: language).padding(.horizontal, 24) }
            } else {
                codexPage
            }
        }
    }

    private var codexPage: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let pool = state.sub2APIPoolSnapshot {
                Text(language.quotaText("Sub2API 账号池", "Sub2API account pool")).font(InkType.section).padding(
                    .horizontal, 24)
                HStack(alignment: .top, spacing: 12) {
                    summary(
                        language.quotaText("可用 / 可调度范围", "Available / eligible"),
                        "\(pool.effectiveCapacity.availableAccounts) / \(pool.displayedAvailableAccountTotal)",
                        pool.plans.map { "\($0.plan) \($0.availableAccountCount)" }.joined(separator: " · "))
                    Divider()
                    summary(
                        pool.pendingCapacityAccounts > 0
                            ? language.quotaText("有效剩余额度 · 部分估算", "Effective capacity · partial estimate")
                            : language.quotaText("有效剩余额度 · 估算", "Effective capacity · estimate"),
                        pool.displayedRemainingFraction?.formatted(.percent.precision(.fractionLength(0...1))) ?? "—",
                        pool.windowText ?? state.text(.noWindowData))
                    Divider()
                    summary(
                        state.text(.nextRecovery),
                        Sub2APIQuotaResetFormatter.string(
                            from: pool.effectiveCapacity.nextRecoveryAt, language: language), recoveryOwner(pool))
                }.padding(14).inkPanel().padding(.horizontal, 24)
                    .padding(.vertical, 12).fixedSize(horizontal: false, vertical: true)
                if let message = state.codexRelayQuota.statusText(language) {
                    Text(message).font(.callout).foregroundStyle(.secondary).padding(
                        .horizontal, 24)
                }
            } else {
                Sub2APIPoolSection(state: state, onConfigure: configure)
            }
            let options = state.sub2APIAccountCapacityOptions
            if state.sub2APIConnection != nil || !options.isEmpty {
                let active = options.filter(\.isAvailableForDisplay)
                let inactive = options.filter { !$0.isAvailableForDisplay }
                HStack {
                    Picker("", selection: $available) {
                        Text(language.quotaText("可用", "Available") + " \(active.count)").tag(true)
                        Text(language.quotaText("不可用", "Unavailable") + " \(inactive.count)").tag(false)
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    Spacer()
                    Button(state.text(.configureAccountCapacity), action: configure)
                }.padding(.horizontal, 24).padding(.vertical, 9)
                HStack(spacing: 16) {
                    Text(state.text(.account)).frame(maxWidth: .infinity, alignment: .leading)
                    Text(state.text(.detectedPlan)).frame(width: 110, alignment: .leading)
                    Text(language.quotaText("5 小时剩余", "5-hour remaining")).frame(width: 130, alignment: .leading)
                    Text(language.quotaText("7 天剩余", "Weekly remaining")).frame(width: 130, alignment: .leading)
                    Text(state.text(.capacityType)).frame(width: 82, alignment: .leading)
                }.font(InkType.label).foregroundStyle(QuotaInk.muted).padding(.horizontal, 24).padding(.vertical, 8)
                    .background(QuotaInk.inset)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(available ? active : inactive) { account in
                            HStack(spacing: 16) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(account.displayName ?? "\(state.text(.account)) \(account.id)")
                                        .font(InkType.row).lineLimit(1)
                                    if !account.isAvailableForDisplay {
                                        Text(
                                            state.text(
                                                account.runtimeStatus == .rateLimited
                                                    ? .accountRateLimited
                                                    : account.unavailableReason?.localizationKey
                                                        ?? (account.quotaStatus.isExhausted
                                                            ? .accountQuotaExhausted : .accountUnavailable))
                                        ).font(.caption).foregroundStyle(QuotaInk.muted)
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                Text(account.proPlan?.displayName ?? account.detectedPlan).frame(
                                    width: 110, alignment: .leading)
                                relayMeter(account, weekly: false).frame(width: 130, alignment: .leading)
                                relayMeter(account, weekly: true).frame(width: 130, alignment: .leading)
                                Text(weight(account)).font(.callout).frame(width: 82, alignment: .leading)
                            }.padding(.horizontal, 24).frame(minHeight: 64)
                            Divider()
                        }
                        if (available ? active : inactive).isEmpty {
                            Text(state.text(.noAccountsFound)).foregroundStyle(QuotaInk.muted).padding()
                        }
                    }
                }
                if let pool = state.sub2APIPoolSnapshot {
                    Divider()
                    Text(
                        "\(state.text(.skipCapacityAggregation)) \(pool.skippedCapacityAccounts) · \(state.text(.excludedShadows)) \(pool.excludedShadowAccounts)"
                    ).font(.caption).foregroundStyle(QuotaInk.muted).padding(.horizontal, 24).padding(.vertical, 8)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func summary(_ title: String, _ value: String, _ hint: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(InkType.label).foregroundStyle(QuotaInk.muted)
            Text(value).font(InkType.figure(30)).lineLimit(1).minimumScaleFactor(0.72)
            Text(hint).font(.caption).foregroundStyle(QuotaInk.muted)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func recoveryOwner(_ pool: Sub2APIPoolSnapshot) -> String {
        guard let date = pool.effectiveCapacity.nextRecoveryAt else { return "" }
        return state.sub2APIAccountCapacityOptions.first { $0.nextRecoveryAt == date }?.displayName ?? ""
    }

    private func weight(_ option: Sub2APIAccountCapacityOption) -> String {
        if option.selectedTier == .excluded { return language.quotaText("略过", "Skipped") }
        if let multiplier = option.selectedTier?.multiplier { return "\(Int(multiplier))×" }
        return option.detectedPlan.lowercased() == "plus" ? "1×" : "—"
    }

    @ViewBuilder private func relayMeter(_ account: Sub2APIAccountCapacityOption, weekly: Bool) -> some View {
        switch account.quotaPresentation {
        case .current(let short, let week, let shortReset, let weekReset):
            meter(weekly ? week : short, weekly ? weekReset : shortReset, weekly)
        case .weekly(let week, let reset): if weekly { meter(week, reset, true) } else { Text("—") }
        case .stale, .unobserved:
            if let window = account.partialWindow, window.weekly == weekly {
                meter(window.remainingPercent, window.resetAt, weekly)
            } else {
                Text(state.text(account.quotaPresentation == .stale ? .staleData : .noWindowData)).font(.caption)
            }
        }
    }

    private func meter(_ value: Double, _ reset: Date?, _ weekly: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            QuotaMeter(title: weekly ? "7d" : "5h", percent: value, longWindow: weekly, language: language)
            if let reset {
                Text(Sub2APIQuotaResetFormatter.string(from: reset, language: language)).font(.caption).foregroundStyle(
                    QuotaInk.muted)
            }
        }
    }
}
