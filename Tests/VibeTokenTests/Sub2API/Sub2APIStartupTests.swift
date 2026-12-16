import Foundation
import XCTest
@testable import VibeToken

@MainActor
final class Sub2APIStartupTests: XCTestCase {
    func testSub2APIRefreshDefaultsMatchOfficialCadence() {
        let configuration = makeTestConfiguration(
            dataRoot: FileManager.default.temporaryDirectory
        )

        XCTAssertEqual(configuration.sub2APISnapshotStaleSeconds, 8 * 60 * 60)
        XCTAssertEqual(configuration.sub2APIMinimumRefreshSeconds, 30)
        XCTAssertEqual(configuration.sub2APIPollingInterval, .seconds(30))
        XCTAssertEqual(configuration.sub2APIUsageRefreshIntervalSeconds, 30 * 60)
    }

    func testFirstRefreshRestoresSavedSub2APIConnection() async throws {
        let database = try VibeTokenDatabase.inMemory()
        let codexHome = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let connection = Sub2APIConnection(
            baseURL: try XCTUnwrap(URL(string: "https://relay.example.com/api/v1")),
            email: "admin@example.com"
        )
        let session = Sub2APISession(
            accessToken: "stored-access-token",
            refreshToken: "stored-refresh-token",
            expiresAt: nil
        )
        let sessionStore = CountingSessionStore(session: session)
        let connectionStore = CountingConnectionStore(connection: connection)
        let capacityConfigurationStore = MemoryCapacityConfigurationStore()
        let poolMonitor = Sub2APIPoolMonitor(
            client: UnusedSub2APIClient(),
            sessionStore: sessionStore,
            connectionStore: connectionStore,
            capacityConfigurationStore: capacityConfigurationStore,
            pageSize: 100,
            maximumPages: 100,
            staleAfter: 15 * 60,
            minimumRefreshInterval: 30,
            usageRefreshInterval: 10 * 60
        )
        let configuration = AppConfiguration(
            codexHome: codexHome,
            applicationSupportDirectory: codexHome,
            refreshInterval: .seconds(5),
            fileEventDebounceMilliseconds: 100,
            maximumTailBytes: 1_024,
            ingestionChunkBytes: 1_024,
            maximumJSONLineBytes: 1_024,
            historyLookbackDays: 30,
            maximumWatchedSessionFiles: 64,
            maximumUsageSourceFiles: 1_000,
            maximumStructuredUsageFileBytes: 1_024 * 1_024,
            additionalCodexHomes: []
        )
        let repository = UsageRepository(database: database)
        let codexAdapter = CodexUsageAdapter(
            configuration: configuration,
            repository: repository
        )
        let state = AppState(
            ingestionCoordinator: UsageIngestionCoordinator(
                sources: [codexAdapter],
                repository: repository,
                maximumWatchFiles: configuration.maximumWatchedSessionFiles
            ),
            sub2APIPoolMonitor: poolMonitor,
            refreshInterval: .seconds(5),
            sub2APIRefreshInterval: .seconds(30),
            fileEventDebounceMilliseconds: 100,
            costEstimator: CostEstimator(catalog: .officialAPI)
        )

        let didRefresh = await state.refresh(forceRemote: true)
        XCTAssertTrue(didRefresh)
        XCTAssertEqual(connectionStore.loadCount, 1)
        XCTAssertEqual(sessionStore.loadCount, 1)
        XCTAssertEqual(state.sub2APIStatus, .connected)
        XCTAssertEqual(state.sub2APIConnection, connection)

        let restoredConnection = await poolMonitor.savedConnection()
        XCTAssertEqual(restoredConnection, connection)
        XCTAssertEqual(connectionStore.loadCount, 1)
        XCTAssertEqual(sessionStore.loadCount, 1)
    }

