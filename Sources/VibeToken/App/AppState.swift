import Foundation
import Observation

@MainActor
@Observable
final class AppState {
    let cloudQuotas: CloudQuotaMonitor
    private(set) var snapshot: TokenUsageSnapshot?
    private(set) var currentSessionSnapshot: TokenUsageSnapshot?
    private(set) var estimatedCosts: [MoneyAmount] = []
    var chartCurrency = "USD"
    private(set) var costCoveragePercentage: Decimal?
    private(set) var isCostEstimateComplete = false
    private(set) var sessionCount = 0
    private(set) var modelCount = 0
    private(set) var modelDistribution: [UsageDistributionItem] = []
    private(set) var toolDistribution: [UsageDistributionItem] = []
    private(set) var trendPoints: [UsageTrendPoint] = []
    private(set) var trendGranularity = UsageTrendGranularity.hourly
    private(set) var agentQuotas: [AgentQuotaGroup] = []
    private(set) var hasScannedAgentQuotas = false
    @ObservationIgnored private var manualQuotaRefreshPending = false
    private(set) var sub2APIPoolSnapshot: Sub2APIPoolSnapshot?
    private(set) var sub2APIAccountCapacityOptions: [Sub2APIAccountCapacityOption] = []
    private(set) var sub2APIConnection: Sub2APIConnection? {
        didSet {
            if oldValue != sub2APIConnection { clearSub2APIReadings() }
        }
    }
    private(set) var sub2APIStatus = Sub2APIStatus.disconnected
    private(set) var antigravityRelayQuota = AntigravityRelayQuota.accounts([])
    var prefersAntigravityRelay: Bool {
        !antigravityRelayQuota.accounts.isEmpty && sub2APIAccountCapacityOptions.isEmpty
            && (sub2APIPoolSnapshot?.totalAccounts ?? 0) == 0
    }
    @ObservationIgnored private var antigravityRelayTask: Task<Void, Never>?
    private(set) var lastAntigravityRelayRead: Date?
    @ObservationIgnored private var pendingAntigravityRelayForce = false
    var codexRelayQuota: CodexRelayQuota {
        .init(status: sub2APIStatus, snapshot: sub2APIPoolSnapshot, lastSuccessfulRefreshAt: sub2APILastSuccessfulRefreshAt)
    }
    var agentQuotaCount: Int { agentQuotas.count + 1 + (antigravityRelayQuota.accounts.isEmpty ? 0 : 1) }
    private(set) var sub2APILastError: Sub2APIError?
    private(set) var sub2APILastSuccessfulRefreshAt: Date?
    private(set) var pendingSub2APIMaskedEmail: String?
    private(set) var selectedTimeRange: UsageTimeRange
    private(set) var isRefreshing = false
    private(set) var lastRefreshAt: Date?
    private(set) var launchAtLogin: Bool
    private(set) var launchAtLoginNeedsApproval = false
    private(set) var launchAtLoginUpdateFailed = false
    var sourceStatus: SourceStatus = .loading
    var dockIconMode: DockIconMode {
        didSet {
            guard dockIconMode != oldValue else { return }
            dockIconMode.save()
            onDockIconModeChange?(dockIconMode)
        }
    }
    var refreshMode: RefreshMode {
        didSet {
            guard refreshMode != oldValue else { return }
            UserDefaults.standard.set(refreshMode.rawValue, forKey: Self.refreshModeKey)
            guard isMonitoringStarted else { return }
            restartMonitoring()
        }
    }
    var language: AppLanguage {
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey: Self.languageKey)
            updateMenuBarText()
        }
    }
    @ObservationIgnored private let ingestionCoordinator: any DashboardUsageReading
    @ObservationIgnored private let sub2APIPoolMonitor: Sub2APIPoolMonitor
    @ObservationIgnored private let refreshInterval: Duration
    @ObservationIgnored private let sub2APIRefreshInterval: Duration
    @ObservationIgnored private let costEstimator: CostEstimator
    @ObservationIgnored private let fileObserver: CodexFileChangeObserver
    @ObservationIgnored private var monitorTask: Task<Void, Never>?
    @ObservationIgnored private var sub2APIMonitorTask: Task<Void, Never>?
    @ObservationIgnored private var isMonitoringStarted = false
    @ObservationIgnored private var refreshTask: Task<Bool, Never>?
    @ObservationIgnored private var refreshRequestedWhileBusy = false
    @ObservationIgnored private var forceRemoteRefreshRequestedWhileBusy = false
    @ObservationIgnored private var sub2APIRefreshTask: Task<Bool, Never>?
    @ObservationIgnored private var sub2APIForceRefreshRequestedWhileBusy = false
    @ObservationIgnored private var sub2APIPendingRecoveryRefreshAt: Date?
    @ObservationIgnored private var isSub2APIVisualFixture = false
    @ObservationIgnored private var hasAttemptedSub2APIRestore = false
    @ObservationIgnored var onMenuBarSummaryChange: ((Int64?, [MoneyAmount], Locale) -> Void)?
    @ObservationIgnored var onDockIconModeChange: ((DockIconMode) -> Void)?

    private static let languageKey = "appLanguage"
    private static let timeRangeKey = "usageTimeRange"
    private static let refreshModeKey = "refreshMode"

    init(
        ingestionCoordinator: any DashboardUsageReading,
        sub2APIPoolMonitor: Sub2APIPoolMonitor,
        refreshInterval: Duration,
        sub2APIRefreshInterval: Duration,
        fileEventDebounceMilliseconds: Int,
        costEstimator: CostEstimator,
        cloudQuotas: CloudQuotaMonitor = CloudQuotaMonitor()
    ) {
        self.cloudQuotas = cloudQuotas
        self.ingestionCoordinator = ingestionCoordinator
        self.sub2APIPoolMonitor = sub2APIPoolMonitor
        self.refreshInterval = refreshInterval
        self.sub2APIRefreshInterval = sub2APIRefreshInterval
        self.costEstimator = costEstimator
        fileObserver = CodexFileChangeObserver(
            debounceMilliseconds: fileEventDebounceMilliseconds
        )
        language = ProcessInfo.processInfo.environment["VIBETOKEN_UI_TEST_LANGUAGE"]
            .flatMap(AppLanguage.init(rawValue:))
            ?? UserDefaults.standard.string(forKey: Self.languageKey)
                .flatMap(AppLanguage.init(rawValue:))
            ?? .simplifiedChinese
        selectedTimeRange = UserDefaults.standard.string(forKey: Self.timeRangeKey)
            .flatMap(UsageTimeRange.init(rawValue:)) ?? .today
        dockIconMode = DockIconMode.load()
        launchAtLogin = LaunchAtLogin.savedPreference() ?? LaunchAtLogin.isRegistered
        refreshMode = UserDefaults.standard.string(forKey: Self.refreshModeKey)
            .flatMap(RefreshMode.init(rawValue:)) ?? .realTime
        refreshLaunchAtLoginStatus()
    }

    func startMonitoring() {
        guard !isMonitoringStarted else { return }
        isMonitoringStarted = true
        cloudQuotas.start()
        restartMonitoring()
        startSub2APIMonitoring()
    }

    private func restartMonitoring() {
        monitorTask?.cancel()
        fileObserver.stop()
        let activeMode = refreshMode
        monitorTask = Task { [weak self] in
            guard let self else { return }
            await refresh()
            guard let interval = activeMode.pollingInterval(
                realTimeFallback: refreshInterval
            ) else {
                return
            }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    return
                }
                await refresh()
            }
        }
    }

    private func startSub2APIMonitoring() {
        sub2APIMonitorTask?.cancel()
        let interval = sub2APIRefreshInterval
        sub2APIMonitorTask = Task { [weak self] in
            guard let self else { return }
            await restoreSub2APIConnectionIfNeeded()
            _ = await refreshSub2APIPool(
                force: true,
                displaysProgress: false,
                queuesForcedRefreshIfBusy: false
            )
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    return
                }
                await restoreSub2APIConnectionIfNeeded()
                let shouldRefreshRecoveredQuota = sub2APIPendingRecoveryRefreshAt.map {
                    $0 <= Date()
                } ?? false
                _ = await refreshSub2APIPool(
                    force: shouldRefreshRecoveredQuota,
                    displaysProgress: false
                )
            }
        }
    }

    func stopMonitoring() {
        stopAntigravityRelay()
        cloudQuotas.stop()
        isMonitoringStarted = false
        monitorTask?.cancel()
        monitorTask = nil
        refreshTask?.cancel()
        refreshTask = nil
        refreshRequestedWhileBusy = false
        forceRemoteRefreshRequestedWhileBusy = false
        sub2APIMonitorTask?.cancel()
        sub2APIMonitorTask = nil
        sub2APIRefreshTask?.cancel()
        sub2APIRefreshTask = nil
        sub2APIForceRefreshRequestedWhileBusy = false
        sub2APIPendingRecoveryRefreshAt = nil
        fileObserver.stop()
    }

    func selectTimeRange(_ timeRange: UsageTimeRange) {
        guard selectedTimeRange != timeRange else { return }
        selectedTimeRange = timeRange
        UserDefaults.standard.set(timeRange.rawValue, forKey: Self.timeRangeKey)
        Task { [weak self] in
            await self?.refreshAggregation()
        }
    }

    @discardableResult
    func refreshManually(refreshAccountCredentials: Bool) async -> Bool {
        cloudQuotas.refresh(.colab, force: true)
        cloudQuotas.refresh(.gemini, force: true)
        manualQuotaRefreshPending = true
        return await refreshUsageAndRelay(refreshAccountCredentials: refreshAccountCredentials)
    }

    private func refreshUsageAndRelay(refreshAccountCredentials: Bool) async -> Bool {
        guard refreshAccountCredentials, sub2APIConnection != nil else {
            return await refresh(forceRemote: true)
        }
        guard sub2APIRefreshTask == nil, !sub2APIStatus.isBusy else {
            await refreshDiscoveredQuotas()
            return false
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { return false }
            sub2APIStatus = .syncing
            sub2APILastError = nil
            do {
                try await sub2APIPoolMonitor.refreshAccountCredentials()
                let outcome = await performSub2APIPoolRefresh(force: true)
                applySub2APIRefreshOutcome(outcome)
                return outcome.didSucceed
            } catch let error as Sub2APIError {
                sub2APILastError = error
                sub2APIStatus = .failed(error)
                return false
            } catch {
                sub2APILastError = .serverUnavailable
                sub2APIStatus = .failed(.serverUnavailable)
                return false
            }
        }
        sub2APIRefreshTask = task
        let didRefreshSub2API = await task.value
        sub2APIRefreshTask = nil
        guard didRefreshSub2API else {
            await refreshDiscoveredQuotas()
            return false
        }

        return await refresh(forceRemote: false)
    }

    @discardableResult
    func refresh(forceRemote: Bool = false) async -> Bool {
        if isMonitoringStarted {
            cloudQuotas.refresh(.gemini)
            cloudQuotas.refresh(.colab)
        }
        if forceRemote {
            forceRemoteRefreshRequestedWhileBusy = true
        }
        if let refreshTask {
            refreshRequestedWhileBusy = true
            return await refreshTask.value
        }

        isRefreshing = true
        let task = Task { @MainActor [weak self] in
            await self?.drainRefreshRequests(initialForceRemote: forceRemote) ?? false
        }
        refreshTask = task
        return await task.value
    }

    private func drainRefreshRequests(initialForceRemote: Bool) async -> Bool {
        var forceRemote = initialForceRemote
        var didSucceed = false
        repeat {
            refreshRequestedWhileBusy = false
            forceRemote = forceRemote || forceRemoteRefreshRequestedWhileBusy
            forceRemoteRefreshRequestedWhileBusy = false
            didSucceed = await performRefresh(forceRemote: forceRemote)
            forceRemote = false
        } while refreshRequestedWhileBusy && !Task.isCancelled
        isRefreshing = false
        refreshTask = nil
        return didSucceed
    }

    func text(_ key: CopyKey) -> String {
        Localizer.text(key, language: language)
    }

    private func refreshDiscoveredQuotas() async {
        let force = manualQuotaRefreshPending
        manualQuotaRefreshPending = false
        let groups = await ingestionCoordinator.agentQuotaGroups(force: force).filter { $0.id != "codex" }
        agentQuotas = groups.filter { !$0.accounts.isEmpty } + groups.filter { $0.accounts.isEmpty }
        hasScannedAgentQuotas = true
    }

    func timeRangeTitle(_ range: UsageTimeRange? = nil) -> String {
        (range ?? selectedTimeRange).title(language: language)
    }

    func refreshModeTitle(_ mode: RefreshMode? = nil) -> String {
        switch mode ?? refreshMode {
        case .realTime: text(.realTimeRefresh)
        case .fiveMinutes: text(.fiveMinuteRefresh)
        case .thirtyMinutes: text(.thirtyMinuteRefresh)
        case .manual: text(.manualRefresh)
        }
    }

    func dockIconModeTitle(_ mode: DockIconMode? = nil) -> String {
        switch mode ?? dockIconMode {
        case .always: text(.dockIconAlways)
        case .menuBarOnly: text(.dockIconMenuBarOnly)
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        guard enabled != launchAtLogin else { return }
        launchAtLogin = enabled
        do {
            try LaunchAtLogin.updatePreference(enabled)
            launchAtLoginUpdateFailed = false
        } catch {
            launchAtLoginUpdateFailed = true
            PrivacyLog.lifecycle.error(
                "Launch-at-login setting failed: \(error.localizedDescription, privacy: .private(mask: .hash))"
            )
        }
        refreshLaunchAtLoginStatus()
    }

    func restoreLaunchAtLoginPreference() {
        do {
            try LaunchAtLogin.restorePreference()
            launchAtLoginUpdateFailed = false
        } catch {
            launchAtLoginUpdateFailed = true
            PrivacyLog.lifecycle.error(
                "Launch-at-login restore failed: \(error.localizedDescription, privacy: .private(mask: .hash))"
            )
        }
        refreshLaunchAtLoginStatus()
    }

    func refreshLaunchAtLoginStatus() {
        launchAtLoginNeedsApproval = launchAtLogin && LaunchAtLogin.requiresApproval
        launchAtLoginUpdateFailed = launchAtLogin != LaunchAtLogin.isRegistered
    }

    var launchAtLoginStatusText: String? {
        if launchAtLoginNeedsApproval { return text(.launchAtLoginPendingApproval) }
        if launchAtLoginUpdateFailed { return text(.launchAtLoginUpdateFailed) }
        return nil
    }

    func estimatedCostText() -> String {
        MoneyFormatter.string(estimatedCosts, locale: displayLocale)
    }

    func emptyChartText(_ metric: UsageDistributionMetric) -> String {
        guard metric == .cost else { return text(.noData) }
        guard let amount = estimatedCosts.first(where: { $0.currencyCode == chartCurrency }),
              amount.micros == 0 else { return text(.noPricedCost) }
        return MoneyFormatter.string(amount, locale: displayLocale)
    }

    func costCoverageText() -> String? {
        guard !isCostEstimateComplete, let costCoveragePercentage else { return nil }
        if costCoveragePercentage >= Decimal(9_995) / Decimal(100) {
            return language == .simplifiedChinese
                ? "定价覆盖 >99.9%"
                : ">99.9% priced"
        }
        let formatter = NumberFormatter()
        formatter.locale = displayLocale
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 1
        formatter.maximumFractionDigits = 1
        let percentage = formatter.string(from: costCoveragePercentage as NSDecimalNumber) ?? "0.0"
        return language == .simplifiedChinese
            ? "定价覆盖 \(percentage)%"
            : "\(percentage)% priced"
    }

    func sessionCountText() -> String {
        language == .simplifiedChinese
            ? "\(sessionCount) 个会话"
            : "\(sessionCount) sessions"
    }

    func modelSummaryText() -> String {
        if modelCount == 0 { return "--" }
        if modelCount == 1 { return snapshot?.model ?? "--" }
        return language == .simplifiedChinese
            ? "\(modelCount) 个模型"
            : "\(modelCount) models"
    }

    func sourceCountText() -> String {
        language == .simplifiedChinese
            ? "\(toolDistribution.count) 个工具"
            : "\(toolDistribution.count) tools"
    }

    func connectSub2API(serverURL: String, email: String, password: String) async {
        guard !sub2APIStatus.isBusy else { return }
        sub2APIStatus = .connecting
        sub2APILastError = nil
        do {
            let result = try await sub2APIPoolMonitor.login(
                serverURL: serverURL,
                email: email,
                password: password
            )
            switch result {
            case .authenticated:
                pendingSub2APIMaskedEmail = nil
                sub2APIConnection = await sub2APIPoolMonitor.savedConnection()
                _ = await refreshSub2APIPool(force: true)
            case .requiresTwoFactor(_, let maskedEmail):
                pendingSub2APIMaskedEmail = maskedEmail
                sub2APIStatus = .requiresTwoFactor(maskedEmail: maskedEmail)
            }
        } catch let error as Sub2APIError {
            PrivacyLog.relay.error("Sub2API authentication failed: \(String(describing: error), privacy: .public)")
            sub2APILastError = error
            sub2APIStatus = .failed(error)
        } catch {
            sub2APILastError = .serverUnavailable
            sub2APIStatus = .failed(.serverUnavailable)
        }
    }

    func completeSub2APITwoFactor(code: String) async {
        guard case .requiresTwoFactor = sub2APIStatus else { return }
        sub2APIStatus = .connecting
        sub2APILastError = nil
        do {
            try await sub2APIPoolMonitor.completeTwoFactor(code: code)
            pendingSub2APIMaskedEmail = nil
            sub2APIConnection = await sub2APIPoolMonitor.savedConnection()
            _ = await refreshSub2APIPool(force: true)
        } catch let error as Sub2APIError {
            PrivacyLog.relay.error("Sub2API 2FA failed: \(String(describing: error), privacy: .public)")
            sub2APILastError = error
            sub2APIStatus = .requiresTwoFactor(maskedEmail: pendingSub2APIMaskedEmail ?? "")
        } catch {
            sub2APILastError = .serverUnavailable
            sub2APIStatus = .requiresTwoFactor(maskedEmail: pendingSub2APIMaskedEmail ?? "")
        }
    }

    func cancelSub2APITwoFactor() async {
        await sub2APIPoolMonitor.cancelTwoFactor()
        pendingSub2APIMaskedEmail = nil
        sub2APILastError = nil
        sub2APIConnection = await sub2APIPoolMonitor.savedConnection()
        sub2APIStatus = sub2APIConnection == nil ? .disconnected : .connected
    }

    func disconnectSub2API() async {
        stopAntigravityRelay()
        antigravityRelayQuota = .accounts([])
        sub2APIRefreshTask?.cancel()
        sub2APIRefreshTask = nil
        sub2APIForceRefreshRequestedWhileBusy = false
        do {
            try await sub2APIPoolMonitor.disconnect()
            sub2APIConnection = nil
            pendingSub2APIMaskedEmail = nil
            sub2APIStatus = .disconnected
        } catch let error as Sub2APIError {
            PrivacyLog.relay.error("Sub2API refresh failed: \(String(describing: error), privacy: .public)")
            sub2APILastError = error
            sub2APIStatus = .failed(error)
        } catch {
            sub2APILastError = .secureStorageFailed
            sub2APIStatus = .failed(.secureStorageFailed)
        }
    }

    func prepareSub2APICapacityConfiguration() async {
        if isSub2APIVisualFixture { return }
        guard sub2APIConnection != nil, !sub2APIStatus.isBusy else { return }
        // 刷新失败后沿用卡片对应的明细，不能用探测前的配置预览替换它。
        if case .failed = sub2APIStatus, sub2APIPoolSnapshot != nil { return }
        if sub2APIAccountCapacityOptions.isEmpty && sub2APIPoolSnapshot == nil {
            _ = await refreshSub2APIPool(force: true)
        }
        await loadSub2APICapacityOptions()
    }

    @discardableResult
    func saveSub2APICapacitySelections(
        _ tiersByAccountID: [Int64: Sub2APICapacityTier],
        proPlansByAccountID: [Int64: Sub2APIProPlan] = [:]
    ) async -> Bool {
        guard sub2APIConnection != nil, !sub2APIStatus.isBusy else { return false }
        sub2APIStatus = .syncing
        sub2APILastError = nil
        do {
            let selections = Set(tiersByAccountID.keys).union(proPlansByAccountID.keys).map {
                Sub2APIAccountCapacitySelection(
                    accountID: $0, tier: tiersByAccountID[$0], proPlan: proPlansByAccountID[$0]
                )
            }
            _ = try await sub2APIPoolMonitor.saveCapacitySelections(selections)
            // 权重或窗口范围变更后，旧估算不能沿用。
            clearSub2APIReadings()
            sub2APIAccountCapacityOptions = try await sub2APIPoolMonitor.capacityOptions()
            sub2APIStatus = .connected
            // 修改窗口适用范围后重新验真，不将配置保存等同于额度刷新成功。
            let refreshed = await refreshSub2APIPool(force: true)
            if !refreshed { await loadSub2APICapacityOptions() }
            return refreshed
        } catch let error as Sub2APIError {
            sub2APILastError = error
            sub2APIStatus = .failed(error)
            return false
        } catch {
            sub2APILastError = .secureStorageFailed
            sub2APIStatus = .failed(.secureStorageFailed)
            return false
        }
    }

    func installSub2APIVisualTestFixture() {
        guard let fixtureURL = URL(string: "https://relay.example.com/api/v1") else { return }
        isSub2APIVisualFixture = true
        let now = Date()
        sub2APIConnection = Sub2APIConnection(
            baseURL: fixtureURL,
            email: "admin@example.com"
        )
        sub2APIPoolSnapshot = Sub2APIPoolSnapshot(
            totalAccounts: 11,
            eligibleAccounts: 10,
            excludedShadowAccounts: 0,
            unavailableAccounts: 1,
            missingWindowAccounts: 0,
            staleWindowAccounts: 0,
            unconfiguredCapacityAccounts: 0,
            effectiveCapacity: Sub2APIEffectiveCapacitySnapshot(
                observedAccounts: 11,
                availableAccounts: 1,
                windowLimitedAccounts: 9,
                remainingEquivalentAccounts: 0.79,
                fiveHourRemainingEquivalentAccounts: 1,
                sevenDayRemainingEquivalentAccounts: 0.79,
                availableFiveHourRemainingFraction: 1,
                availableSevenDayRemainingFraction: 0.79,
                nextRecoveryAt: now.addingTimeInterval(2 * 24 * 60 * 60),
                totalCapacityWeight: 86
            ),
            fiveHour: Sub2APIWindowSnapshot(
                observedAccounts: 10,
                remainingEquivalentAccounts: 1,
                totalCapacityWeight: 86,
                nextResetAt: now.addingTimeInterval(75 * 60)
            ),
            sevenDay: Sub2APIWindowSnapshot(
                observedAccounts: 10,
                remainingEquivalentAccounts: 0.79,
                totalCapacityWeight: 86,
                nextResetAt: now.addingTimeInterval(2 * 24 * 60 * 60)
            ),
            plans: [
                Sub2APIPlanSnapshot(
                    plan: "Plus",
                    accountCount: 6,
                    availableAccountCount: 1,
                    fiveHour: Sub2APIWindowSnapshot(
                        observedAccounts: 6,
                        remainingEquivalentAccounts: 1,
                        totalCapacityWeight: 6,
                        nextResetAt: nil
                    ),
                    sevenDay: Sub2APIWindowSnapshot(
                        observedAccounts: 6,
                        remainingEquivalentAccounts: 0.79,
                        totalCapacityWeight: 6,
                        nextResetAt: nil
                    )
                ),
                Sub2APIPlanSnapshot(
                    plan: "Pro",
                    accountCount: 4,
                    availableAccountCount: 0,
                    fiveHour: Sub2APIWindowSnapshot(
                        observedAccounts: 4,
                        remainingEquivalentAccounts: 0,
                        totalCapacityWeight: 80,
                        nextResetAt: nil
                    ),
                    sevenDay: Sub2APIWindowSnapshot(
                        observedAccounts: 4,
                        remainingEquivalentAccounts: 0,
                        totalCapacityWeight: 80,
                        nextResetAt: nil
                    )
                )
            ],
            fetchedAt: now,
            skippedCapacityAccounts: 1
        )
        let fixtureOptions = (1...11).map { id in
            let isPro = id <= 4
            let displayName = id == 1 ? "研发主账号（超长名称布局验收）" : nil
            let runtimeStatus: Sub2APIAccountRuntimeStatus = switch id {
            case 1: .rateLimited
            case 2, 11: .unavailable
            case 4: .rateLimited
            default: .available
            }
            let quotaStatus: Sub2APIAccountQuotaStatus
            switch id {
            case 1:
                quotaStatus = .current(
                    fiveHourRemainingPercent: 15,
                    sevenDayRemainingPercent: 0
                )
            case 2:
                quotaStatus = .stale
            case 3:
                quotaStatus = .weekly(sevenDayRemainingPercent: 92)
            case 11:
                quotaStatus = .unobserved
            case 6:
                quotaStatus = .current(
                    fiveHourRemainingPercent: 19.5,
                    sevenDayRemainingPercent: 68
                )
            default:
                quotaStatus = .current(
                    fiveHourRemainingPercent: id == 5 ? 100 : 0,
                    sevenDayRemainingPercent: id == 5 ? 79 : 0
                )
            }
            let nextRecoveryAt: Date?
            switch id {
            case 1: nextRecoveryAt = now.addingTimeInterval(2 * 24 * 60 * 60)
            case 4: nextRecoveryAt = now.addingTimeInterval(3 * 24 * 60 * 60)
            default: nextRecoveryAt = nil
            }
            return Sub2APIAccountCapacityOption(
                accountID: Int64(id),
                displayName: displayName,
                detectedPlan: id == 11 ? "Free" : (isPro ? "Pro" : "Plus"),
                selectedTier: id == 11 ? .excluded : (isPro ? .pro20 : .plus),
                runtimeStatus: runtimeStatus,
                quotaStatus: quotaStatus,
                fiveHourResetAt: now.addingTimeInterval(TimeInterval(id) * 15 * 60),
                sevenDayResetAt: now.addingTimeInterval(TimeInterval(id) * 24 * 60 * 60),
                nextRecoveryAt: nextRecoveryAt,
                proPlan: isPro ? .pro200 : nil
            )
        }
        sub2APIAccountCapacityOptions = Sub2APIAccountCapacityOption.sorted(fixtureOptions)
        sub2APIStatus = .connected
    }

    private func performRefresh(forceRemote: Bool) async -> Bool {
        do {
            await restoreSub2APIConnectionIfNeeded()
            if snapshot == nil {
                sourceStatus = .loading
            }
            do {
                try await ingestionCoordinator.ingestRecentSessions(now: Date())
            } catch {
                await refreshDiscoveredQuotas()
                throw error
            }
            await refreshDiscoveredQuotas()
            currentSessionSnapshot = try await ingestionCoordinator.currentSnapshot()
            let didRefreshAggregation = await refreshAggregation()
            if refreshMode.usesFileEvents {
                let targets = await ingestionCoordinator.watchTargets(now: Date())
                fileObserver.watch(
                    fileURLs: targets.fileURLs,
                    directoryURLs: targets.directoryURLs
                ) { [weak self] in
                    Task { @MainActor [weak self] in
                        await self?.refresh()
                    }
                }
            } else {
                fileObserver.stop()
            }
            let didRefreshPool = await refreshSub2APIPool(force: forceRemote)
            return didRefreshAggregation && didRefreshPool
        } catch let error as AppError {
            sourceStatus = .failed(error.errorDescription ?? "")
            return false
        } catch is CancellationError {
            return false
        } catch {
            PrivacyLog.ingestion.error(
                "Usage refresh failed: \(error.localizedDescription, privacy: .private(mask: .hash))"
            )
            sourceStatus = .failed(AppError.unexpected("").errorDescription ?? "")
            return false
        }
    }

    private func restoreSub2APIConnectionIfNeeded() async {
        guard !hasAttemptedSub2APIRestore, !isSub2APIVisualFixture else { return }
        hasAttemptedSub2APIRestore = true
        sub2APIConnection = await sub2APIPoolMonitor.savedConnection()
    }

    @discardableResult
    private func refreshSub2APIPool(
        force: Bool,
        displaysProgress: Bool = true,
        queuesForcedRefreshIfBusy: Bool = true
    ) async -> Bool {
        if isSub2APIVisualFixture { return true }
        guard sub2APIConnection != nil else {
            sub2APIStatus = .disconnected
            return true
        }
        if force && (sub2APIRefreshTask == nil || queuesForcedRefreshIfBusy) {
            sub2APIForceRefreshRequestedWhileBusy = true
        }
        if let sub2APIRefreshTask {
            return await sub2APIRefreshTask.value
        }

        let task = Task { @MainActor [weak self] in
            await self?.drainSub2APIRefreshRequests(
                initialForce: force,
                displaysProgress: displaysProgress
            ) ?? false
        }
        sub2APIRefreshTask = task
        return await task.value
    }

    private func drainSub2APIRefreshRequests(
        initialForce: Bool,
        displaysProgress: Bool
    ) async -> Bool {
        var force = initialForce
        var outcome = Sub2APIRefreshOutcome.cancelled

        repeat {
            force = force || sub2APIForceRefreshRequestedWhileBusy
            sub2APIForceRefreshRequestedWhileBusy = false
            if displaysProgress && (sub2APIPoolSnapshot == nil || force) {
                sub2APIStatus = .syncing
            }
            outcome = await performSub2APIPoolRefresh(force: force)
            force = false
        } while sub2APIForceRefreshRequestedWhileBusy && !Task.isCancelled

        applySub2APIRefreshOutcome(outcome)
        sub2APIRefreshTask = nil
        return outcome.didSucceed
    }

    private func performSub2APIPoolRefresh(force: Bool) async -> Sub2APIRefreshOutcome {
        // Let the Codex request finish (including any session renewal), then start the independent
        // provider without delaying publication of Codex or overwriting its success/error state.
        defer { if !Task.isCancelled { startAntigravityRelayRead(force: force) } }
        do {
            guard let snapshot = try await sub2APIPoolMonitor.refresh(force: force) else {
                return .disconnected
            }
            let options = try await sub2APIPoolMonitor.capacityOptions()
            let lastSuccessfulRefreshAt = await sub2APIPoolMonitor.lastSuccessfulUsageRefreshDate()
            return .connected(snapshot, options, lastSuccessfulRefreshAt)
        } catch is CancellationError {
            return .cancelled
        } catch let error as Sub2APIError {
            if case .usageRefreshIncomplete = error,
               let partial = await sub2APIPoolMonitor.partialSnapshot,
               let options = try? await sub2APIPoolMonitor.capacityOptions() {
                return .partial(partial, options, error)
            }
            return .failed(error)
        } catch {
            return .failed(.serverUnavailable)
        }
    }

    private func stopAntigravityRelay() {
        antigravityRelayTask?.cancel()
        antigravityRelayTask = nil
        lastAntigravityRelayRead = nil
        pendingAntigravityRelayForce = false
    }

    private func startAntigravityRelayRead(force: Bool) {
        guard let connection = sub2APIConnection, !isSub2APIVisualFixture else { return }
        if antigravityRelayTask != nil {
            pendingAntigravityRelayForce = pendingAntigravityRelayForce || force
            return
        }
        if !force, let lastAntigravityRelayRead, Date().timeIntervalSince(lastAntigravityRelayRead) < 300 { return }
        antigravityRelayTask = Task { [weak self] in
            guard let self else { return }
            let result: AntigravityRelayQuota
            do {
                result = .accounts(try await sub2APIPoolMonitor.readAntigravityQuota(force: force))
            } catch {
                result = .failed(error as? Sub2APIError ?? .serverUnavailable)
            }
            guard !Task.isCancelled, sub2APIConnection == connection else { return }
            antigravityRelayQuota = result
            lastAntigravityRelayRead = Date()
            antigravityRelayTask = nil
            if pendingAntigravityRelayForce {
                pendingAntigravityRelayForce = false
                startAntigravityRelayRead(force: true)
            }
        }
    }

    private func clearSub2APIReadings() {
        sub2APIPoolSnapshot = nil
        sub2APIAccountCapacityOptions = []
        sub2APILastSuccessfulRefreshAt = nil
        sub2APIPendingRecoveryRefreshAt = nil
        sub2APILastError = nil
    }

    private func applySub2APIRefreshOutcome(_ outcome: Sub2APIRefreshOutcome) {
        switch outcome {
        case .connected(let snapshot, let options, let lastSuccessfulRefreshAt):
            sub2APIPoolSnapshot = snapshot
            sub2APIAccountCapacityOptions = options
            sub2APILastSuccessfulRefreshAt = lastSuccessfulRefreshAt
            sub2APIPendingRecoveryRefreshAt = snapshot.effectiveCapacity.nextRecoveryAt
            sub2APILastError = nil
            sub2APIStatus = .connected
        case .disconnected:
            clearSub2APIReadings()
            sub2APIStatus = .disconnected
        case .partial(let snapshot, let options, let error):
            sub2APIPoolSnapshot = snapshot
            sub2APIAccountCapacityOptions = options
            sub2APIPendingRecoveryRefreshAt = snapshot.effectiveCapacity.nextRecoveryAt
            sub2APILastError = error
            sub2APIStatus = .failed(error)
        case .failed(let error):
            // 同一连接刷新失败时保留上次读数、明细与时间，不把失败记作新快照。
            sub2APILastError = error
            sub2APIStatus = .failed(error)
        case .cancelled:
            break
        }
    }

    private func loadSub2APICapacityOptions() async {
        do {
            sub2APIAccountCapacityOptions = try await sub2APIPoolMonitor.capacityOptions()
        } catch let error as Sub2APIError {
            sub2APILastError = error
            sub2APIStatus = .failed(error)
        } catch {
            sub2APILastError = .secureStorageFailed
            sub2APIStatus = .failed(.secureStorageFailed)
        }
    }

    @discardableResult
    private func refreshAggregation() async -> Bool {
        do {
            let range = selectedTimeRange
            let now = Date()
            let aggregation = try await ingestionCoordinator.aggregate(range: range, now: now)
            let trend = try await ingestionCoordinator.trend(range: range, now: now, calendar: .current)
            guard selectedTimeRange == range else { return false }
            snapshot = aggregation.snapshot
            sessionCount = aggregation.sessionCount
            modelCount = aggregation.modelSnapshots.count
            let pricingSnapshotsByModel = Dictionary(grouping: aggregation.pricingSnapshots) {
                $0.model ?? ""
            }
            let pricingSnapshotsBySource = Dictionary(
                grouping: aggregation.pricingSnapshots,
                by: \.source
            )
            modelDistribution = aggregation.modelSnapshots.map { snapshot in
                let pricingSnapshots = pricingSnapshotsByModel[snapshot.model ?? ""] ?? [snapshot]
                let coverage = costEstimator.estimateKnown(for: pricingSnapshots)
                return UsageDistributionItem(
                    id: snapshot.model ?? "unknown-model",
                    displayName: displayName(forModel: snapshot.model),
                    totalTokens: snapshot.totalTokens,
                    estimatedCosts: coverage?.amounts ?? [],
                    isCostComplete: coverage?.isComplete == true
                )
            }
            toolDistribution = aggregation.sourceBreakdowns.map { breakdown in
                let pricingSnapshots = pricingSnapshotsBySource[breakdown.sourceIdentifier]
                    ?? breakdown.modelSnapshots
                let coverage = costEstimator.estimateKnown(for: pricingSnapshots)
                return UsageDistributionItem(
                    id: breakdown.sourceIdentifier,
                    displayName: breakdown.displayName,
                    totalTokens: breakdown.modelSnapshots.reduce(0) {
                        saturatingAdd($0, $1.totalTokens)
                    },
                    estimatedCosts: coverage?.amounts ?? [],
                    isCostComplete: coverage?.isComplete == true
                )
            }
            let costCoverage = costEstimator.estimateKnown(for: aggregation.pricingSnapshots)
            estimatedCosts = costCoverage?.amounts ?? []
            if !estimatedCosts.contains(where: { $0.currencyCode == chartCurrency }) {
                chartCurrency = estimatedCosts.first?.currencyCode ?? "USD"
            }
            costCoveragePercentage = costCoverage?.coveragePercentage
            isCostEstimateComplete = costCoverage?.isComplete ?? false
            trendGranularity = trend.granularity
            trendPoints = UsageTrendBuilder.points(
                from: trend,
                costEstimator: costEstimator
            )
            sourceStatus = currentSessionSnapshot == nil && snapshot == nil ? .noData : .online
            lastRefreshAt = Date()
            updateMenuBarText()
            return true
        } catch {
            PrivacyLog.database.error(
                "Usage aggregation failed: \(error.localizedDescription, privacy: .private(mask: .hash))"
            )
            sourceStatus = .failed(AppError.unexpected("").errorDescription ?? "")
            return false
        }
    }

    private var displayLocale: Locale {
        language == .simplifiedChinese
            ? Locale(identifier: "zh_CN")
            : Locale(identifier: "en_US")
    }

    private func displayName(forModel model: String?) -> String {
        guard let model, !model.isEmpty else { return text(.unknownModel) }
        return model
    }

    private func saturatingAdd(_ left: Int64, _ right: Int64) -> Int64 {
        let (value, overflow) = left.addingReportingOverflow(right)
        return overflow ? Int64.max : value
    }

    private func updateMenuBarText() {
        onMenuBarSummaryChange?(
            snapshot?.totalTokens,
            estimatedCosts,
            displayLocale
        )
    }

}

private enum Sub2APIRefreshOutcome {
    case connected(
        Sub2APIPoolSnapshot,
        [Sub2APIAccountCapacityOption],
        Date?
    )
    case disconnected
    case partial(Sub2APIPoolSnapshot, [Sub2APIAccountCapacityOption], Sub2APIError)
    case failed(Sub2APIError)
    case cancelled

    var didSucceed: Bool {
        switch self {
        case .connected, .disconnected:
            true
        case .partial, .failed, .cancelled:
            false
        }
    }
}
