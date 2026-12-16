import Foundation

struct TokenUsageCounters: Equatable, Sendable {
    let inputTokens: Int64
    let cachedInputTokens: Int64
    let cacheWriteTokens: Int64
    let outputTokens: Int64
    let reasoningTokens: Int64
    let totalTokens: Int64
    // cacheWriteTokens 的子集，不计入 Token 总数第二次。
    let longCacheWriteTokens: Int64

    init(inputTokens: Int64, cachedInputTokens: Int64, cacheWriteTokens: Int64,
         outputTokens: Int64, reasoningTokens: Int64, totalTokens: Int64, longCacheWriteTokens: Int64 = 0) {
        self.inputTokens = inputTokens
        self.cachedInputTokens = cachedInputTokens
        self.cacheWriteTokens = cacheWriteTokens
        self.outputTokens = outputTokens
        self.reasoningTokens = reasoningTokens
        self.totalTokens = totalTokens
        self.longCacheWriteTokens = max(0, min(longCacheWriteTokens, cacheWriteTokens))
    }

    static let zero = TokenUsageCounters(
        inputTokens: 0,
        cachedInputTokens: 0,
        cacheWriteTokens: 0,
        outputTokens: 0,
        reasoningTokens: 0,
        totalTokens: 0
    )

    var isZero: Bool {
        inputTokens == 0
            && cachedInputTokens == 0
            && cacheWriteTokens == 0
            && outputTokens == 0
            && reasoningTokens == 0
            && totalTokens == 0
    }

    func delta(from previous: TokenUsageCounters?) -> TokenUsageCounters {
        guard let previous else { return self }
        return TokenUsageCounters(
            inputTokens: Self.monotonicDelta(inputTokens, previous.inputTokens),
            cachedInputTokens: Self.monotonicDelta(cachedInputTokens, previous.cachedInputTokens),
            cacheWriteTokens: Self.monotonicDelta(cacheWriteTokens, previous.cacheWriteTokens),
            outputTokens: Self.monotonicDelta(outputTokens, previous.outputTokens),
            reasoningTokens: Self.monotonicDelta(reasoningTokens, previous.reasoningTokens),
            totalTokens: Self.monotonicDelta(totalTokens, previous.totalTokens),
            longCacheWriteTokens: Self.monotonicDelta(longCacheWriteTokens, previous.longCacheWriteTokens)
        )
    }

    private static func monotonicDelta(_ current: Int64, _ previous: Int64) -> Int64 {
        current >= previous ? current - previous : current
    }
}

struct CodexUsageEvent: Equatable, Sendable {
    let idempotencyKey: String
    let sessionIdentifier: String
    let model: String?
    let occurredAt: Date
    let counters: TokenUsageCounters
    let rawTokenOrdinal: Int64?
    let replayFingerprint: String?

    init(
        idempotencyKey: String,
        sessionIdentifier: String,
        model: String?,
        occurredAt: Date,
        counters: TokenUsageCounters,
        rawTokenOrdinal: Int64? = nil,
        replayFingerprint: String? = nil
    ) {
        self.idempotencyKey = idempotencyKey
        self.sessionIdentifier = sessionIdentifier
        self.model = model
        self.occurredAt = occurredAt
        self.counters = counters
        self.rawTokenOrdinal = rawTokenOrdinal
        self.replayFingerprint = replayFingerprint
    }
}

struct CodexRawTokenRecord: Equatable, Sendable {
    let rawTokenOrdinal: Int64
    let replayFingerprint: String
    let occurredAt: Date?
}

struct CodexSessionMetadata: Equatable, Sendable {
    let sessionHash: String?
    let parentSessionHash: String?
    let forkedFromSessionHash: String?
    let createdAt: Date?
    let isSubagent: Bool
}

/// 线程默认档位可以跨轮次延续，单次请求的实际档位不进入检查点。
struct CodexModelContext: Codable, Equatable, Sendable {
    var current: String?
    var threadDefault: String?

    // 无线程档位时沿用原来的纯模型名格式，旧检查点直接兼容。
    var checkpointValue: String? {
        guard threadDefault != nil, let data = try? JSONEncoder().encode(self) else { return current }
        return String(decoding: data, as: UTF8.self)
    }

    static func restore(_ value: String?) -> Self {
        if let value, value.hasPrefix("{"),
           let context = try? JSONDecoder().decode(Self.self, from: Data(value.utf8)) { return context }
        return Self(current: value)
    }
}

struct CodexParserState: Equatable, Sendable {
    let byteOffset: UInt64
    let currentModel: String?
    let threadDefaultModel: String?
    let lastCumulative: TokenUsageCounters?
    let lastRawCumulativeTotal: Int64?
    let rawTokenCount: Int64

    init(
        byteOffset: UInt64,
        currentModel: String?,
        threadDefaultModel: String? = nil,
        lastCumulative: TokenUsageCounters?,
        lastRawCumulativeTotal: Int64? = nil,
        rawTokenCount: Int64 = 0
    ) {
        self.byteOffset = byteOffset
        self.currentModel = currentModel
        self.threadDefaultModel = threadDefaultModel
        self.lastCumulative = lastCumulative
        self.lastRawCumulativeTotal = lastRawCumulativeTotal
        self.rawTokenCount = rawTokenCount
    }

    static let initial = CodexParserState(
        byteOffset: 0,
        currentModel: nil,
        lastCumulative: nil,
        lastRawCumulativeTotal: nil,
        rawTokenCount: 0
    )
}

struct CodexParseBatch: Equatable, Sendable {
    let events: [CodexUsageEvent]
    let nextState: CodexParserState
    let latestSnapshot: TokenUsageSnapshot?
    let rawTokenRecords: [CodexRawTokenRecord]
    let sessionMetadata: CodexSessionMetadata?

    init(
        events: [CodexUsageEvent],
        nextState: CodexParserState,
        latestSnapshot: TokenUsageSnapshot?,
        rawTokenRecords: [CodexRawTokenRecord] = [],
        sessionMetadata: CodexSessionMetadata? = nil
    ) {
        self.events = events
        self.nextState = nextState
        self.latestSnapshot = latestSnapshot
        self.rawTokenRecords = rawTokenRecords
        self.sessionMetadata = sessionMetadata
    }
}

typealias CodexWatchTargets = UsageWatchTargets