    func testSub2APIPollingContinuesWhenUsageRefreshModeIsManual() async throws {
        let database = try VibeTokenDatabase.inMemory()
        let connection = Sub2APIConnection(
            baseURL: try XCTUnwrap(URL(string: "https://relay.example.com/api/v1")),
            email: "admin@example.com"
        )
        let client = CountingSub2APIClient()
        let poolMonitor = Sub2APIPoolMonitor(
            client: client,
            sessionStore: CountingSessionStore(
                session: Sub2APISession(accessToken: "test", refreshToken: nil, expiresAt: nil)
            ),
            connectionStore: CountingConnectionStore(connection: connection),
            capacityConfigurationStore: MemoryCapacityConfigurationStore(),
            pageSize: 100,
            maximumPages: 100,
            staleAfter: 15 * 60,
            minimumRefreshInterval: 0,
            usageRefreshInterval: 10 * 60
        )
        let repository = UsageRepository(database: database)
        let state = AppState(
            ingestionCoordinator: UsageIngestionCoordinator(
                sources: [],
                repository: repository,
                maximumWatchFiles: 64
            ),
            sub2APIPoolMonitor: poolMonitor,
            refreshInterval: .seconds(30),
            sub2APIRefreshInterval: .milliseconds(20),
            fileEventDebounceMilliseconds: 100,
            costEstimator: CostEstimator(catalog: .officialAPI)
        )
        state.refreshMode = .manual

        state.startMonitoring()
        try await Task.sleep(for: .milliseconds(90))
        state.stopMonitoring()

        // 取消任务不会同步等待已在途的 actor 调用返回。
        try await Task.sleep(for: .milliseconds(50))
        let fetchCountAfterStop = await client.fetchCount
        XCTAssertGreaterThanOrEqual(fetchCountAfterStop, 2)
        try await Task.sleep(for: .milliseconds(50))
        let finalFetchCount = await client.fetchCount
        XCTAssertEqual(finalFetchCount, fetchCountAfterStop)
    }

    func testForcedRefreshRequestedWhileBackgroundRefreshIsBusyRunsTrailingProbe() async throws {
        let database = try VibeTokenDatabase.inMemory()
        let connection = Sub2APIConnection(
            baseURL: try XCTUnwrap(URL(string: "https://relay.example.com/api/v1")),
            email: "admin@example.com"
        )
        let client = DelayedUsageSub2APIClient()
        let poolMonitor = Sub2APIPoolMonitor(
            client: client,
            sessionStore: CountingSessionStore(
                session: Sub2APISession(accessToken: "test", refreshToken: nil, expiresAt: nil)
            ),
            connectionStore: CountingConnectionStore(connection: connection),
            capacityConfigurationStore: MemoryCapacityConfigurationStore(),
            pageSize: 100,
            maximumPages: 100,
            staleAfter: 15 * 60,
            minimumRefreshInterval: 0,
            usageRefreshInterval: 30 * 60,
            usageReadbackAttempts: 3,
            usageReadbackDelay: .milliseconds(1)
        )
        let repository = UsageRepository(database: database)
        let state = AppState(
            ingestionCoordinator: UsageIngestionCoordinator(
                sources: [],
                repository: repository,
                maximumWatchFiles: 64
            ),
            sub2APIPoolMonitor: poolMonitor,
            refreshInterval: .seconds(30),
            sub2APIRefreshInterval: .seconds(30),
            fileEventDebounceMilliseconds: 100,
            costEstimator: CostEstimator(catalog: .officialAPI)
        )

        state.startMonitoring()
        defer { state.stopMonitoring() }
        try await Task.sleep(for: .milliseconds(10))

        let didRefresh = await state.refresh(forceRemote: true)
        let usageRefreshCount = await client.usageRefreshCount

        XCTAssertTrue(didRefresh)
        XCTAssertEqual(usageRefreshCount, 2)
        XCTAssertEqual(state.sub2APIStatus, .connected)
        XCTAssertNotNil(state.sub2APIPoolSnapshot)
    }

