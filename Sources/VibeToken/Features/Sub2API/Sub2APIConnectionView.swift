import SwiftUI

struct Sub2APIConnectionView: View {
    @Bindable var state: AppState
    @Binding var isPresented: Bool
    var compact = false

    @State private var serverURL = ""
    @State private var email = ""
    @State private var password = ""
    @State private var verificationCode = ""
    @State private var confirmDisconnect = false
    @State private var selectedTiers: [Int64: Sub2APICapacityTier] = [:]
    @State private var selectedProPlans: [Int64: Sub2APIProPlan] = [:]
    @State private var initializedCapacityIDs: Set<Int64> = []
    @State private var selectedCapacityTab: CapacityTab
    @State private var showsCapacityHint = false
    @State private var showsAntigravity: Bool?

    private var antigravitySelected: Bool { (showsAntigravity ?? state.prefersAntigravityRelay) && state.antigravityRelayQuota.isVisible }

    enum CapacityTab {
        case available
        case unavailable
    }

    init(state: AppState, isPresented: Binding<Bool>, compact: Bool = false, initialTab: CapacityTab = .available) {
        self.state = state
        _isPresented = isPresented
        self.compact = compact
        _selectedCapacityTab = State(initialValue: initialTab)
    }

    private var quotaWidth: CGFloat { compact ? 180 : 220 }
    private var weightWidth: CGFloat { compact ? 82 : 100 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            Rectangle().fill(QuotaInk.rule).frame(height: 1).accessibilityHidden(true)

            Group {
                if case .requiresTwoFactor(let maskedEmail) = state.sub2APIStatus {
                    twoFactorForm(maskedEmail: maskedEmail)
                } else if state.sub2APIConnection != nil {
                    VStack(alignment: .leading, spacing: 10) {
                        if state.antigravityRelayQuota.isVisible {
                            RelayPlatformPicker(antigravity: Binding(get: { antigravitySelected }, set: { showsAntigravity = $0 }), quota: state.antigravityRelayQuota)
                        }
                        if antigravitySelected {
                            ScrollView { AntigravityRelayPanel(quota: state.antigravityRelayQuota, language: state.language) }
                        } else {
                            capacityConfigurationForm
                        }
                    }
                } else {
                    loginForm
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, compact ? 16 : 20)
            .padding(.vertical, state.sub2APIConnection == nil ? 20 : 12)

            if !antigravitySelected, let error = state.sub2APILastError {
                Label(error.message(language: state.language), systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(QuotaInk.clay)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 14)
            }

            if state.sub2APIConnection != nil {
                connectedFooter
            } else {
                Spacer(minLength: 0)
            }
        }
        .frame(
            width: state.sub2APIConnection == nil ? 420 : (compact ? 468 : 600),
            height: state.sub2APIConnection == nil ? 350 : 560
        )
        .foregroundStyle(QuotaInk.text).background(QuotaInk.paper).tint(QuotaInk.short)
        .onAppear {
            serverURL = state.sub2APIConnection?.baseURL.absoluteString ?? ""
            email = state.sub2APIConnection?.email ?? ""
            syncSelectedTiers()
            Task {
                await state.prepareSub2APICapacityConfiguration()
            }
        }
        .onChange(of: state.sub2APIAccountCapacityOptions) {
            syncSelectedTiers()
        }
        .alert(state.text(.disconnectTitle), isPresented: $confirmDisconnect) {
            Button(state.text(.cancel), role: .cancel) {}
            Button(state.text(.disconnect), role: .destructive) {
                Task {
                    await state.disconnectSub2API()
                    if state.sub2APIStatus == .disconnected {
                        isPresented = false
                    }
                }
            }
        } message: {
            Text(state.text(.disconnectMessage))
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(verbatim: "Sub2API")
                        .font(InkType.label.bold()).foregroundStyle(QuotaInk.paper)
                        .padding(.leading, 7).padding(.trailing, 12).padding(.vertical, 2)
                        .background { InkFrame().fill(QuotaInk.text) }
                    if state.sub2APIConnection != nil {
                        let count = state.sub2APIAccountCapacityOptions.count + state.antigravityRelayQuota.accounts.count
                        Text(state.language.quotaText("\(count) 个账号", count == 1 ? "1 account" : "\(count) accounts"))
                            .font(InkType.label).monospacedDigit().foregroundStyle(QuotaInk.muted)
                    }
                }
                Text(state.text(
                    state.sub2APIConnection == nil
                        ? .configureConnection
                        : .configureAccountCapacity
                ))
                    .font(InkType.pageTitle).accessibilityAddTraits(.isHeader)
            }
            Spacer()
            Button {
                isPresented = false
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(QuotaInk.muted)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel(state.text(.cancel))
            .help(state.text(.cancel))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(alignment: .bottomTrailing) { InkScreenTone().opacity(0.7) }
    }

