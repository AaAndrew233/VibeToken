import Foundation

actor GeminiCLIUsageAdapter: UsageSourceAdapter {
    private struct FileSignature: Equatable, Sendable {
        let size: UInt64
        let modificationDate: Date?
    }

    nonisolated let sourceIdentifier = "gemini-cli"
    nonisolated let displayName = "Gemini CLI"
    nonisolated let accuracy = UsageAccuracy.exact

    private let configuration: AppConfiguration
    private let repository: UsageRepository
    private let dataRoot: URL
    private var knownSignatures: [URL: FileSignature] = [:]

    init(
        configuration: AppConfiguration,
        repository: UsageRepository,
        dataRoot: URL? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.configuration = configuration
        self.repository = repository
        self.dataRoot = dataRoot ?? homeDirectory
            .appendingPathComponent(".gemini/tmp", isDirectory: true)
    }

    func discover() async -> Bool {
        Self.isDirectory(dataRoot)
    }

    func ingestRecentSessions(now: Date) async throws {
        guard await discover() else { return }
        let modifiedSince = Calendar.current.date(
            byAdding: .day,
            value: -configuration.historyLookbackDays,
            to: now
        ) ?? .distantPast

        for fileURL in sessionFiles(modifiedSince: modifiedSince) {
            try Task.checkCancellation()
            guard let values = try? fileURL.resourceValues(forKeys: [
                .fileSizeKey,
                .contentModificationDateKey
            ]) else {
                continue
            }
            let fileSize = UInt64(max(0, values.fileSize ?? 0))
            guard fileSize <= UInt64(configuration.maximumStructuredUsageFileBytes) else { continue }
            let signature = FileSignature(size: fileSize, modificationDate: values.contentModificationDate)
            guard knownSignatures[fileURL] != signature else { continue }
            let events = fileURL.pathExtension.lowercased() == "jsonl"
                ? try parseJSONL(fileURL, fileSize: fileSize)
                : try parseLegacyJSON(fileURL)
            try repository.persistLocalEvents(
                events,
                sourceIdentifier: sourceIdentifier,
                sourceDisplayName: displayName,
                sourceKind: fileURL.pathExtension.lowercased() == "jsonl"
                    ? "local_jsonl"
                    : "local_json",
                accuracy: accuracy
            )
            knownSignatures[fileURL] = signature
            await Task.yield()
        }
    }

    func watchTargets(now: Date) async throws -> UsageWatchTargets {
        let modifiedSince = Calendar.current.date(
            byAdding: .day,
            value: -configuration.historyLookbackDays,
            to: now
        ) ?? .distantPast
        let files = sessionFiles(modifiedSince: modifiedSince)
        let directories = projectDirectories().map {
            $0.appendingPathComponent("chats", isDirectory: true)
        }.filter(Self.isDirectory)
        return UsageWatchTargets(
            fileURLs: Array(files.prefix(configuration.maximumWatchedSessionFiles)),
            directoryURLs: directories
        )
    }

    private func parseJSONL(_ fileURL: URL, fileSize: UInt64) throws -> [LocalUsageEvent] {
        var project: String?
        var messages: [(record: [String: Any], offset: UInt64)] = []
        _ = try JSONLStreamReader.readCompleteLines(
            at: fileURL,
            from: 0,
            through: fileSize,
            chunkBytes: configuration.ingestionChunkBytes,
            maximumLineBytes: configuration.maximumJSONLineBytes
        ) { data, offset in
            guard let object = try? JSONSerialization.jsonObject(with: data),
                  let record = LocalUsageValue.dictionary(object) else {
                return
            }
            if project == nil, let directories = record["directories"] as? [Any] {
                project = Self.projectName(from: directories)
            }
            if record["event_type"] != nil || LocalUsageValue.string(record["type"]) != nil
                || LocalUsageValue.string(record["role"]) != nil {
                messages.append((record, offset))
            }
        }
        return Self.makeEvents(
            messages: messages,
            project: project,
            sessionIdentifier: sessionIdentifier(for: fileURL)
        )
    }

    private func parseLegacyJSON(_ fileURL: URL) throws -> [LocalUsageEvent] {
        let data = try Data(contentsOf: fileURL, options: [.mappedIfSafe])
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let record = LocalUsageValue.dictionary(object) else {
            return []
        }
        let rawMessages = (record["messages"] as? [Any]) ?? (record["history"] as? [Any]) ?? []
        let messages = rawMessages.enumerated().compactMap { index, value in
            LocalUsageValue.dictionary(value).map { ($0, UInt64(index)) }
        }
        return Self.makeEvents(
            messages: messages,
            project: Self.projectName(from: record["directories"] as? [Any]),
            sessionIdentifier: sessionIdentifier(for: fileURL)
        )
    }

    static func makeEvents(
        messages: [(record: [String: Any], offset: UInt64)],
        project: String?,
        sessionIdentifier: String
    ) -> [LocalUsageEvent] {
        messages.compactMap { message, offset in
            let interaction = LocalUsageValue.dictionary(message["interaction"])
            let event = LocalUsageValue.string(message["event_type"]) ?? LocalUsageValue.string(message["type"])
            var record = message
            if let interaction {
                record["model"] = interaction["model"] ?? message["model"]
                record["usage"] = interaction["usage"] ?? message["usage"]
            }
            let model = pricingModel(from: record)
            let live = GeminiLiveUsage(model: model)
            let terminal = event == "interaction.completed" || event == "interaction.cancelled"
            let delta = event == "usage_update"
            guard (terminal && live == .duplex) || (delta && live == .live)
                    || (!terminal && !delta && event != "interaction.status_update" && role(of: message) == "assistant"),
                  let occurredAt = LocalUsageValue.date(message["timestamp"])
                    ?? LocalUsageValue.date(message["createTime"]) ?? LocalUsageValue.date(interaction?["updated"]),
                  let counters = counters(from: record) else {
                return nil
            }
            let identity: String
            if live == .duplex, let id = LocalUsageValue.string(message["interaction_id"])
                ?? LocalUsageValue.string(interaction?["id"]) {
                identity = "duplex:" + StableHash.string(id)
            } else {
                let messageID = LocalUsageValue.string(message["id"]) ?? LocalUsageValue.string(message["uuid"])
                let id = delta ? LocalUsageValue.string(message["event_id"]) ?? messageID : messageID
                identity = sessionIdentifier + ":" + (id ?? String(offset))
            }
            return LocalUsageEvent(
                idempotencyKey: "gemini-cli:" + identity,
                sessionIdentifier: sessionIdentifier,
                model: model,
                projectLabel: project,
                occurredAt: occurredAt,
                counters: counters,
                rawSchemaVersion: "gemini-cli-message-usage-v1",
                mediaUsage: live?.media(from: record, counters: counters)
            )
        }
    }

    private func sessionFiles(modifiedSince: Date) -> [URL] {
        var files: [URL] = []
        for projectDirectory in projectDirectories() {
            collectChatFiles(
                under: projectDirectory.appendingPathComponent("chats", isDirectory: true),
                depth: 0,
                modifiedSince: modifiedSince,
                output: &files
            )
            if files.count >= configuration.maximumUsageSourceFiles { break }
        }
        return files.sorted { left, right in
            let leftDate = (try? left.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            let rightDate = (try? right.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            if leftDate == rightDate { return left.path < right.path }
            return leftDate > rightDate
        }.prefix(configuration.maximumUsageSourceFiles).map { $0 }
    }

    private func collectChatFiles(
        under directory: URL,
        depth: Int,
        modifiedSince: Date,
        output: inout [URL]
    ) {
        guard depth <= 2,
              output.count < configuration.maximumUsageSourceFiles,
              let entries = try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [
                    .isDirectoryKey,
                    .isRegularFileKey,
                    .contentModificationDateKey,
                    .isSymbolicLinkKey
                ],
                options: [.skipsHiddenFiles]
              ) else {
            return
        }
        for entry in entries {
            guard output.count < configuration.maximumUsageSourceFiles,
                  let values = try? entry.resourceValues(forKeys: [
                    .isDirectoryKey,
                    .isRegularFileKey,
                    .contentModificationDateKey,
                    .isSymbolicLinkKey
                  ]),
                  values.isSymbolicLink != true else {
                continue
            }
            if values.isDirectory == true {
                collectChatFiles(
                    under: entry,
                    depth: depth + 1,
                    modifiedSince: modifiedSince,
                    output: &output
                )
            } else if values.isRegularFile == true,
                      ["json", "jsonl"].contains(entry.pathExtension.lowercased()),
                      (values.contentModificationDate ?? .distantPast) >= modifiedSince {
                output.append(entry)
            }
        }
    }

    private func projectDirectories() -> [URL] {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dataRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return entries.filter { entry in
            guard let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else {
                return false
            }
            return values.isDirectory == true && values.isSymbolicLink != true
        }
    }

    private func sessionIdentifier(for fileURL: URL) -> String {
        StableHash.string(fileURL.standardizedFileURL.path)
    }

    private static func role(of message: [String: Any]) -> String? {
        switch LocalUsageValue.string(message["type"])
            ?? LocalUsageValue.string(message["role"]) {
        case "user": "user"
        case "gemini", "model", "assistant": "assistant"
        default: nil
        }
    }

    static func pricingModel(from message: [String: Any]) -> String? {
        let metadata = LocalUsageValue.dictionary(message["usageMetadata"])
            ?? LocalUsageValue.dictionary(message["usage"]) ?? [:]
        let tokens = LocalUsageValue.dictionary(message["tokens"]) ?? [:]
        return UsagePricing.model(
            LocalUsageValue.string(message["modelVersion"]) ?? LocalUsageValue.string(message["model"]),
            from: metadata, tokens, message
        )
    }

    static func counters(from message: [String: Any]) -> TokenUsageCounters? {
        let tokens = LocalUsageValue.dictionary(message["tokens"])
        let metadata = LocalUsageValue.dictionary(message["usageMetadata"])
            ?? LocalUsageValue.dictionary(message["usage"])
        guard tokens != nil || metadata != nil else { return nil }
        // 两种记录可能并存，按字段补缺，避免漏掉只在元数据中出现的思考或工具输入。
        let usage = metadata ?? [:]
        let prompt = LocalUsageValue.count(tokens?["input"] ?? usage["promptTokenCount"]
            ?? usage["total_input_tokens"] ?? usage["input_tokens"])
        let cached = min(prompt, LocalUsageValue.count(tokens?["cached"] ?? usage["cachedContentTokenCount"]
            ?? usage["total_cached_tokens"]))
        let tool = LocalUsageValue.count(tokens?["tool"] ?? usage["toolUsePromptTokenCount"] ?? usage["total_tool_use_tokens"])
        let reasoning = LocalUsageValue.count(tokens?["thoughts"] ?? usage["thoughtsTokenCount"] ?? usage["total_thought_tokens"])
        // Gemini CLI 的 output 就是 candidatesTokenCount，不含 thoughts；兼容字段 output_tokens 才含推理。
        let candidates = tokens?["output"] ?? usage["candidatesTokenCount"] ?? usage["responseTokenCount"]
            ?? usage["total_output_tokens"]
        let output = candidates.map { LocalUsageValue.count($0) }
            ?? max(0, LocalUsageValue.count(usage["output_tokens"]) - reasoning)
        return LocalUsageValue.counters(
            input: LocalUsageValue.saturatingAdd(prompt - cached, tool),
            cachedInput: cached,
            cacheWrite: 0,
            output: output,
            reasoning: reasoning
        )
    }

    private static func projectName(from directories: [Any]?) -> String? {
        guard let raw = directories?.first else { return nil }
        let value = String(describing: raw)
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return value.split(separator: "/").last.map(String.init)
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }
}