    func testCrossingNextRecoveryAutomaticallyForcesFreshUsageProbe() async throws {
        let client = RecoveryTimingSub2APIClient(
            recoveryDelay: 0.15
        )
        let state = try makeRecoveryState(client: client)
        // 模拟 CI 上较慢的启动准备；恢复倒计时应从首次额度探测开始。
        try await Task.sleep(for: .milliseconds(250))

        state.startMonitoring()
        defer { state.stopMonitoring() }

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while clock.now < deadline {
            let refreshCount = await client.usageRefreshCount
            if refreshCount >= 2,
               state.sub2APIStatus == .connected,
               state.sub2APIPoolSnapshot?.effectiveCapacity.availableAccounts == 1 {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }

        let usageRefreshCountAfterRecovery = await client.usageRefreshCount
        XCTAssertEqual(usageRefreshCountAfterRecovery, 2)
        XCTAssertEqual(state.sub2APIPoolSnapshot?.effectiveCapacity.availableAccounts, 1)
        try await Task.sleep(for: .milliseconds(80))
        let finalUsageRefreshCount = await client.usageRefreshCount
        XCTAssertEqual(finalUsageRefreshCount, 2)
    }

    func testRecoveryRefreshRetriesAfterTransientFailure() async throws {
        let client = RecoveryTimingSub2APIClient(
            recoveryDelay: 0.15,
            failedRefreshCounts: [2]
        )
        let state = try makeRecoveryState(client: client)

        state.startMonitoring()
        defer { state.stopMonitoring() }

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while clock.now < deadline {
            let usageRefreshCount = await client.usageRefreshCount
            if usageRefreshCount >= 3,
               state.sub2APIStatus == .connected,
               state.sub2APIPoolSnapshot?.effectiveCapacity.availableAccounts == 1 {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }

        let usageRefreshCount = await client.usageRefreshCount
        XCTAssertEqual(usageRefreshCount, 3)
        XCTAssertEqual(state.sub2APIPoolSnapshot?.effectiveCapacity.availableAccounts, 1)
        XCTAssertEqual(state.sub2APIStatus, .connected)
    }

    func testSavingCapacityConfigurationForcesVerifiedRefreshBeforeSuccess() async throws {
        let client = CapacityRefreshSub2APIClient()
        let store = MemoryCapacityConfigurationStore()
        let state = try makeRecoveryState(client: client, capacityConfigurationStore: store)

        let initialRefresh = await state.refresh(forceRemote: true)
        XCTAssertTrue(initialRefresh)
        XCTAssertEqual(state.sub2APIAccountCapacityOptions.first?.quotaStatus,
                       .weekly(sevenDayRemainingPercent: 80))

        let saved = await state.saveSub2APICapacitySelections(
            [1: .pro5], proPlansByAccountID: [1: .pro100]
        )
        let refreshCount = await client.usageRefreshCount

        XCTAssertTrue(saved)
        XCTAssertEqual(refreshCount, 2, "保存配置后必须再次执行正式额度刷新")
        XCTAssertEqual(state.sub2APIStatus, .connected)
        XCTAssertNil(state.sub2APILastError)
        XCTAssertEqual(state.sub2APIAccountCapacityOptions.first?.selectedTier, .pro5)
        XCTAssertEqual(state.sub2APIAccountCapacityOptions.first?.quotaStatus,
                       .weekly(sevenDayRemainingPercent: 35))
        XCTAssertEqual(try XCTUnwrap(state.sub2APIPoolSnapshot?.displayedRemainingFraction),
                       0.35, accuracy: 0.000_001)
        XCTAssertEqual(try store.load()?.proPlansByAccountID(
            serverIdentifier: "https://relay.example.com/api/v1"
        ), [1: .pro100])
    }

    func testSavingCapacityConfigurationKeepsSelectionsWhenVerificationFails() async throws {
        let client = CapacityRefreshSub2APIClient()
        let store = MemoryCapacityConfigurationStore()
        let state = try makeRecoveryState(client: client, capacityConfigurationStore: store)
        let initialRefresh = await state.refresh(forceRemote: true)
        XCTAssertTrue(initialRefresh)
        await client.setIncludesTimestamp(false)

        let saved = await state.saveSub2APICapacitySelections(
            [1: .pro20], proPlansByAccountID: [1: .pro500]
        )
        let refreshCount = await client.usageRefreshCount
        let error = Sub2APIError.usageRefreshIncomplete(refreshed: 0, total: 1)

        XCTAssertFalse(saved, "配置保存成功不能冒充额度验真成功")
        XCTAssertEqual(refreshCount, 2)
        XCTAssertEqual(state.sub2APIStatus, .failed(error))
        XCTAssertEqual(state.sub2APILastError, error)
        XCTAssertNil(state.sub2APIPoolSnapshot)
        XCTAssertEqual(state.sub2APIAccountCapacityOptions.count, 1)
        XCTAssertEqual(state.sub2APIAccountCapacityOptions.first?.selectedTier, .pro20)
        XCTAssertEqual(state.sub2APIAccountCapacityOptions.first?.proPlan, .pro500)
        XCTAssertEqual(state.sub2APIAccountCapacityOptions.first?.quotaStatus, .unobserved)
        XCTAssertEqual(try store.load()?.tiersByAccountID(
            serverIdentifier: "https://relay.example.com/api/v1"
        ), [1: .pro20])
        XCTAssertEqual(try store.load()?.proPlansByAccountID(
            serverIdentifier: "https://relay.example.com/api/v1"
        ), [1: .pro500])
    }

    func testCapacityConfigurationLoadsAccountsAfterInitialVerificationFailure() async throws {
        let client = CapacityRefreshSub2APIClient(includesTimestamp: false)
        let state = try makeRecoveryState(client: client)
        let initialRefresh = await state.refresh(forceRemote: true)
        XCTAssertFalse(initialRefresh)
        XCTAssertTrue(state.sub2APIAccountCapacityOptions.isEmpty)

        await state.prepareSub2APICapacityConfiguration()
        let refreshCount = await client.usageRefreshCount

        XCTAssertEqual(refreshCount, 2)
        XCTAssertEqual(state.sub2APILastError, .usageRefreshIncomplete(refreshed: 0, total: 1))
        XCTAssertNil(state.sub2APIPoolSnapshot)
        XCTAssertEqual(state.sub2APIAccountCapacityOptions.count, 1)
        XCTAssertEqual(state.sub2APIAccountCapacityOptions.first?.proPlan, .pro100)
        XCTAssertEqual(state.sub2APIAccountCapacityOptions.first?.quotaStatus, .unobserved)
        XCTAssertEqual(state.sub2APIAccountCapacityOptions.first?.isAvailableForDisplay, true)
    }

    private func makeRecoveryState(
        client: any Sub2APIClientServing,
        capacityConfigurationStore: MemoryCapacityConfigurationStore = MemoryCapacityConfigurationStore()
    ) throws -> AppState {
        let database = try VibeTokenDatabase.inMemory()
        let connection = Sub2APIConnection(
            baseURL: try XCTUnwrap(URL(string: "https://relay.example.com/api/v1")),
            email: "admin@example.com"
        )
        let poolMonitor = Sub2APIPoolMonitor(
            client: client,
            sessionStore: CountingSessionStore(
                session: Sub2APISession(accessToken: "test", refreshToken: nil, expiresAt: nil)
            ),
            connectionStore: CountingConnectionStore(connection: connection),
            capacityConfigurationStore: capacityConfigurationStore,
            pageSize: 100,
            maximumPages: 100,
            staleAfter: 15 * 60,
            minimumRefreshInterval: 0,
            usageRefreshInterval: 30 * 60,
            usageReadbackAttempts: 3,
            usageReadbackDelay: .milliseconds(1)
        )
        let repository = UsageRepository(database: database)
        return AppState(
            ingestionCoordinator: UsageIngestionCoordinator(
                sources: [],
                repository: repository,
                maximumWatchFiles: 64
            ),
            sub2APIPoolMonitor: poolMonitor,
            refreshInterval: .seconds(30),
            sub2APIRefreshInterval: .milliseconds(20),
            fileEventDebounceMilliseconds: 100,
            costEstimator: CostEstimator(catalog: .officialAPI)
        )
    }
}

private final class MemoryCapacityConfigurationStore: Sub2APICapacityConfigurationStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var configuration: Sub2APIAccountCapacityConfiguration?

    func load() throws -> Sub2APIAccountCapacityConfiguration? {
        lock.withLock { configuration }
    }

    func save(_ configuration: Sub2APIAccountCapacityConfiguration) throws {
        lock.withLock { self.configuration = configuration }
    }
}

private actor UnusedSub2APIClient: Sub2APIClientServing {
    func login(baseURL: URL, email: String, password: String) async throws -> Sub2APILoginResult {
        throw Sub2APIError.serverUnavailable
    }

    func completeTwoFactor(baseURL: URL, tempToken: String, code: String) async throws -> Sub2APISession {
        throw Sub2APIError.serverUnavailable
    }

    func fetchAccounts(baseURL: URL, pageSize: Int, maximumPages: Int) async throws -> [Sub2APIAccountPayload] {
        []
    }

    func refreshAccountCredentials(baseURL: URL, accountIDs: [Int64]) async throws {}

    func refreshAccountUsage(baseURL: URL, accountIDs: [Int64]) async throws -> Set<Int64> { Set(accountIDs) }
}

private actor CountingSub2APIClient: Sub2APIClientServing {
    private(set) var fetchCount = 0

    func login(baseURL: URL, email: String, password: String) async throws -> Sub2APILoginResult {
        throw Sub2APIError.serverUnavailable
    }

    func completeTwoFactor(baseURL: URL, tempToken: String, code: String) async throws -> Sub2APISession {
        throw Sub2APIError.serverUnavailable
    }

    func fetchAccounts(baseURL: URL, pageSize: Int, maximumPages: Int) async throws -> [Sub2APIAccountPayload] {
        fetchCount += 1
        return []
    }

    func refreshAccountCredentials(baseURL: URL, accountIDs: [Int64]) async throws {}

    func refreshAccountUsage(baseURL: URL, accountIDs: [Int64]) async throws -> Set<Int64> { Set(accountIDs) }
}

private actor DelayedUsageSub2APIClient: Sub2APIClientServing {
    private(set) var usageRefreshCount = 0

    func login(baseURL: URL, email: String, password: String) async throws -> Sub2APILoginResult {
        throw Sub2APIError.serverUnavailable
    }

    func completeTwoFactor(baseURL: URL, tempToken: String, code: String) async throws -> Sub2APISession {
        throw Sub2APIError.serverUnavailable
    }

    func fetchAccounts(
        baseURL: URL,
        pageSize: Int,
        maximumPages: Int
    ) async throws -> [Sub2APIAccountPayload] {
        let updatedAt = usageRefreshCount == 0
            ? Date().addingTimeInterval(-60 * 60)
            : Date().addingTimeInterval(TimeInterval(usageRefreshCount))
        let timestamp = ISO8601DateFormatter().string(from: updatedAt)
        let body = #"{"id":1,"status":"active","schedulable":true,"parent_account_id":null,"credentials":{"plan_type":"plus"},"extra":{"codex_5h_used_percent":25,"codex_7d_used_percent":50,"codex_usage_updated_at":"\#(timestamp)"}}"#
        return [try JSONDecoder().decode(Sub2APIAccountPayload.self, from: Data(body.utf8))]
    }

    func refreshAccountCredentials(baseURL: URL, accountIDs: [Int64]) async throws {}

    func refreshAccountUsage(baseURL: URL, accountIDs: [Int64]) async throws -> Set<Int64> {
        usageRefreshCount += 1
        try await Task.sleep(for: .milliseconds(40))
        return Set(accountIDs)
    }
}

private actor RecoveryTimingSub2APIClient: Sub2APIClientServing {
    private let recoveryDelay: TimeInterval
    private var recoveryAt: Date?
    private let failedRefreshCounts: Set<Int>
    private(set) var usageRefreshCount = 0

    init(recoveryDelay: TimeInterval, failedRefreshCounts: Set<Int> = []) {
        self.recoveryDelay = recoveryDelay
        self.failedRefreshCounts = failedRefreshCounts
    }

    func login(baseURL: URL, email: String, password: String) async throws -> Sub2APILoginResult {
        throw Sub2APIError.serverUnavailable
    }

    func completeTwoFactor(baseURL: URL, tempToken: String, code: String) async throws -> Sub2APISession {
        throw Sub2APIError.serverUnavailable
    }

    func fetchAccounts(
        baseURL: URL,
        pageSize: Int,
        maximumPages: Int
    ) async throws -> [Sub2APIAccountPayload] {
        let usageUpdatedAt = Date().addingTimeInterval(TimeInterval(usageRefreshCount))
        let resetAt = recoveryAt ?? Date().addingTimeInterval(60)
        let body = #"{"id":1,"status":"active","schedulable":true,"parent_account_id":null,"credentials":{"plan_type":"plus"},"extra":{"codex_5h_used_percent":\#(usageRefreshCount >= 2 ? 0 : 100),"codex_5h_reset_at":"\#(timestamp(resetAt))","codex_7d_used_percent":20,"codex_usage_updated_at":"\#(timestamp(usageUpdatedAt))"}}"#
        return [try JSONDecoder().decode(Sub2APIAccountPayload.self, from: Data(body.utf8))]
    }

    func refreshAccountCredentials(baseURL: URL, accountIDs: [Int64]) async throws {}

    func refreshAccountUsage(baseURL: URL, accountIDs: [Int64]) async throws -> Set<Int64> {
        usageRefreshCount += 1
        if usageRefreshCount == 1 {
            recoveryAt = Date().addingTimeInterval(recoveryDelay)
        }
        if failedRefreshCounts.contains(usageRefreshCount) {
            throw Sub2APIError.serverUnavailable
        }
        return Set(accountIDs)
    }

    private func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}

private actor CapacityRefreshSub2APIClient: Sub2APIClientServing {
    private var includesTimestamp: Bool
    private(set) var usageRefreshCount = 0

    init(includesTimestamp: Bool = true) {
        self.includesTimestamp = includesTimestamp
    }

    func setIncludesTimestamp(_ value: Bool) {
        includesTimestamp = value
    }

    func login(baseURL: URL, email: String, password: String) async throws -> Sub2APILoginResult {
        throw Sub2APIError.serverUnavailable
    }

    func completeTwoFactor(baseURL: URL, tempToken: String, code: String) async throws -> Sub2APISession {
        throw Sub2APIError.serverUnavailable
    }

    func fetchAccounts(
        baseURL: URL,
        pageSize: Int,
        maximumPages: Int
    ) async throws -> [Sub2APIAccountPayload] {
        var extra: [String: Any] = [
            "codex_7d_used_percent": usageRefreshCount >= 2 ? 65 : 20
        ]
        if includesTimestamp {
            extra["codex_usage_updated_at"] = ISO8601DateFormatter().string(
                from: Date().addingTimeInterval(TimeInterval(usageRefreshCount))
            )
        }
        let data = try JSONSerialization.data(withJSONObject: [
            "id": 1,
            "status": "active",
            "schedulable": true,
            "credentials": ["plan_type": "prolite"],
            "extra": extra
        ])
        return [try JSONDecoder().decode(Sub2APIAccountPayload.self, from: data)]
    }

    func refreshAccountCredentials(baseURL: URL, accountIDs: [Int64]) async throws {}

    func refreshAccountUsage(baseURL: URL, accountIDs: [Int64]) async throws -> Set<Int64> {
        usageRefreshCount += 1
        return Set(accountIDs)
    }
}

private final class CountingSessionStore: Sub2APISessionStoring, @unchecked Sendable {
    private let lock = NSLock()
    private let session: Sub2APISession?
    private var storedLoadCount = 0

    init(session: Sub2APISession?) {
        self.session = session
    }

    var loadCount: Int {
        lock.withLock { storedLoadCount }
    }

    func load() throws -> Sub2APISession? {
        lock.withLock {
            storedLoadCount += 1
            return session
        }
    }

    func save(_ session: Sub2APISession) throws {}
    func delete() throws {}
}

private final class CountingConnectionStore: Sub2APIConnectionStoring, @unchecked Sendable {
    private let lock = NSLock()
    private let connection: Sub2APIConnection?
    private var storedLoadCount = 0

    init(connection: Sub2APIConnection?) {
        self.connection = connection
    }

    var loadCount: Int {
        lock.withLock { storedLoadCount }
    }

    func load() throws -> Sub2APIConnection? {
        lock.withLock {
            storedLoadCount += 1
            return connection
        }
    }

    func save(_ connection: Sub2APIConnection) throws {}
    func delete() throws {}
}
