import Foundation

struct CostEstimator: Sendable {
    let catalog: PricingCatalog

    func estimate(for snapshot: TokenUsageSnapshot) -> CostEstimate? {
        guard let model = snapshot.model,
              let pricing = catalog.match(
                  model: model,
                  at: snapshot.recordedAt,
                  context: snapshot.pricingContext
              ) else {
            return nil
        }

        // Decisions API 只产生输入。不能把与其协议冲突的记录标为完整计价。
        if pricing.canonicalModel == "gemini-decision-2" {
            guard snapshot.inputTokens > 0, snapshot.outputTokens == 0, snapshot.reasoningTokens == 0,
                  snapshot.cacheWriteTokens == 0, snapshot.cachedInputTokens == 0 else { return nil }
        }
        let rate = pricing.rate
        let cachedRate = rate.cachedInputMicrosPerMillion ?? rate.inputMicrosPerMillion
        guard let media = mediaCharges(for: snapshot, pricing: pricing) else { return nil }
        let cacheWriteRate = rate.cacheWriteInputMicrosPerMillion ?? rate.inputMicrosPerMillion
        let longWriteRate: Decimal
        if pricing.canonicalModel.hasPrefix("gpt-"), rate.cacheWriteInputMicrosPerMillion != nil {
            longWriteRate = Decimal(cacheWriteRate) * 2 // 12h
        } else if let model = pricing.canonicalModel.split(separator: "/").last,
                  model.hasPrefix("claude-") || model.hasPrefix("kimi-k3") {
            longWriteRate = Decimal(rate.inputMicrosPerMillion) * 2 // 1h
        } else {
            longWriteRate = Decimal(cacheWriteRate)
        }

        // 分项转换为 Decimal，避免极端 Token 数在 Int64 预相加时溢出。
        var amountMicros = Decimal(max(0, snapshot.inputTokens) - media.input) * Decimal(rate.inputMicrosPerMillion)
        let shortWrites = max(0, snapshot.cacheWriteTokens) - snapshot.longCacheWriteTokens
        amountMicros += Decimal(shortWrites) * Decimal(cacheWriteRate)
        amountMicros += Decimal(snapshot.longCacheWriteTokens) * longWriteRate
        amountMicros += Decimal(max(0, snapshot.outputTokens) - media.output) * Decimal(rate.outputMicrosPerMillion)
        amountMicros += Decimal(max(0, snapshot.reasoningTokens)) * Decimal(rate.outputMicrosPerMillion)
        amountMicros += Decimal(max(0, snapshot.cachedInputTokens) - media.cached) * Decimal(cachedRate)
        amountMicros += media.tokenCharge
        amountMicros /= Decimal(1_000_000)
        amountMicros += media.timeMicros

        var roundedAmountMicros = Decimal()
        NSDecimalRound(&roundedAmountMicros, &amountMicros, 0, .plain)
        let number = NSDecimalNumber(decimal: roundedAmountMicros)
        guard number != .notANumber,
              number.compare(NSDecimalNumber(value: Int64.max)) != .orderedDescending else {
            return nil
        }

        return CostEstimate(
            amount: MoneyAmount(micros: number.int64Value, currencyCode: pricing.currencyCode),
            matchedModel: pricing.canonicalModel,
            tier: pricing.tier,
            catalogVersion: pricing.catalogVersion
        )
    }

    private struct MediaCharges {
        var input: Int64 = 0
        var cached: Int64 = 0
        var output: Int64 = 0
        var tokenCharge: Decimal = 0
        var timeMicros: Decimal = 0
    }

