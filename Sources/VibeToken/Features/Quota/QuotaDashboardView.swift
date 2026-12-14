import SwiftUI

enum RelayPlatform: Hashable { case codex, antigravity }

enum QuotaPage: Hashable {
    case agents
    case relay(RelayPlatform? = nil)

    func relayPlatform(antigravityVisible: Bool, prefersAntigravity: Bool) -> RelayPlatform {
        guard antigravityVisible else { return .codex }
        if case .relay(let platform?) = self { return platform }
        return prefersAntigravity ? .antigravity : .codex
    }
}

struct AgentQuotaList: View {
    let state: AppState
    let compact: Bool
    let openRelay: (RelayPlatform) -> Void
    private var groups: [AgentQuotaGroup] { state.agentQuotas }
    private var language: AppLanguage { state.language }
    @State private var expanded = Set<String>()
    @State private var search = ""
    @State private var attention = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { tick in
            let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
            let relay = state.codexRelayQuota
            let showRelay = (!attention || relay.needsAttention)
                && (query.isEmpty || "Codex Sub2API 中转 Relay".localizedCaseInsensitiveContains(query))
            let relayAccounts = state.antigravityRelayQuota.accounts
            let accountCount = groups.reduce((relay.snapshot?.totalAccounts ?? 0) + relayAccounts.count) { $0 + $1.knownAccounts }
            let agMatches = query.isEmpty || "Antigravity Sub2API 中转 Relay".localizedCaseInsensitiveContains(query)
            let visibleRelayAccounts = relayAccounts.filter { account in
                (agMatches || account.name?.localizedCaseInsensitiveContains(query) == true)
                    && (!attention || account.runtime != .available || account.windows.isEmpty
                        || account.windows.contains { !$0.isCurrent(at: tick.date) || $0.remaining == 0 })
            }
            let shownCount = (showRelay ? 1 : 0) + (visibleRelayAccounts.isEmpty ? 0 : 1)
            let visible = groups.filter { group in
                (!attention || group.needsAttention(at: tick.date))
                    && (query.isEmpty || group.name.localizedCaseInsensitiveContains(query)
                        || accountMatches(group, query))
            }
            VStack(alignment: .leading, spacing: 0) {
                if !compact {
                    HStack(spacing: 12) {
                        Picker("", selection: $attention) {
                            Text(language.quotaText("全部", "All")).tag(false)
                            Text(language.quotaText("需关注", "Needs attention")).tag(true)
                        }.labelsHidden().pickerStyle(.segmented).fixedSize()
                        Text(
                            language.quotaText(
                                "\(state.agentQuotaCount) 个 Agent · \(accountCount) 个已识别账号",
                                "\(state.agentQuotaCount) agents · \(accountCount) identified accounts"
                            )
                        )
                        .font(InkType.label).monospacedDigit().foregroundStyle(QuotaInk.muted)
                        Spacer()
                        TextField(language.quotaText("查找 Agent 或账号", "Find agent or account"), text: $search)
                            .textFieldStyle(.roundedBorder).frame(width: 180)
                    }.padding(.horizontal, 24).padding(.bottom, 12)
                }
                if compact {
                    rows(visible, relay: showRelay ? relay : nil, antigravity: visibleRelayAccounts, query: query, now: tick.date)
                } else {
                    ScrollView { rows(visible, relay: showRelay ? relay : nil, antigravity: visibleRelayAccounts, query: query, now: tick.date) }.frame(maxHeight: .infinity)
                    Divider()
                    Text(
                        language.quotaText(
                            "显示 \(visible.count + shownCount) / \(state.agentQuotaCount) 个 Agent",
                            "Showing \(visible.count + shownCount) of \(state.agentQuotaCount) agents")
                    )
                    .font(.caption).foregroundStyle(QuotaInk.muted).padding(.horizontal, 24).padding(.vertical, 10)
                }
            }.foregroundStyle(QuotaInk.text)
        }
    }

    private func accountMatches(_ group: AgentQuotaGroup, _ query: String) -> Bool {
        !query.isEmpty
            && group.accounts.enumerated().contains { index, account in
                account.label(index: index, language: language).localizedCaseInsensitiveContains(query)
            }
    }

    private func rows(_ visible: [AgentQuotaGroup], relay: CodexRelayQuota?, antigravity: [AntigravityRelayAccount], query: String, now: Date) -> some View {
        let cards = CloudQuotaCards(monitor: state.cloudQuotas, language: language, compact: compact, query: query, attentionOnly: attention)
        return LazyVStack(alignment: .leading, spacing: 0) {
            if let relay {
                CodexRelayQuotaCard(relay: relay, language: language, compact: compact) { openRelay(.codex) }
                    .accessibilityIdentifier("relay-summary-codex")
                Divider()
            }
            if !antigravity.isEmpty {
                AntigravityRelayCard(quota: state.antigravityRelayQuota, language: language,
                                     compact: compact, now: now) { openRelay(.antigravity) }
                    .accessibilityIdentifier("relay-summary-antigravity")
                if !compact && (!query.isEmpty || attention) {
                    ForEach(antigravity) { account in
                        AntigravityRelayAccountRow(account: account, now: now, language: language)
                            .padding(.horizontal, 24).padding(.bottom, 6)
                    }
                }
                Divider()
            }
            cards
            if !compact && !visible.isEmpty {
                HStack(spacing: 18) {
                    Text("Agent").frame(width: 152, alignment: .leading)
                    Text(language.quotaText("可用 / 总账号", "Available / total")).frame(width: 98, alignment: .leading)
                    Text(language.quotaText("各窗口剩余", "Remaining by window")).frame(maxWidth: .infinity, alignment: .leading)
                    Text(language.quotaText("最早重置", "Earliest reset")).frame(width: 160, alignment: .leading)
                }.font(InkType.label).foregroundStyle(QuotaInk.muted).padding(.horizontal, 24).padding(.vertical, 9)
                    .background(QuotaInk.inset)
            }
            ForEach(visible) { group in
                AgentQuotaRow(
                    group: group, language: language, now: now, compact: compact,
                    expanded: expanded.contains(group.id) || accountMatches(group, query)
                ) {
                    if !expanded.insert(group.id).inserted { expanded.remove(group.id) }
                }
                Divider()
            }
            if relay == nil && antigravity.isEmpty && visible.isEmpty && cards.visible.isEmpty {
                Text(
                    !state.hasScannedAgentQuotas
                        ? language.quotaText("正在读取本地额度…", "Reading local quotas…")
                        : language.quotaText("没有匹配的 Agent", "No matching agents")
                )
                .font(.callout).foregroundStyle(QuotaInk.muted).frame(maxWidth: .infinity).padding()
            }
        }
    }
}

