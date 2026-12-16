import Foundation

enum AntigravityExportParser {
    static func events(_ trajectory: [String: Any], cascadeIdentifier: String, historyStart: Date) -> [LocalUsageEvent] {
        var events: [LocalUsageEvent] = []
        let project = projectLabel(trajectory) ?? "unknown"
        let metadata = trajectory["generatorMetadata"] as? [Any] ?? []
        for (metadataIndex, rawMetadata) in metadata.enumerated() {
            guard let metadataRecord = LocalUsageValue.dictionary(rawMetadata),
                  let chatModel = LocalUsageValue.dictionary(metadataRecord["chatModel"]),
                  let startMetadata = LocalUsageValue.dictionary(chatModel["chatStartMetadata"]),
                  let occurredAt = LocalUsageValue.date(startMetadata["createdAt"]),
                  occurredAt >= historyStart else {
                continue
            }
            let model = resolvedModel(chatModel)
            let retries = chatModel["retryInfos"] as? [Any] ?? []
            for (retryIndex, rawRetry) in retries.enumerated() {
                guard let retry = LocalUsageValue.dictionary(rawRetry),
                      let usage = LocalUsageValue.dictionary(retry["usage"]) else {
                    continue
                }
                let counters = LocalUsageValue.counters(
                    input: LocalUsageValue.count(usage["inputTokens"]),
                    cachedInput: LocalUsageValue.count(usage["cacheReadTokens"]),
                    cacheWrite: LocalUsageValue.count(usage["cacheWriteTokens"]),
                    output: LocalUsageValue.count(usage["outputTokens"]),
                    reasoning: LocalUsageValue.count(usage["thinkingOutputTokens"])
                )
                guard counters.totalTokens > 0 else { continue }
                let responseIdentifier = LocalUsageValue.string(usage["responseId"])
                events.append(LocalUsageEvent(
                    idempotencyKey: responseIdentifier.map { "antigravity:\($0)" }
                        ?? "antigravity:\(cascadeIdentifier):legacy:\(metadataIndex):\(retryIndex)",
                    sessionIdentifier: cascadeIdentifier,
                    model: UsagePricing.model(model, from: usage, retry, chatModel),
                    projectLabel: project,
                    occurredAt: occurredAt,
                    counters: counters,
                    rawSchemaVersion: "antigravity-language-server-v1"
                ))
            }
        }
        return events
    }

    private static func projectLabel(_ trajectory: [String: Any]) -> String? {
        guard let metadata = LocalUsageValue.dictionary(trajectory["metadata"]),
              let workspaces = metadata["workspaces"] as? [Any],
              let first = workspaces.first.flatMap(LocalUsageValue.dictionary) else {
            return nil
        }
        let repository = LocalUsageValue.dictionary(first["repository"])
        return LocalUsageValue.string(repository?["computedName"])
            ?? FileUsageParser.projectName(
                LocalUsageValue.string(first["workspaceFolderAbsoluteUri"])
            )
    }

    private static func resolvedModel(_ chatModel: [String: Any]) -> String {
        // 自动路由的显示名未必是实际执行的模型；只在缺少有效响应标识时使用显示名。
        if let responseModel = LocalUsageValue.string(chatModel["responseModel"]),
           !["unknown", "auto"].contains(responseModel.lowercased()),
           !responseModel.hasPrefix("MODEL_PLACEHOLDER_") {
            switch responseModel {
            case "claude-opus-4-6-thinking": return "claude-opus-4-6"
            case "claude-sonnet-4-6-thinking": return "claude-sonnet-4-6"
            case "gemini-3.1-pro-high", "gemini-3.1-pro-low": return "gemini-3.1-pro"
            case "gemini-3-pro-high", "gemini-3-pro-low": return "gemini-3-pro"
            default: return responseModel
            }
        }
        if let displayName = LocalUsageValue.string(chatModel["modelDisplayName"]) {
            return displayName
        }
        let placeholders = [
            "MODEL_PLACEHOLDER_M37": "gemini-3.1-pro",
            "MODEL_PLACEHOLDER_M36": "gemini-3.1-pro",
            "MODEL_PLACEHOLDER_M47": "gemini-3-flash",
            "MODEL_PLACEHOLDER_M35": "claude-sonnet-4-6",
            "MODEL_PLACEHOLDER_M26": "claude-opus-4-6",
            "MODEL_OPENAI_GPT_OSS_120B_MEDIUM": "gpt-oss-120b"
        ]
        return LocalUsageValue.string(chatModel["model"]).flatMap { placeholders[$0] }
            ?? "unknown"
    }
}