    private func mediaCharges(for row: TokenUsageSnapshot, pricing: MatchedModelPricing) -> MediaCharges? {
        guard let rate = pricing.mediaRate else { return MediaCharges() }
        guard let m = row.mediaUsage else {
            if case .ark = rate { return MediaCharges() } // 普通非音频请求
            return nil
        }
        guard m.audioInput >= 0, m.cachedAudioInput >= 0, m.audioOutput >= 0,
              m.visualInput >= 0, m.cachedVisualInput >= 0, m.audioSeconds >= 0, m.audioVideoSeconds >= 0,
              m.audioInput <= row.inputTokens, m.visualInput <= row.inputTokens - m.audioInput,
              m.cachedAudioInput <= row.cachedInputTokens, m.cachedVisualInput <= row.cachedInputTokens - m.cachedAudioInput,
              m.audioOutput <= row.outputTokens else { return nil }
        var charges = MediaCharges(input: m.audioInput + m.visualInput,
                                   cached: m.cachedAudioInput + m.cachedVisualInput, output: m.audioOutput)
        switch rate {
        case let .duplex(audio, video):
            guard charges.input == 0, charges.cached == 0, charges.output == 0 else { return nil }
            charges.timeMicros = Decimal(m.audioSeconds) * Decimal(audio) + Decimal(m.audioVideoSeconds) * Decimal(video)
        case let .live(audio, cachedAudio, visual, cachedVisual, output):
            guard m.audioSeconds == 0, m.audioVideoSeconds == 0 else { return nil }
            charges.tokenCharge = Decimal(m.audioInput) * Decimal(audio) + Decimal(m.cachedAudioInput) * Decimal(cachedAudio)
            charges.tokenCharge += Decimal(m.visualInput) * Decimal(visual) + Decimal(m.cachedVisualInput) * Decimal(cachedVisual)
            charges.tokenCharge += Decimal(m.audioOutput) * Decimal(output)
        case let .ark(audio, cachedAudio):
            guard m.audioSeconds == 0, m.audioVideoSeconds == 0, m.audioOutput == 0,
                  m.visualInput == 0, m.cachedVisualInput == 0 else { return nil }
            charges.tokenCharge = Decimal(m.audioInput) * Decimal(audio) + Decimal(m.cachedAudioInput) * Decimal(cachedAudio)
        }
        return charges
    }

    func estimate(for snapshots: [TokenUsageSnapshot]) -> MoneyAmount? {
        guard let estimate = estimateKnown(for: snapshots),
              estimate.isComplete, estimate.amounts.count == 1 else { return nil }
        return estimate.amounts.first
    }

    func estimateKnown(for snapshots: [TokenUsageSnapshot]) -> CostCoverageEstimate? {
        guard !snapshots.isEmpty else { return nil }
        var totals: [String: Int64] = [:]
        var pricedTokens: Int64 = 0
        var totalTokens: Int64 = 0
        var matchedCount = 0

        for snapshot in snapshots {
            let usageTokens = Self.usageTokens(for: snapshot)
            totalTokens = Self.saturatingAdd(totalTokens, usageTokens)
            guard let estimate = estimate(for: snapshot) else { continue }
            matchedCount += 1
            pricedTokens = Self.saturatingAdd(pricedTokens, usageTokens)
            let currency = estimate.amount.currencyCode
            let (sum, overflow) = totals[currency, default: 0].addingReportingOverflow(estimate.amount.micros)
            guard !overflow else { return nil }
            totals[currency] = sum
        }

        guard matchedCount > 0 else { return nil }
        return CostCoverageEstimate(
            amounts: totals.map { MoneyAmount(micros: $0.value, currencyCode: $0.key) }
                .sorted { $0.currencyCode > $1.currencyCode },
            pricedTokens: pricedTokens,
            totalTokens: totalTokens,
            isComplete: matchedCount == snapshots.count
        )
    }

    private static func saturatingAdd(_ left: Int64, _ right: Int64) -> Int64 {
        let (value, overflow) = left.addingReportingOverflow(right)
        return overflow ? Int64.max : value
    }

    private static func usageTokens(for snapshot: TokenUsageSnapshot) -> Int64 {
        [
            snapshot.inputTokens,
            snapshot.cachedInputTokens,
            snapshot.cacheWriteTokens,
            snapshot.outputTokens,
            snapshot.reasoningTokens
        ].reduce(0) { saturatingAdd($0, max(0, $1)) }
    }
}
