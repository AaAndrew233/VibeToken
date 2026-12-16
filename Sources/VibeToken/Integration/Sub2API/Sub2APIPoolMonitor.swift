import Foundation

actor Sub2APIPoolMonitor {
    private let client: any Sub2APIClientServing
    private let sessionStore: any Sub2APISessionStoring
    private let connectionStore: any Sub2APIConnectionStoring
    private let capacityConfigurationStore: any Sub2APICapacityConfigurationStoring
    private let pageSize: Int
    private let maximumPages: Int
    private let staleAfter: TimeInterval
    private let minimumRefreshInterval: TimeInterval
    private let usageRefreshInterval: TimeInterval
    private let usageReadbackAttempts: Int
    private let usageReadbackDelay: Duration

    private var cachedSnapshot: Sub2APIPoolSnapshot?
    private var cachedAccountPayloads: [Sub2APIAccountPayload] = []
    // 配置预览与已验真的额度分开，首次缺少窗口时仍可选择套餐。
    private var configurationAccountPayloads: [Sub2APIAccountPayload]?
    private var cachedConnection: Sub2APIConnection?
    private var lastUsageRefreshAt: Date?
    private var lastSuccessfulUsageRefreshAt: Date?
    private var usageRefreshError: Sub2APIError?
    private(set) var partialSnapshot: Sub2APIPoolSnapshot?
    private var supportsUsageRefresh = true
    private var hasLoadedSavedConnection = false
    private var pendingTwoFactor: (connection: Sub2APIConnection, tempToken: String)?

    init(
        client: any Sub2APIClientServing,
        sessionStore: any Sub2APISessionStoring,
        connectionStore: any Sub2APIConnectionStoring,
        capacityConfigurationStore: any Sub2APICapacityConfigurationStoring,
        pageSize: Int,
        maximumPages: Int,
        staleAfter: TimeInterval,
        minimumRefreshInterval: TimeInterval,
        usageRefreshInterval: TimeInterval,
        usageReadbackAttempts: Int = 9,
        usageReadbackDelay: Duration = .seconds(1)
    ) {
        self.client = client
        self.sessionStore = sessionStore
        self.connectionStore = connectionStore
        self.capacityConfigurationStore = capacityConfigurationStore
        self.pageSize = pageSize
        self.maximumPages = maximumPages
        self.staleAfter = staleAfter
        self.minimumRefreshInterval = minimumRefreshInterval
        self.usageRefreshInterval = usageRefreshInterval
        self.usageReadbackAttempts = max(1, usageReadbackAttempts)
        self.usageReadbackDelay = usageReadbackDelay
    }

    func savedConnection() -> Sub2APIConnection? {
        if hasLoadedSavedConnection { return cachedConnection }
        hasLoadedSavedConnection = true
        guard let connection = try? connectionStore.load(),
              let _ = try? sessionStore.load()
        else {
            cachedConnection = nil
            return nil
        }
        cachedConnection = connection
        return connection
    }

    func login(serverURL: String, email: String, password: String) async throws -> Sub2APILoginResult {
        let baseURL = try Sub2APIURLBuilder.normalize(serverURL)
        let normalizedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedEmail.isEmpty, !password.isEmpty else {
            throw Sub2APIError.invalidCredentials
        }
        let connection = Sub2APIConnection(baseURL: baseURL, email: normalizedEmail)
        let result = try await client.login(baseURL: baseURL, email: normalizedEmail, password: password)
        switch result {
        case .authenticated:
            do {
                try connectionStore.save(connection)
            } catch {
                try? sessionStore.delete()
                throw error
            }
            if cachedConnection != connection { clearReadings() }
            cachedConnection = connection
            hasLoadedSavedConnection = true
            pendingTwoFactor = nil
        case .requiresTwoFactor(let tempToken, _):
            pendingTwoFactor = (connection, tempToken)
        }
        return result
    }

    func completeTwoFactor(code: String) async throws {
        let normalizedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalizedCode.count == 6,
              normalizedCode.allSatisfy(\.isNumber),
              let pendingTwoFactor
        else {
            throw Sub2APIError.twoFactorExpired
        }
        _ = try await client.completeTwoFactor(
            baseURL: pendingTwoFactor.connection.baseURL,
            tempToken: pendingTwoFactor.tempToken,
            code: normalizedCode
        )
        do {
            try connectionStore.save(pendingTwoFactor.connection)
        } catch {
            try? sessionStore.delete()
            throw error
        }
        if cachedConnection != pendingTwoFactor.connection { clearReadings() }
        cachedConnection = pendingTwoFactor.connection
        hasLoadedSavedConnection = true
        self.pendingTwoFactor = nil
    }

    func refresh(force: Bool) async throws -> Sub2APIPoolSnapshot? {
        guard let connection = savedConnection() else { return nil }
        if !force,
           let cachedSnapshot,
           Date().timeIntervalSince(cachedSnapshot.fetchedAt) < minimumRefreshInterval {
            if let usageRefreshError { throw usageRefreshError }
            return cachedSnapshot
        }

        let fetchedAt = Date()
        var payloads: [Sub2APIAccountPayload]
        do {
            payloads = try await client.fetchAccounts(
                baseURL: connection.baseURL, pageSize: pageSize, maximumPages: maximumPages)
        } catch {
            if force && !(error is CancellationError) {
                usageRefreshError = error as? Sub2APIError ?? .serverUnavailable
            }
            throw error
        }
        let usageAccountIDs = try quotaAccountIDs(in: payloads)
        let cachedUsageAccountIDs = try quotaAccountIDs(in: cachedAccountPayloads)
        let accountSetChanged = cachedSnapshot != nil
            && usageAccountIDs != cachedUsageAccountIDs
        if force {
            supportsUsageRefresh = true
        }
        guard supportsUsageRefresh || usageAccountIDs.isEmpty else {
            throw Sub2APIError.incompatibleServer
        }
        if (force || accountSetChanged || shouldRefreshUsage(at: fetchedAt)), !usageAccountIDs.isEmpty {
            configurationAccountPayloads = payloads
            partialSnapshot = nil
            lastUsageRefreshAt = fetchedAt
            do {
                payloads = try await refreshAndVerifyUsage(
                    baseURL: connection.baseURL,
                    baselinePayloads: payloads,
                    startedAt: fetchedAt
                )
                lastSuccessfulUsageRefreshAt = Date()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let failure = error as? Sub2APIError ?? .serverUnavailable
                if failure == .incompatibleServer { supportsUsageRefresh = false }
                usageRefreshError = failure
                throw failure
            }
        } else if let usageRefreshError, !usageAccountIDs.isEmpty {
            // 轻量轮询不能把未验真的读数变成刷新成功。
            throw usageRefreshError
        }
        usageRefreshError = nil
        partialSnapshot = nil
        cachedAccountPayloads = payloads
        configurationAccountPayloads = payloads
        let snapshot = try aggregate(payloads, fetchedAt: fetchedAt)
        cachedSnapshot = snapshot
        return snapshot
    }

    func lastSuccessfulUsageRefreshDate() -> Date? {
        lastSuccessfulUsageRefreshAt
    }

    func readAntigravityQuota(force: Bool) async throws -> [AntigravityRelayAccount] {
        guard let connection = savedConnection() else { return [] }
        return try await client.fetchAntigravityQuota(baseURL: connection.baseURL, pageSize: pageSize,
                                                     maximumPages: maximumPages, force: force)
    }

    func refreshAccountCredentials() async throws {
        guard let connection = savedConnection() else { return }
        let payloads = try await client.fetchAccounts(
            baseURL: connection.baseURL,
            pageSize: pageSize,
            maximumPages: maximumPages
        )
        let accountIDs = activePhysicalAccountIDs(in: payloads)
        try await client.refreshAccountCredentials(
            baseURL: connection.baseURL,
            accountIDs: accountIDs.sorted()
        )
    }

    func capacityOptions() throws -> [Sub2APIAccountCapacityOption] {
        let tiers = try savedTiers()
        let proPlans = try savedProPlans()
        let observedAt = Date()
        let payloads = physicalAccountPayloads()
        let prioritizedPayloads = payloads.filter(\.requiresManualCapacityTier)
            + payloads.filter { !$0.requiresManualCapacityTier }
        let options = prioritizedPayloads.map { payload in
            let selectedTier = payload.resolvedCapacityTier(
                configuredTier: tiers[payload.id]
            )
            let snapshot = payload.snapshot(
                now: observedAt,
                capacityTier: selectedTier,
                proPlan: proPlans[payload.id]
            )
            let quotaStatus = snapshot.quotaStatus(at: observedAt, staleAfter: staleAfter)
            return Sub2APIAccountCapacityOption(
                accountID: payload.id,
                displayName: payload.capacityDisplayName,
                detectedPlan: payload.detectedPlan,
                selectedTier: selectedTier,
                runtimeStatus: snapshot.runtimeStatus(at: observedAt),
                quotaStatus: quotaStatus,
                fiveHourResetAt: snapshot.fiveHourResetAt,
                sevenDayResetAt: snapshot.sevenDayResetAt,
                nextRecoveryAt: snapshot.reliableEstimatedRecoveryAt(
                    after: observedAt,
                    staleAfter: staleAfter
                ),
                unavailableReason: snapshot.unavailableReason(at: observedAt),
                proPlan: snapshot.proPlan,
                partialWindow: snapshot.partialWindow(for: quotaStatus, at: observedAt, staleAfter: staleAfter)
            )
        }
        return Sub2APIAccountCapacityOption.sorted(options)
    }

    func saveCapacitySelections(
        _ selections: [Sub2APIAccountCapacitySelection]
    ) throws -> Sub2APIPoolSnapshot? {
        let visibleAccountIDs = Set(physicalAccountPayloads().map(\.id))
        let submitted = Dictionary(
            selections
                .filter { visibleAccountIDs.contains($0.accountID) }
                .map { ($0.accountID, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        guard let serverIdentifier = cachedConnection?.baseURL.absoluteString else {
            throw Sub2APIError.secureStorageFailed
        }
        let savedConfiguration = try capacityConfigurationStore.load() ?? .empty
        var merged = savedConfiguration.tiersByAccountID(serverIdentifier: serverIdentifier)
        var plans = savedConfiguration.proPlansByAccountID(serverIdentifier: serverIdentifier)
        for payload in physicalAccountPayloads() {
            if submitted[payload.id]?.tier == .excluded {
                merged[payload.id] = .excluded
                plans[payload.id] = submitted[payload.id]?.proPlan ?? plans[payload.id]
            } else if payload.requiresManualCapacityTier {
                guard let selection = submitted[payload.id],
                      selection.tier?.isProCapacity == true || selection.proPlan != nil else {
                    throw Sub2APIError.capacityConfigurationIncomplete
                }
                merged[payload.id] = selection.tier?.isProCapacity == true ? selection.tier : nil
                plans[payload.id] = selection.proPlan
            } else {
                merged[payload.id] = payload.resolvedCapacityTier(configuredTier: nil)
                plans[payload.id] = nil
            }
        }
        let configuration = savedConfiguration.updating(
            serverIdentifier: serverIdentifier,
            tiersByAccountID: merged,
            proPlansByAccountID: plans
        )
        try capacityConfigurationStore.save(configuration)

        guard let fetchedAt = cachedSnapshot?.fetchedAt else { return nil }
        let snapshot = try aggregate(cachedAccountPayloads, fetchedAt: fetchedAt)
        cachedSnapshot = snapshot
        return snapshot
    }

    func disconnect() throws {
        pendingTwoFactor = nil
        clearReadings()
        cachedConnection = nil
        hasLoadedSavedConnection = true
        try sessionStore.delete()
        try connectionStore.delete()
    }

    private func clearReadings() {
        cachedSnapshot = nil
        cachedAccountPayloads = []
        configurationAccountPayloads = nil
        lastUsageRefreshAt = nil
        lastSuccessfulUsageRefreshAt = nil
        usageRefreshError = nil
        partialSnapshot = nil
        supportsUsageRefresh = true
    }

    func cancelTwoFactor() {
        pendingTwoFactor = nil
    }

    private func aggregate(_ payloads: [Sub2APIAccountPayload], fetchedAt: Date) throws -> Sub2APIPoolSnapshot {
        let tiers = try savedTiers()
        let proPlans = try savedProPlans()
        return Sub2APIPoolAggregator.aggregate(
            accounts: payloads.map { payload in
                payload.snapshot(
                    now: fetchedAt,
                    capacityTier: tiers[payload.id],
                    proPlan: proPlans[payload.id]
                )
            },
            fetchedAt: fetchedAt,
            staleAfter: staleAfter
        )
    }

    private func shouldRefreshUsage(at date: Date) -> Bool {
        guard supportsUsageRefresh else { return false }
        guard let lastUsageRefreshAt else { return true }
        return date.timeIntervalSince(lastUsageRefreshAt) >= usageRefreshInterval
    }

    private func refreshAndVerifyUsage(
        baseURL: URL,
        baselinePayloads initialBaseline: [Sub2APIAccountPayload],
        startedAt: Date
    ) async throws -> [Sub2APIAccountPayload] {
        var baselinePayloads = initialBaseline

        for poolAttempt in 0..<2 {
            let accountIDs = try quotaAccountIDs(in: baselinePayloads)
            guard !accountIDs.isEmpty else { return baselinePayloads }

            let candidates = try await client.refreshAccountUsage(baseURL: baseURL, accountIDs: accountIDs.sorted())
            guard !candidates.isEmpty else {
                throw Sub2APIError.usageRefreshIncomplete(refreshed: 0, total: accountIDs.count)
            }
            let readback = try await waitForVerifiedUsage(
                baseURL: baseURL,
                baselinePayloads: baselinePayloads,
                candidates: candidates,
                startedAt: startedAt
            )
            switch readback {
            case .verified(let payloads):
                return payloads
            case .accountSetChanged(let payloads):
                guard poolAttempt == 0 else {
                    throw Sub2APIError.accountPoolChangedDuringRefresh
                }
                baselinePayloads = payloads
            case .incomplete(let payloads, let refreshed):
                // 部分回读可供展示，但不能覆盖已验真的缓存或更新正式成功时间。
                configurationAccountPayloads = payloads
                var partial = try aggregate(payloads, fetchedAt: Date())
                if partial.fiveHour.remainingFraction != nil || partial.sevenDay.remainingFraction != nil {
                    partial.isPartialReadback = true
                    partialSnapshot = partial
                }
                throw Sub2APIError.usageRefreshIncomplete(refreshed: refreshed, total: accountIDs.count)
            }
        }

        throw Sub2APIError.accountPoolChangedDuringRefresh
    }

    private func waitForVerifiedUsage(
        baseURL: URL,
        baselinePayloads: [Sub2APIAccountPayload],
        candidates: Set<Int64>,
        startedAt: Date
    ) async throws -> UsageReadbackResult {
        let baselineByID = Dictionary(
            baselinePayloads.map { ($0.id, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let expectedIDs = try quotaAccountIDs(in: baselinePayloads)
        let proPlans = try savedProPlans()
        for attempt in 0..<usageReadbackAttempts {
            try Task.checkCancellation()
            let latestPayloads = try await client.fetchAccounts(
                baseURL: baseURL,
                pageSize: pageSize,
                maximumPages: maximumPages
            )
            let currentIDs = try quotaAccountIDs(in: latestPayloads)
            guard currentIDs == expectedIDs else {
                return .accountSetChanged(latestPayloads)
            }

            let verificationDate = Date()
            var verified = Set<Int64>()
            let readings = latestPayloads.map { payload -> Sub2APIAccountPayload in
                guard expectedIDs.contains(payload.id) else { return payload }
                guard candidates.contains(payload.id), let baseline = baselineByID[payload.id] else {
                    return payload.withoutUsage()
                }
                let current = payload.snapshot(now: verificationDate, proPlan: proPlans[payload.id])
                if !current.schedulable || current.hasActiveRateLimit(at: verificationDate)
                    || current.isTemporarilyUnavailable(at: verificationDate) {
                    verified.insert(payload.id)
                    return payload
                }
                guard let updated = current.usageUpdatedAt else { return payload.withoutUsage() }
                if let previous = baseline.snapshot(now: verificationDate).usageUpdatedAt,
                   updated <= previous, updated < startedAt.addingTimeInterval(-5) {
                    // 保留真正过期的状态；仍在缓存有效期内的旧值不能参与本轮汇总。
                    return updated < verificationDate.addingTimeInterval(-staleAfter) ? payload : payload.withoutUsage()
                }
                let windows = [current.fiveHourUsedPercent, current.sevenDayUsedPercent].compactMap { $0 }
                guard windows.allSatisfy({ $0.isFinite && (0...100).contains($0) }) else {
                    return payload.withoutUsage()
                }
                if current.sevenDayUsedPercent != nil && (!current.requiresFiveHourWindow || current.fiveHourUsedPercent != nil) {
                    verified.insert(payload.id)
                }
                return payload
            }
            if verified == expectedIDs {
                return .verified(latestPayloads)
            }
            if verified == candidates || attempt + 1 == usageReadbackAttempts {
                return .incomplete(readings, refreshed: verified.count)
            }
            try await Task.sleep(for: usageReadbackDelay)
        }
        throw Sub2APIError.usageRefreshIncomplete(refreshed: 0, total: expectedIDs.count)
    }

    private func activePhysicalAccountIDs(
        in payloads: [Sub2APIAccountPayload]
    ) -> Set<Int64> {
        Set(payloads.compactMap { payload in
            payload.parentAccountID == nil && payload.status == "active" ? payload.id : nil
        })
    }

    private func savedTiers() throws -> [Int64: Sub2APICapacityTier] {
        guard let serverIdentifier = cachedConnection?.baseURL.absoluteString else { return [:] }
        return try capacityConfigurationStore.load()?
            .tiersByAccountID(serverIdentifier: serverIdentifier) ?? [:]
    }

    private func quotaAccountIDs(in payloads: [Sub2APIAccountPayload]) throws -> Set<Int64> {
        let excludedIDs = Set(try savedTiers().filter { $0.value == .excluded }.keys)
        return activePhysicalAccountIDs(in: payloads).subtracting(excludedIDs)
    }

    private func savedProPlans() throws -> [Int64: Sub2APIProPlan] {
        guard let serverIdentifier = cachedConnection?.baseURL.absoluteString else { return [:] }
        return try capacityConfigurationStore.load()?
            .proPlansByAccountID(serverIdentifier: serverIdentifier) ?? [:]
    }

    private func physicalAccountPayloads() -> [Sub2APIAccountPayload] {
        Dictionary(
            (configurationAccountPayloads ?? cachedAccountPayloads).map { ($0.id, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        .values
        .filter { $0.parentAccountID == nil }
        .sorted { $0.id < $1.id }
    }
}

private enum UsageReadbackResult {
    case verified([Sub2APIAccountPayload])
    case accountSetChanged([Sub2APIAccountPayload])
    case incomplete([Sub2APIAccountPayload], refreshed: Int)
}