    private var loginForm: some View {
        VStack(alignment: .leading, spacing: 14) {
            fieldLabel(state.text(.serverAddress))
            TextField("https://relay.example.com", text: $serverURL)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(state.text(.serverAddress))

            fieldLabel(state.text(.adminEmail))
            TextField("admin@example.com", text: $email)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(state.text(.adminEmail))

            fieldLabel(state.text(.password))
            SecureField(state.text(.password), text: $password)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(state.text(.password))

            HStack {
                Spacer()
                Button {
                    Task {
                        await state.connectSub2API(
                            serverURL: serverURL,
                            email: email,
                            password: password
                        )
                        password = ""
                    }
                } label: {
                    submitLabel(state.text(.connect))
                }
                .buttonStyle(.borderedProminent)
                .disabled(serverURL.isEmpty || email.isEmpty || password.isEmpty || state.sub2APIStatus.isBusy)
            }
        }
    }

    private func twoFactorForm(maskedEmail: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if !maskedEmail.isEmpty {
                Text(maskedEmail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            fieldLabel(state.text(.verificationCode))
            SecureField(state.text(.verificationCode), text: $verificationCode)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(state.text(.verificationCode))

            HStack {
                Button(state.text(.restartLogin)) {
                    Task {
                        await state.cancelSub2APITwoFactor()
                    }
                }
                .buttonStyle(.borderless)
                Spacer()
                Button {
                    Task {
                        await state.completeSub2APITwoFactor(code: verificationCode)
                        verificationCode = ""
                    }
                } label: {
                    submitLabel(state.text(.verify))
                }
                .buttonStyle(.borderedProminent)
                .disabled(verificationCode.count != 6 || state.sub2APIStatus.isBusy)
            }
        }
    }

    private var capacityConfigurationForm: some View {
        let available = state.sub2APIAccountCapacityOptions.filter(\.isAvailableForDisplay)
        let unavailable = state.sub2APIAccountCapacityOptions.filter { !$0.isAvailableForDisplay }
        let visible = selectedCapacityTab == .available ? available : unavailable
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 4) {
                capacityTab(.available, title: state.text(.availableAccountTab), count: available.count)
                capacityTab(.unavailable, title: state.text(.unavailableAccountTab), count: unavailable.count)
                Spacer()
                Button { showsCapacityHint.toggle() } label: {
                    Image(systemName: "info.circle").frame(width: 28, height: 28)
                }
                .buttonStyle(.plain).foregroundStyle(QuotaInk.muted)
                .accessibilityLabel(state.language.quotaText("套餐与估算倍数说明", "About plans and weights"))
                .help(state.text(.capacityConfigurationHint))
                .popover(isPresented: $showsCapacityHint) {
                    Text(state.text(.capacityConfigurationHint)).font(InkType.label)
                        .padding(12).frame(width: 240, alignment: .leading)
                }
            }

            VStack(spacing: 0) {
                capacityTableHeader
                Divider()

                if visible.isEmpty {
                    HStack(spacing: 9) {
                        if state.sub2APIStatus.isBusy {
                            ProgressView().controlSize(.small)
                        }
                        Text(emptyCapacityTabText)
                            .foregroundStyle(QuotaInk.muted)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(visible) { option in
                                capacityRow(option)
                                if option.id != visible.last?.id {
                                    Divider().padding(.horizontal, 12)
                                }
                            }
                        }
                    }
                    .scrollIndicators(.visible)
                }
            }
            .frame(maxHeight: .infinity)
            .inkPanel()
        }
    }

    private func capacityTab(_ tab: CapacityTab, title: String, count: Int) -> some View {
        let selected = selectedCapacityTab == tab
        return Button { selectedCapacityTab = tab } label: {
            HStack(spacing: 6) {
                Text(title).font(InkType.label)
                Text(count.formatted()).font(InkType.data)
            }
            .padding(.horizontal, 10).frame(height: 30)
            .foregroundStyle(selected ? QuotaInk.paper : QuotaInk.muted)
            .background { if selected { InkFrame().fill(QuotaInk.text) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var capacityTableHeader: some View {
        HStack(spacing: 12) {
            Text("\(state.text(.account)) / \(state.text(.detectedPlan))")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(state.text(.remainingCapacity)).frame(width: quotaWidth, alignment: .leading)
            Text(state.text(.capacityType)).frame(width: weightWidth, alignment: .leading)
        }
        .font(InkType.label).foregroundStyle(QuotaInk.muted)
        .padding(.horizontal, 12)
        .frame(height: 34)
    }

    private var emptyCapacityTabText: String {
        if state.sub2APIStatus.isBusy {
            return state.text(.syncing)
        }
        if state.sub2APIAccountCapacityOptions.isEmpty {
            return state.text(.noAccountsFound)
        }
        return state.language == .simplifiedChinese
            ? "此分类暂无账号"
            : "No accounts in this tab"
    }

    private func capacityRow(_ option: Sub2APIAccountCapacityOption) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(option.displayName ?? "\(state.text(.account)) #\(option.accountID)")
                    .font(InkType.row)
                    .lineLimit(1)
                    .help(option.displayName ?? "\(state.text(.account)) #\(option.accountID)")
                if option.runtimeStatus != .available {
                    accountRuntimeBadge(option)
                } else if option.quotaStatus.isExhausted {
                    runtimeBadge(state.text(.accountQuotaExhausted), color: QuotaInk.ochre)
                }
                if isDetectedPro(option) {
                    Picker("", selection: Binding(
                        get: { selectedProPlans[option.accountID] },
                        set: { selectedProPlans[option.accountID] = $0 }
                    )) {
                        Text(state.language == .simplifiedChinese ? "Pro 未确认" : "Pro unknown")
                            .tag(nil as Sub2APIProPlan?)
                        ForEach(Sub2APIProPlan.allCases) { plan in
                            Text(plan.displayName).tag(Optional(plan))
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(state.sub2APIStatus.isBusy)
                    .accessibilityLabel(state.text(.detectedPlan))
                } else {
                    Text(option.detectedPlan)
                        .font(InkType.label).foregroundStyle(QuotaInk.muted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            accountQuotaView(option)
                .frame(width: quotaWidth, alignment: .leading)

            Group {
                if isDetectedPro(option) {
                    Picker("", selection: capacitySelectionBinding(for: option)) {
                        Text(state.language == .simplifiedChinese ? "未设置" : "Not set")
                            .tag(nil as Sub2APICapacityTier?)
                        Text("5x").tag(Optional(Sub2APICapacityTier.pro5))
                        Text("10x").tag(Optional(Sub2APICapacityTier.pro10))
                        Text("20x").tag(Optional(Sub2APICapacityTier.pro20))
                        Text(state.text(.skipCapacityAggregation))
                            .tag(Optional(Sub2APICapacityTier.excluded))
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .controlSize(.small)
                    .tint(selectedTiers[option.accountID] == nil ? QuotaInk.ochre : QuotaInk.short)
                    .disabled(state.sub2APIStatus.isBusy)
                    .accessibilityLabel(state.text(.capacityType))
                } else {
                    let defaultTier: Sub2APICapacityTier? =
                        option.detectedPlan.caseInsensitiveCompare("Plus") == .orderedSame ? .plus : nil
                    Picker("", selection: capacitySelectionBinding(for: option)) {
                        Text(defaultTier == .plus ? "1x" : state.text(.selectCapacityType))
                            .tag(defaultTier)
                        Text(state.text(.skipCapacityAggregation))
                            .tag(Optional(Sub2APICapacityTier.excluded))
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .controlSize(.small)
                    .disabled(state.sub2APIStatus.isBusy)
                    .accessibilityLabel(state.text(.capacityType))
                }
            }
            .frame(width: weightWidth, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(minHeight: 64)
        .background(
            isUnconfiguredPro(option)
                ? QuotaInk.ochre.opacity(0.08)
                : Color.clear
        )
    }

    @ViewBuilder
    private func accountRuntimeBadge(_ option: Sub2APIAccountCapacityOption) -> some View {
        switch option.runtimeStatus {
        case .available:
            EmptyView()
        case .rateLimited:
            runtimeBadge(state.text(.accountRateLimited), color: QuotaInk.ochre)
        case .unavailable:
            runtimeBadge(
                state.text(option.unavailableReason?.localizationKey ?? .accountUnavailable),
                color: QuotaInk.clay
            )
        }
    }

    private func runtimeBadge(_ title: String, color: Color) -> some View {
        Text(title)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.12), in: Capsule())
            .accessibilityLabel(title)
    }

    @ViewBuilder
    private func accountQuotaView(_ option: Sub2APIAccountCapacityOption) -> some View {
        switch option.quotaPresentation {
        case .weekly(let remaining, let resetAt):
            windowMeter(weekly: true, remaining: remaining, reset: resetAt)
        case .current(
            let fiveHourRemainingPercent,
            let sevenDayRemainingPercent,
            let fiveHourResetAt,
            let sevenDayResetAt
        ):
            HStack(spacing: 12) {
                windowMeter(weekly: false, remaining: fiveHourRemainingPercent, reset: fiveHourResetAt)
                windowMeter(weekly: true, remaining: sevenDayRemainingPercent, reset: sevenDayResetAt)
            }
        case .stale, .unobserved:
            if let window = option.partialWindow {
                windowMeter(weekly: window.weekly, remaining: window.remainingPercent, reset: window.resetAt)
            } else {
                Text(state.text(option.quotaPresentation == .stale ? .staleData : .missingWindow))
                    .font(InkType.label).foregroundStyle(QuotaInk.muted)
            }
        }
    }

    private func windowMeter(weekly: Bool, remaining: Double, reset: Date?) -> some View {
        let timestamp = Sub2APIQuotaResetFormatter.string(from: reset, language: state.language)
        let resetText = "\(state.text(.resetsAt)) \(timestamp)"
        return VStack(alignment: .leading, spacing: 5) {
            QuotaMeter(title: weekly ? "7d" : "5h", percent: remaining, longWindow: weekly, language: state.language,
                      lowBalanceColor: remaining <= 0 ? QuotaInk.clay : (remaining <= 20 ? QuotaInk.ochre : nil))
            Label(timestamp, systemImage: "clock.arrow.circlepath")
                .font(.caption2.monospacedDigit()).foregroundStyle(QuotaInk.muted)
                .lineLimit(1).accessibilityLabel(resetText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine).help(resetText)
    }

    private func capacitySelectionBinding(
        for option: Sub2APIAccountCapacityOption
    ) -> Binding<Sub2APICapacityTier?> {
        Binding(
            get: { selectedTiers[option.accountID] },
            set: { selectedTiers[option.accountID] = $0 }
        )
    }

    private func isUnconfiguredPro(_ option: Sub2APIAccountCapacityOption) -> Bool {
        isDetectedPro(option) && selectedTiers[option.accountID]?.isProCapacity != true
            && selectedTiers[option.accountID] != .excluded
            && selectedProPlans[option.accountID] == nil
    }

    private var connectedFooter: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                Button(state.text(.disconnect), role: .destructive) {
                    confirmDisconnect = true
                }
                .buttonStyle(.borderless)
                .disabled(state.sub2APIStatus.isBusy)

                Spacer()

                if !antigravitySelected && unconfiguredProAccountCount > 0 {
                    Label(
                        "\(state.text(.unconfiguredCapacity)) \(unconfiguredProAccountCount)",
                        systemImage: "exclamationmark.circle.fill"
                    )
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(QuotaInk.ochre)
                }

                if !antigravitySelected {
                    Button {
                        Task {
                            if await state.saveSub2APICapacitySelections(
                                selectedTiers, proPlansByAccountID: selectedProPlans
                            ) {
                                isPresented = false
                            }
                        }
                    } label: {
                        submitLabel(state.text(.saveConfiguration))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(QuotaInk.short)
                    .disabled(
                        state.sub2APIAccountCapacityOptions.isEmpty
                            || hasUnconfiguredProAccounts
                            || state.sub2APIStatus.isBusy
                    )
                }
            }
            .padding(.horizontal, 20)
            .frame(height: 52)
        }
    }

    private func syncSelectedTiers() {
        for option in state.sub2APIAccountCapacityOptions {
            guard initializedCapacityIDs.insert(option.accountID).inserted else { continue }
            if isDetectedPro(option) {
                selectedTiers[option.accountID] = option.selectedTier
                selectedProPlans[option.accountID] = option.proPlan
            } else {
                selectedTiers[option.accountID] = option.selectedTier
            }
        }
    }

    private var hasUnconfiguredProAccounts: Bool {
        unconfiguredProAccountCount > 0
    }

    private var unconfiguredProAccountCount: Int {
        state.sub2APIAccountCapacityOptions.count(where: isUnconfiguredPro)
    }

    private func isDetectedPro(_ option: Sub2APIAccountCapacityOption) -> Bool {
        option.isPro
    }

    private func fieldLabel(_ value: String) -> some View {
        Text(value)
            .font(.system(size: 12, weight: .medium))
    }

    private func submitLabel(_ title: String) -> some View {
        HStack(spacing: 7) {
            if state.sub2APIStatus.isBusy {
                ProgressView().controlSize(.small)
            }
            Text(title)
        }
        .frame(minWidth: 76)
    }

}
