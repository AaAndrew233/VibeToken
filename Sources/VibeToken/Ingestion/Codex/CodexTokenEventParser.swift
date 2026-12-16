import CryptoKit
import Foundation

struct CodexTokenEventParser: Sendable {
    private struct TimestampParser {
        private let fractional: ISO8601DateFormatter
        private let standard: ISO8601DateFormatter

        init() {
            fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            standard = ISO8601DateFormatter()
        }

        func parse(_ value: String?) -> Date? {
            guard let value else { return nil }
            return fractional.date(from: value) ?? standard.date(from: value)
        }
    }

    private static let tokenCountMarker = Data("\"token_count\"".utf8)
    private static let turnContextMarker = Data("\"turn_context\"".utf8)
    private static let sessionMetaMarker = Data("\"session_meta\"".utf8)
    private static let threadSettingsMarker = Data("\"thread_settings_applied\"".utf8)
    private static let modelMarker = Data("\"model\"".utf8)

    private struct Envelope: Decodable {
        let timestamp: String?
        let type: String
        let payload: Payload?
    }

    private struct Payload: Decodable {
        let type: String?
        let model: String?
        let info: UsageInfo?
    }

    private struct UsageInfo: Decodable {
        let totalTokenUsage: RawUsage?
        let lastTokenUsage: RawUsage?

        enum CodingKeys: String, CodingKey {
            case totalTokenUsage = "total_token_usage"
            case lastTokenUsage = "last_token_usage"
        }
    }

    private struct CacheWrites: Decodable {
        let ttl_30m_tokens: Int64?
        let ttl_12h_tokens: Int64?
    }

    private struct InputDetails: Decodable {
        let cached_tokens: Int64?
        let cache_write_tokens: Int64?
        let cache_write_tokens_details: CacheWrites?
    }

    private struct OutputDetails: Decodable {
        let reasoning_tokens: Int64?
    }

    private struct RawUsage: Decodable {
        let inputTokens: Int64
        let cachedInputTokens: Int64?
        let cacheWriteInputTokens: Int64?
        let inputDetails: InputDetails?
        let writeDetails: CacheWrites?
        let outputTokens: Int64
        let reasoningOutputTokens: Int64?
        let outputDetails: OutputDetails?
        let totalTokens: Int64

        enum CodingKeys: String, CodingKey {
            case inputTokens = "input_tokens"
            case cachedInputTokens = "cached_input_tokens"
            case cacheWriteInputTokens = "cache_write_input_tokens"
            case inputDetails = "input_tokens_details"
            case writeDetails = "cache_write_tokens_details"
            case outputTokens = "output_tokens"
            case reasoningOutputTokens = "reasoning_output_tokens"
            case outputDetails = "output_tokens_details"
            case totalTokens = "total_tokens"
        }
    }

    func parseLatestUsage(in fileURL: URL, maximumTailBytes: Int) throws -> TokenUsageSnapshot? {
        let handle = try openHandle(fileURL)
        defer { try? handle.close() }

        let fileSize = try handle.seekToEnd()
        guard fileSize > 0 else { return nil }
        let requestedBytes = UInt64(max(maximumTailBytes, 1_024))
        let startOffset = fileSize > requestedBytes ? fileSize - requestedBytes : 0
        try handle.seek(toOffset: startOffset)

        guard let data = try handle.readToEnd(), !data.isEmpty else { return nil }
        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
        if startOffset > 0, !lines.isEmpty {
            lines.removeFirst()
        }

        let decoder = JSONDecoder()
        // 倒序定位最后一条有效用量。后面尚未产生用量的轮次不能改变这次计费。
        for index in lines.indices.reversed() {
            let line = lines[index]
            guard line.range(of: Self.tokenCountMarker) != nil,
                  let envelope = try? decoder.decode(Envelope.self, from: line),
                  envelope.type == "event_msg", envelope.payload?.type == "token_count",
                  let usage = envelope.payload?.info?.totalTokenUsage else { continue }
            var context = CodexModelContext()
            for previous in lines[..<index] {
                guard Self.isModelLine(previous) || (context.current == nil && previous.range(of: Self.modelMarker) != nil
                    && previous.range(of: Self.tokenCountMarker) != nil) else { continue }
                guard let earlier = try? decoder.decode(Envelope.self, from: previous) else { continue }
                Self.updateContext(&context, envelope: earlier, line: previous)
            }
            return Self.snapshot(
                counters: Self.normalize(usage),
                model: Self.eventModel(Self.payload(from: line), context: context.current),
                sessionIdentifier: Self.sessionIdentifier(for: fileURL),
                recordedAt: TimestampParser().parse(envelope.timestamp) ?? Date()
            )
        }
        return nil
    }

