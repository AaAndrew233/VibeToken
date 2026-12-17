import Foundation

enum GeminiLiveUsage {
    case live, duplex

    init?(model: String?) {
        guard let model else { return nil }
        switch PricingCatalog.splitTier(model).base.split(separator: "/").last?.lowercased() {
        case "gemini-live-1": self = .live
        case "gemini-live-duplex-1": self = .duplex
        default: return nil
        }
    }

    func media(from record: [String: Any], counters: TokenUsageCounters) -> MediaUsage? {
        guard let usage = LocalUsageValue.dictionary(record["usageMetadata"] ?? record["usage"]),
            let input = LocalUsageValue.exactCount(usage["total_input_tokens"] ?? usage["promptTokenCount"]),
            let cached = LocalUsageValue.exactCount(
                usage["total_cached_tokens"] ?? usage["cachedContentTokenCount"] ?? 0),
            let output = LocalUsageValue.exactCount(
                usage["total_output_tokens"] ?? usage["responseTokenCount"]
                    ?? usage["candidatesTokenCount"]),
            let tool = LocalUsageValue.exactCount(
                usage["total_tool_use_tokens"] ?? usage["toolUsePromptTokenCount"] ?? 0),
            let thoughts = LocalUsageValue.exactCount(
                usage["total_thought_tokens"] ?? usage["thoughtsTokenCount"] ?? 0),
            cached == counters.cachedInputTokens, input >= cached,
            counters.inputTokens - tool == input - cached,
            output == counters.outputTokens, thoughts == counters.reasoningTokens
        else { return nil }
        if let total = usage["total_tokens"] ?? usage["totalTokenCount"],
            LocalUsageValue.exactCount(total) != counters.totalTokens
        {
            return nil
        }
        if self == .duplex {
            // 最终累计值中两种时间互斥；不从时间戳推断时长或将音视频按 Token 再收费。
            guard let audio = LocalUsageValue.exactCount(usage["total_audio_seconds"], floor: true),
                let video = LocalUsageValue.exactCount(usage["total_audio_video_seconds"], floor: true),
                LocalUsageValue.exactCount(usage["total_standby_seconds"] ?? 0) == 0
            else { return nil }
            let detailTotals = [
                "input_tokens_by_modality": input, "promptTokensDetails": input,
                "cached_tokens_by_modality": cached, "cacheTokensDetails": cached,
                "output_tokens_by_modality": output, "responseTokensDetails": output, "candidatesTokensDetails": output,
                "tool_use_tokens_by_modality": tool, "toolUsePromptTokensDetails": tool,
            ]
            for (key, total) in detailTotals where usage[key] != nil {
                guard Self.split(usage[key], total: total)?.text == total else { return nil }
            }
            return MediaUsage(audioSeconds: audio, audioVideoSeconds: video)
        }
        guard let prompt = Self.split(usage["input_tokens_by_modality"] ?? usage["promptTokensDetails"], total: input),
            let hit = Self.split(usage["cached_tokens_by_modality"] ?? usage["cacheTokensDetails"], total: cached),
            let tools = Self.split(
                usage["tool_use_tokens_by_modality"] ?? usage["toolUsePromptTokensDetails"], total: tool),
            let reply = Self.split(
                usage["output_tokens_by_modality"] ?? usage["responseTokensDetails"]
                    ?? usage["candidatesTokensDetails"], total: output),
            hit.audio <= prompt.audio, hit.visual <= prompt.visual, hit.text <= prompt.text,
            reply.visual == 0
        else { return nil }
        guard prompt.audio - hit.audio <= Int64.max - tools.audio,
            prompt.visual - hit.visual <= Int64.max - tools.visual
        else { return nil }
        return MediaUsage(
            audioInput: prompt.audio - hit.audio + tools.audio, cachedAudioInput: hit.audio,
            visualInput: prompt.visual - hit.visual + tools.visual, cachedVisualInput: hit.visual,
            audioOutput: reply.audio
        )
    }

    private static func split(_ raw: Any?, total: Int64) -> (text: Int64, audio: Int64, visual: Int64)? {
        if raw == nil, total == 0 { return (0, 0, 0) }
        guard let parts = raw as? [[String: Any]] else { return nil }
        var remaining = total
        var text: Int64 = 0
        var audio: Int64 = 0
        var visual: Int64 = 0
        for part in parts {
            guard let value = LocalUsageValue.exactCount(part["tokens"] ?? part["tokenCount"]), value <= remaining
            else { return nil }
            remaining -= value
            switch LocalUsageValue.string(part["modality"])?.lowercased() {
            case "text": text += value
            case "audio": audio += value
            case "image", "video": visual += value
            default: return nil
            }
        }
        return remaining == 0 ? (text, audio, visual) : nil
    }
}