struct QuotaDashboardView: View {
    @Bindable var state: AppState
    @State var page: QuotaPage
    @State private var configure = false
    @State private var refreshOptions = false

    private var platform: RelayPlatform {
        page.relayPlatform(antigravityVisible: state.antigravityRelayQuota.isVisible, prefersAntigravity: state.prefersAntigravityRelay)
    }

    private var syncTimestamp: Date? {
        if page == .agents { return state.lastRefreshAt }
        if platform == .codex { return state.sub2APILastSuccessfulRefreshAt }
        guard case .accounts = state.antigravityRelayQuota else { return nil }
        return state.lastAntigravityRelayRead
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                InkWordmark()
                Spacer()
                Text(
                    RefreshTimestampFormatter.string(syncTimestamp, language: state.language)
                ).font(.caption).foregroundStyle(QuotaInk.muted)
                Button {
                    refreshOptions = true
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless).disabled(state.isRefreshing || state.sub2APIStatus.isBusy).accessibilityLabel(
                    state.text(.manualRefresh))
            }.padding(.horizontal, 24).frame(height: 44)
            Divider()
            HStack {
                Text(state.language.quotaText("额度驾驶舱", "Quota dashboard")).font(InkType.pageTitle)
                Spacer()
                Picker("", selection: Binding(get: { page == .agents ? QuotaPage.agents : .relay() }, set: { page = $0 })) {
                    Text(state.language.quotaText("Agent 订阅", "Agent subscriptions")).tag(QuotaPage.agents)
                    Text(state.text(.relayCapacity)).tag(QuotaPage.relay())
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }.padding(.horizontal, 24).padding(.vertical, 16)
            if page == .agents {
                AgentQuotaList(state: state, compact: false) { page = .relay($0) }
            } else {
                RelayQuotaPage(state: state, platform: Binding(get: { platform }, set: { page = .relay($0) })) { configure = true }
            }
        }
        .foregroundStyle(QuotaInk.text).background(QuotaInk.paper).tint(QuotaInk.short)
        .frame(minWidth: 830, minHeight: 510)
        .sheet(isPresented: $configure) { Sub2APIConnectionView(state: state, isPresented: $configure) }
        .confirmationDialog(state.text(.refreshConfirmationTitle), isPresented: $refreshOptions) {
            Button(state.text(.refreshQuotaOnly)) {
                Task { await state.refreshManually(refreshAccountCredentials: false) }
            }
            if state.sub2APIConnection != nil {
                Button(state.text(.refreshPlanAndQuota)) {
                    Task { await state.refreshManually(refreshAccountCredentials: true) }
                }
            }
            Button(state.text(.cancel), role: .cancel) {}
        }
    }
}