    func parseIncrementalUsage(
        in fileURL: URL,
        sessionIdentifier: String,
        initialState: CodexParserState,
        chunkBytes: Int,
        maximumLineBytes: Int
    ) throws -> CodexParseBatch {
        let handle = try openHandle(fileURL)
        defer { try? handle.close() }
        try handle.seek(toOffset: initialState.byteOffset)

        let decoder = JSONDecoder()
        let timestampParser = TimestampParser()
        let chunkSize = max(64 * 1_024, chunkBytes)
        let lineLimit = max(64 * 1_024, maximumLineBytes)
        var context = CodexModelContext(current: initialState.currentModel, threadDefault: initialState.threadDefaultModel)
        var cumulative = initialState.lastCumulative
        var rawCumulativeTotal = initialState.lastRawCumulativeTotal
        var rawTokenCount = initialState.rawTokenCount
        var latestSnapshot: TokenUsageSnapshot?
        var events: [CodexUsageEvent] = []
        var rawTokenRecords: [CodexRawTokenRecord] = []
        var sessionMetadata: CodexSessionMetadata?
        var lineBuffer = Data()
        var discardingOversizedLine = false
        var streamOffset = initialState.byteOffset
        var committedOffset = initialState.byteOffset

        while let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty {
            let chunkStartOffset = streamOffset
            streamOffset += UInt64(chunk.count)
            var segmentStart = chunk.startIndex

            while let newlineIndex = chunk[segmentStart...].firstIndex(of: 0x0A) {
                let segment = chunk[segmentStart..<newlineIndex]
                if !discardingOversizedLine {
                    if lineBuffer.count + segment.count <= lineLimit {
                        lineBuffer.append(contentsOf: segment)
                        process(
                            line: lineBuffer,
                            decoder: decoder,
                            timestampParser: timestampParser,
                            sessionIdentifier: sessionIdentifier,
                            context: &context,
                            cumulative: &cumulative,
                            rawCumulativeTotal: &rawCumulativeTotal,
                            rawTokenCount: &rawTokenCount,
                            latestSnapshot: &latestSnapshot,
                            events: &events,
                            rawTokenRecords: &rawTokenRecords,
                            sessionMetadata: &sessionMetadata
                        )
                    } else {
                        discardingOversizedLine = true
                    }
                }

                lineBuffer.removeAll(keepingCapacity: true)
                discardingOversizedLine = false
                let consumedInChunk = chunk.distance(from: chunk.startIndex, to: newlineIndex) + 1
                committedOffset = chunkStartOffset + UInt64(consumedInChunk)
                segmentStart = chunk.index(after: newlineIndex)
            }

            let remainder = chunk[segmentStart...]
            if !remainder.isEmpty, !discardingOversizedLine {
                if lineBuffer.count + remainder.count <= lineLimit {
                    lineBuffer.append(contentsOf: remainder)
                } else {
                    lineBuffer.removeAll(keepingCapacity: true)
                    discardingOversizedLine = true
                }
            }
        }

        return CodexParseBatch(
            events: events,
            nextState: CodexParserState(
                byteOffset: committedOffset,
                currentModel: context.current,
                threadDefaultModel: context.threadDefault,
                lastCumulative: cumulative,
                lastRawCumulativeTotal: rawCumulativeTotal,
                rawTokenCount: rawTokenCount
            ),
            latestSnapshot: latestSnapshot,
            rawTokenRecords: rawTokenRecords,
            sessionMetadata: sessionMetadata
        )
    }

    static func sessionIdentifier(for fileURL: URL) -> String {
        hash(fileURL.lastPathComponent)
    }

    static func pathHash(for fileURL: URL) -> String {
        hash(fileURL.standardizedFileURL.path)
    }

    private func openHandle(_ fileURL: URL) throws -> FileHandle {
        do {
            return try FileHandle(forReadingFrom: fileURL)
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            throw AppError.permissionDenied
        } catch {
            throw AppError.unreadableFile
        }
    }

    private func process(
        line: Data,
        decoder: JSONDecoder,
        timestampParser: TimestampParser,
        sessionIdentifier: String,
        context: inout CodexModelContext,
        cumulative: inout TokenUsageCounters?,
        rawCumulativeTotal: inout Int64?,
        rawTokenCount: inout Int64,
        latestSnapshot: inout TokenUsageSnapshot?,
        events: inout [CodexUsageEvent],
        rawTokenRecords: inout [CodexRawTokenRecord],
        sessionMetadata: inout CodexSessionMetadata?
    ) {
        guard !line.isEmpty, line.range(of: Self.tokenCountMarker) != nil || Self.isModelLine(line),
              let envelope = try? decoder.decode(Envelope.self, from: line) else {
            return
        }

        Self.updateContext(&context, envelope: envelope, line: line)
        if envelope.type == "session_meta", sessionMetadata == nil {
            sessionMetadata = Self.sessionMetadata(
                from: line,
                fallbackTimestamp: timestampParser.parse(envelope.timestamp)
            )
        }
        guard envelope.type == "event_msg",
              envelope.payload?.type == "token_count" else {
            return
        }

        rawTokenCount = Self.saturatingAdd(rawTokenCount, 1)
        let occurredAt = timestampParser.parse(envelope.timestamp)
        let payload = Self.payload(from: line)
        let replayFingerprint = Self.replayFingerprint(from: payload)
        if let replayFingerprint {
            rawTokenRecords.append(CodexRawTokenRecord(
                rawTokenOrdinal: rawTokenCount,
                replayFingerprint: replayFingerprint,
                occurredAt: occurredAt
            ))
        }

        guard let info = envelope.payload?.info,
              let rawCumulative = info.totalTokenUsage,
              let occurredAt else {
            return
        }

        let normalizedCumulative = Self.normalize(rawCumulative)
        let isDuplicateEmission = rawCumulative.totalTokens > 0
            && rawCumulative.totalTokens == rawCumulativeTotal
        let delta: TokenUsageCounters
        if let last = info.lastTokenUsage {
            // 仅累计记录带有 TTL 时，必须先确认增量与本次请求一致。
            let difference = normalizedCumulative.delta(from: cumulative)
            let fallback = difference.totalTokens == last.totalTokens ? difference.longCacheWriteTokens : 0
            delta = Self.normalize(last, fallbackLongWrites: fallback)
        } else {
            delta = normalizedCumulative.delta(from: cumulative)
        }
        cumulative = normalizedCumulative
        rawCumulativeTotal = rawCumulative.totalTokens
        let eventModel = Self.eventModel(payload, context: context.current)
        latestSnapshot = Self.snapshot(
            counters: normalizedCumulative,
            model: eventModel,
            sessionIdentifier: sessionIdentifier,
            recordedAt: occurredAt
        )
        guard !isDuplicateEmission, !delta.isZero else { return }

        events.append(CodexUsageEvent(
            idempotencyKey: Self.eventIdentifier(
                sessionIdentifier: sessionIdentifier,
                timestamp: envelope.timestamp ?? "",
                cumulative: normalizedCumulative
            ),
            sessionIdentifier: sessionIdentifier,
            model: eventModel,
            occurredAt: occurredAt,
            counters: delta,
            rawTokenOrdinal: rawTokenCount,
            replayFingerprint: replayFingerprint
        ))
    }

    private static func sessionMetadata(
        from line: Data,
        fallbackTimestamp: Date?
    ) -> CodexSessionMetadata? {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let payload = object["payload"] as? [String: Any] else {
            return nil
        }
        let sessionID = nonEmptyString(payload["id"])
        let forkedFromID = nonEmptyString(payload["forked_from_id"])
        let directParentID = nonEmptyString(payload["parent_thread_id"])
        let source = payload["source"]
        let sourceObject = source as? [String: Any]
        let subagentObject = sourceObject?["subagent"] as? [String: Any]
        let spawnObject = subagentObject?["thread_spawn"] as? [String: Any]
        let nestedParentID = nonEmptyString(spawnObject?["parent_thread_id"])
        let parentID = directParentID ?? nestedParentID
        let isSubagent = nonEmptyString(payload["thread_source"]) == "subagent"
            || nonEmptyString(source) == "subagent"
            || subagentObject != nil
            || parentID != nil

        let createdAt = nonEmptyString(payload["timestamp"])
            .flatMap { TimestampParser().parse($0) } ?? fallbackTimestamp
        return CodexSessionMetadata(
            sessionHash: sessionID.map(hash),
            parentSessionHash: parentID.map(hash),
            forkedFromSessionHash: forkedFromID.map(hash),
            createdAt: createdAt,
            isSubagent: isSubagent
        )
    }

    private static func payload(from line: Data) -> [String: Any] {
        let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any]
        return LocalUsageValue.dictionary(object?["payload"]) ?? [:]
    }

    private static func updateContext(_ context: inout CodexModelContext, envelope: Envelope, line: Data) {
        if envelope.type == "event_msg", envelope.payload?.type == "thread_settings_applied" {
            guard let settings = LocalUsageValue.dictionary(payload(from: line)["thread_settings"]),
                  let model = nonEmptyString(settings["model"]) else { return }
            context.current = UsagePricing.model(model, from: settings)
            context.threadDefault = context.current == model ? nil : context.current
        } else if envelope.type == "turn_context" || envelope.type == "session_meta" {
            if envelope.type == "session_meta" { context = CodexModelContext() }
            guard let model = nonEmptyString(envelope.payload?.model) else { return }
            let inherited = context.threadDefault.flatMap { PricingCatalog.splitTier($0).base == model ? $0 : nil }
            context.current = UsagePricing.model(inherited ?? model, from: payload(from: line))
        } else if context.current == nil, envelope.type == "event_msg", envelope.payload?.type == "token_count" {
            // 旧版记录可能仅在首条用量中标出模型名，不继承本次请求的独立档位。
            context.current = nonEmptyString(envelope.payload?.model)
        }
    }

    private static func eventModel(_ payload: [String: Any], context: String?) -> String? {
        let info = LocalUsageValue.dictionary(payload["info"]) ?? [:]
        let last = LocalUsageValue.dictionary(info["last_token_usage"]) ?? [:]
        let total = LocalUsageValue.dictionary(info["total_token_usage"]) ?? [:]
        let reported = nonEmptyString(last["model"]) ?? nonEmptyString(info["model"]) ?? nonEmptyString(payload["model"])
        let sameModel = context.map { PricingCatalog.splitTier($0).base == reported } ?? false
        // 仅本次响应覆盖 turn_context，不让一次降级影响下一条请求或续读检查点。
        return UsagePricing.model(sameModel ? context : (reported ?? context), from: last, info, payload, total)
    }

    private static func replayFingerprint(from payload: [String: Any]) -> String? {
        guard !payload.isEmpty, JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else {
            return nil
        }
        return hash(data)
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func normalize(_ usage: RawUsage, fallbackLongWrites: Int64 = 0) -> TokenUsageCounters {
        let input = max(0, usage.inputTokens)
        let cached = min(input, max(0, usage.cachedInputTokens ?? usage.inputDetails?.cached_tokens ?? 0))
        let afterCached = input - cached
        let details = usage.inputDetails?.cache_write_tokens_details ?? usage.writeDetails
        let longWrites = max(0, details?.ttl_12h_tokens ?? (details == nil ? fallbackLongWrites : 0))
        let splitTotal = saturatingAdd(max(0, details?.ttl_30m_tokens ?? 0), longWrites)
        let writes = usage.cacheWriteInputTokens ?? usage.inputDetails?.cache_write_tokens ?? splitTotal
        let cacheWrite = min(afterCached, max(0, writes))
        let nonCachedInput = afterCached - cacheWrite

        let output = max(0, usage.outputTokens)
        let reasoning = min(output, max(0, usage.reasoningOutputTokens ?? usage.outputDetails?.reasoning_tokens ?? 0))
        let visibleOutput = output - reasoning
        let fallbackTotal = saturatingAdd(input, output)

        return TokenUsageCounters(
            inputTokens: nonCachedInput,
            cachedInputTokens: cached,
            cacheWriteTokens: cacheWrite,
            outputTokens: visibleOutput,
            reasoningTokens: reasoning,
            totalTokens: usage.totalTokens > 0 ? usage.totalTokens : fallbackTotal,
            longCacheWriteTokens: longWrites
        )
    }

    private static func snapshot(
        counters: TokenUsageCounters,
        model: String?,
        sessionIdentifier: String,
        recordedAt: Date
    ) -> TokenUsageSnapshot {
        TokenUsageSnapshot(
            source: "codex",
            model: model,
            sessionIdentifier: sessionIdentifier,
            inputTokens: counters.inputTokens,
            cachedInputTokens: counters.cachedInputTokens,
            cacheWriteTokens: counters.cacheWriteTokens,
            outputTokens: counters.outputTokens,
            reasoningTokens: counters.reasoningTokens,
            totalTokens: counters.totalTokens,
            recordedAt: recordedAt,
            accuracy: .exact,
            longCacheWriteTokens: counters.longCacheWriteTokens
        )
    }

    private static func isModelLine(_ data: Data) -> Bool {
        data.range(of: turnContextMarker) != nil
            || data.range(of: sessionMetaMarker) != nil
            || data.range(of: threadSettingsMarker) != nil
    }

    private static func eventIdentifier(
        sessionIdentifier: String,
        timestamp: String,
        cumulative: TokenUsageCounters
    ) -> String {
        hash("""
            \(sessionIdentifier)|\(timestamp)|\(cumulative.inputTokens)|\(cumulative.cachedInputTokens)|\
            \(cumulative.cacheWriteTokens)|\(cumulative.outputTokens)|\(cumulative.reasoningTokens)|\
            \(cumulative.totalTokens)
            """)
    }

    private static func hash(_ value: String) -> String {
        hash(Data(value.utf8))
    }

    private static func hash(_ value: Data) -> String {
        let digest = SHA256.hash(data: value)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func saturatingAdd(_ left: Int64, _ right: Int64) -> Int64 {
        let (value, overflow) = left.addingReportingOverflow(right)
        return overflow ? Int64.max : value
    }
}
