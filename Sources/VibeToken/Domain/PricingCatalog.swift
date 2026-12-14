import Foundation

struct PricingCatalog: Sendable {
    let version: String
    let verifiedAt: Date
    let sourceURLs: [String]
    private let rules: [String: [ModelPricingRule]]
    private let aliases: [String: String]

    init(
        version: String,
        verifiedAt: Date,
        sourceURLs: [String],
        rules: [ModelPricingRule],
        aliases: [String: String] = [:]
    ) {
        self.version = version
        self.verifiedAt = verifiedAt
        self.sourceURLs = sourceURLs
        self.rules = Dictionary(grouping: rules, by: \.canonicalModel)
            .mapValues { periods in
                periods.sorted {
                    ($0.effectiveFrom ?? .distantPast) > ($1.effectiveFrom ?? .distantPast)
                }
            }
        self.aliases = aliases
    }

    func match(
        model rawModel: String,
        at date: Date,
        context: PricingContext = .short
    ) -> MatchedModelPricing? {
        var normalizedModel = Self.normalize(rawModel)
        var tier: String?

        for candidateTier in ["ultrafast", "priority", "fast", "flex", "batch"]
        where normalizedModel.hasSuffix("-\(candidateTier)") {
            normalizedModel.removeLast(candidateTier.count + 1)
            tier = candidateTier
            break
        }

        let canonicalModel = aliases[normalizedModel] ?? normalizedModel
        guard let rule = rules[canonicalModel]?.first(where: { rule in
            let isAfterStart = rule.effectiveFrom.map { date >= $0 } ?? true
            let isBeforeEnd = rule.effectiveUntil.map { date < $0 } ?? true
            return isAfterStart && isBeforeEnd
        }) else { return nil }
        // 明确带档位的模型只能使用已公布的对应价格，不能静默降为 Standard。
        if let tier, rule.tierRates[tier] == nil, rule.longContextTierRates[tier] == nil {
            return nil
        }
        let matchedTier = tier
        let rate: TokenPriceRate
        if let matchedTier {
            rate = context == .long
                ? rule.longContextTierRates[matchedTier]
                    ?? rule.tierRates[matchedTier]
                    ?? rule.longContextRate
                    ?? rule.standardRate
                : rule.tierRates[matchedTier] ?? rule.standardRate
        } else {
            rate = context == .long ? rule.longContextRate ?? rule.standardRate : rule.standardRate
        }

        return MatchedModelPricing(
            canonicalModel: canonicalModel,
            tier: matchedTier,
            rate: rate,
            catalogVersion: version
        )
    }

    private static func normalize(_ model: String) -> String {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let separator = trimmed.lastIndex(of: "/") else { return trimmed }
        return String(trimmed[trimmed.index(after: separator)...])
    }
}

extension PricingCatalog {
    // 2027-03-01 00:00 America/Los_Angeles，按官方公布的优惠截止时间切换。
    private static let gpt62UltrafastPromotionEnd = Date(timeIntervalSince1970: 1_803_888_000)

    static let officialAPI = PricingCatalog(
        version: "official-api-2026-12-14-v6",
        verifiedAt: Date(timeIntervalSince1970: 1_797_206_400),
        sourceURLs: [
            "https://developers.openai.com/api/docs/pricing/",
            "https://platform.claude.com/docs/en/about-claude/pricing",
            "https://ai.google.dev/gemini-api/docs/pricing"
        ],
        rules: [
            // OpenAI / Codex. GPT-6.3 Astra verified 2026-12-14; cache writes use the 30m column.
            contextPricedRule(
                "gpt-6.3-astra",
                standardShort: rate(8_000_000, 40_000_000, 400_000, 10_000_000),
                standardLong: rate(16_000_000, 60_000_000, 800_000, 20_000_000),
                fastShort: rate(16_000_000, 80_000_000, 800_000, 20_000_000),
                fastLong: rate(32_000_000, 120_000_000, 1_600_000, 40_000_000),
                batchShort: rate(4_000_000, 20_000_000, 200_000, 5_000_000),
                batchLong: rate(8_000_000, 30_000_000, 400_000, 10_000_000)
            ),
            // Earlier OpenAI rates verified 2026-11-26.
            contextPricedRule(
                "gpt-6.2-astra",
                standardShort: rate(8_000_000, 40_000_000, 400_000, 10_000_000),
                standardLong: rate(16_000_000, 60_000_000, 800_000, 20_000_000),
                fastShort: rate(16_000_000, 80_000_000, 800_000, 20_000_000),
                fastLong: rate(32_000_000, 120_000_000, 1_600_000, 40_000_000),
                batchShort: rate(4_000_000, 20_000_000, 200_000, 5_000_000),
                batchLong: rate(8_000_000, 30_000_000, 400_000, 10_000_000),
                ultrafastShort: rate(24_000_000, 120_000_000, 1_200_000, 30_000_000),
                ultrafastLong: rate(48_000_000, 180_000_000, 2_400_000, 60_000_000),
                effectiveUntil: gpt62UltrafastPromotionEnd
            ),
            contextPricedRule(
                "gpt-6.2-astra",
                standardShort: rate(8_000_000, 40_000_000, 400_000, 10_000_000),
                standardLong: rate(16_000_000, 60_000_000, 800_000, 20_000_000),
                fastShort: rate(16_000_000, 80_000_000, 800_000, 20_000_000),
                fastLong: rate(32_000_000, 120_000_000, 1_600_000, 40_000_000),
                batchShort: rate(4_000_000, 20_000_000, 200_000, 5_000_000),
                batchLong: rate(8_000_000, 30_000_000, 400_000, 10_000_000),
                ultrafastShort: rate(48_000_000, 240_000_000, 2_400_000, 60_000_000),
                ultrafastLong: rate(96_000_000, 360_000_000, 4_800_000, 120_000_000),
                effectiveFrom: gpt62UltrafastPromotionEnd
            ),
            contextPricedRule(
                "gpt-6.2-sol",
                standardShort: rate(2_000_000, 10_000_000, 100_000, 2_500_000),
                standardLong: rate(4_000_000, 15_000_000, 200_000, 5_000_000),
                fastShort: rate(4_000_000, 20_000_000, 200_000, 5_000_000),
                fastLong: rate(8_000_000, 30_000_000, 400_000, 10_000_000),
                batchShort: rate(1_000_000, 5_000_000, 50_000, 1_250_000),
                batchLong: rate(2_000_000, 7_500_000, 100_000, 2_500_000),
                ultrafastShort: rate(6_000_000, 30_000_000, 300_000, 7_500_000),
                ultrafastLong: rate(12_000_000, 45_000_000, 600_000, 15_000_000),
                effectiveUntil: gpt62UltrafastPromotionEnd
            ),
            contextPricedRule(
                "gpt-6.2-sol",
                standardShort: rate(2_000_000, 10_000_000, 100_000, 2_500_000),
                standardLong: rate(4_000_000, 15_000_000, 200_000, 5_000_000),
                fastShort: rate(4_000_000, 20_000_000, 200_000, 5_000_000),
                fastLong: rate(8_000_000, 30_000_000, 400_000, 10_000_000),
                batchShort: rate(1_000_000, 5_000_000, 50_000, 1_250_000),
                batchLong: rate(2_000_000, 7_500_000, 100_000, 2_500_000),
                ultrafastShort: rate(12_000_000, 60_000_000, 600_000, 15_000_000),
                ultrafastLong: rate(24_000_000, 90_000_000, 1_200_000, 30_000_000),
                effectiveFrom: gpt62UltrafastPromotionEnd
            ),
            contextPricedRule(
                "gpt-6.1-sol",
                standardShort: rate(2_000_000, 10_000_000, 100_000, 2_500_000),
                standardLong: rate(4_000_000, 15_000_000, 200_000, 5_000_000),
                flexShort: rate(1_000_000, 5_000_000, 50_000, 1_250_000),
                flexLong: rate(2_000_000, 7_500_000, 100_000, 2_500_000),
                fastShort: rate(4_000_000, 20_000_000, 200_000, 5_000_000),
                fastLong: rate(8_000_000, 30_000_000, 400_000, 10_000_000),
                ultrafastShort: rate(12_000_000, 60_000_000, 600_000, 15_000_000),
                ultrafastLong: rate(24_000_000, 90_000_000, 1_200_000, 30_000_000)
            ),
            contextPricedRule(
                "gpt-6.1-terra",
                standardShort: rate(1_000_000, 5_000_000, 50_000, 1_250_000),
                standardLong: rate(2_000_000, 7_500_000, 100_000, 2_500_000),
                flexShort: rate(500_000, 2_500_000, 25_000, 625_000),
                flexLong: rate(1_000_000, 3_750_000, 50_000, 1_250_000),
                fastShort: rate(2_000_000, 10_000_000, 100_000, 2_500_000),
                fastLong: rate(4_000_000, 15_000_000, 200_000, 5_000_000)
            ),
            rule("gpt-5", 1_250_000, 10_000_000, 125_000),
            rule("gpt-5-mini", 250_000, 2_000_000, 25_000),
            rule("gpt-5-nano", 50_000, 400_000, 5_000),
            rule("gpt-5.1", 1_250_000, 10_000_000, 125_000),
            rule("gpt-5.2", 1_750_000, 14_000_000, 175_000),
            rule("gpt-5.3-codex", 1_750_000, 14_000_000, 175_000),
            rule("gpt-5.4", 2_500_000, 15_000_000, 250_000),
            rule("gpt-5.4-mini", 750_000, 4_500_000, 75_000),
            rule("gpt-5.4-nano", 200_000, 1_250_000, 20_000),
            rule(
                "gpt-5.5",
                5_000_000,
                30_000_000,
                500_000,
                tiers: [
                    "priority": rate(12_500_000, 75_000_000, 1_250_000),
                    "flex": rate(2_500_000, 15_000_000, 250_000)
                ]
            ),
            rule("gpt-5.5-pro", 30_000_000, 180_000_000, nil),
            rule("gpt-5.4-pro", 30_000_000, 180_000_000, nil),
            rule("gpt-5.2-pro", 21_000_000, 168_000_000, nil),
            rule("gpt-5-pro", 15_000_000, 120_000_000, nil),
            contextPricedRule(
                "gpt-6-astra",
                standardShort: rate(10_000_000, 50_000_000, 1_000_000, 12_500_000),
                standardLong: rate(20_000_000, 75_000_000, 2_000_000, 25_000_000),
                flexShort: rate(5_000_000, 25_000_000, 500_000, 6_250_000),
                flexLong: rate(10_000_000, 37_500_000, 1_000_000, 12_500_000),
                fastShort: rate(20_000_000, 100_000_000, 2_000_000, 25_000_000),
                fastLong: rate(40_000_000, 150_000_000, 4_000_000, 50_000_000),
                ultrafastShort: rate(60_000_000, 300_000_000, 6_000_000, 75_000_000),
                ultrafastLong: rate(120_000_000, 450_000_000, 12_000_000, 150_000_000)
            ),
            contextPricedRule(
                "gpt-6-sol",
                standardShort: rate(2_000_000, 10_000_000, 200_000, 2_500_000),
                standardLong: rate(4_000_000, 15_000_000, 400_000, 5_000_000),
                flexShort: rate(1_000_000, 5_000_000, 100_000, 1_250_000),
                flexLong: rate(2_000_000, 7_500_000, 200_000, 2_500_000),
                fastShort: rate(4_000_000, 20_000_000, 400_000, 5_000_000),
                fastLong: rate(8_000_000, 30_000_000, 800_000, 10_000_000)
            ),
            contextPricedRule(
                "gpt-6-luna",
                standardShort: rate(100_000, 500_000, 10_000, 125_000),
                standardLong: rate(200_000, 750_000, 20_000, 250_000),
                flexShort: rate(50_000, 250_000, 5_000, 62_500),
                flexLong: rate(100_000, 375_000, 10_000, 125_000),
                fastShort: rate(200_000, 1_000_000, 20_000, 250_000),
                fastLong: rate(400_000, 1_500_000, 40_000, 500_000)
            ),
            contextPricedRule(
                "gpt-5.6-sol",
                standardShort: rate(4_000_000, 20_000_000, 400_000, 5_000_000),
                standardLong: rate(8_000_000, 30_000_000, 800_000, 10_000_000),
                flexShort: rate(2_000_000, 10_000_000, 200_000, 2_500_000),
                flexLong: rate(4_000_000, 15_000_000, 400_000, 5_000_000),
                fastShort: rate(8_000_000, 40_000_000, 800_000, 10_000_000),
                fastLong: rate(16_000_000, 60_000_000, 1_600_000, 20_000_000)
            ),
            contextPricedRule(
                "gpt-5.6-terra",
                standardShort: rate(2_000_000, 12_000_000, 200_000, 2_500_000),
                standardLong: rate(4_000_000, 18_000_000, 400_000, 5_000_000),
                flexShort: rate(1_000_000, 6_000_000, 100_000, 1_250_000),
                flexLong: rate(2_000_000, 9_000_000, 200_000, 2_500_000),
                fastShort: rate(4_000_000, 24_000_000, 400_000, 5_000_000),
                fastLong: rate(8_000_000, 36_000_000, 800_000, 10_000_000)
            ),
            contextPricedRule(
                "gpt-5.6-luna",
                standardShort: rate(200_000, 1_200_000, 20_000, 250_000),
                standardLong: rate(400_000, 1_800_000, 40_000, 500_000),
                flexShort: rate(100_000, 600_000, 10_000, 125_000),
                flexLong: rate(200_000, 900_000, 20_000, 250_000),
                fastShort: rate(400_000, 2_400_000, 40_000, 500_000),
                fastLong: rate(800_000, 3_600_000, 80_000, 1_000_000)
            ),
            rule("gpt-5.5-codex", 2_500_000, 15_000_000, 250_000),
            rule("gpt-5.4-codex", 2_500_000, 15_000_000, 250_000),
            rule("gpt-5-codex", 1_250_000, 10_000_000, 125_000),
            rule("gpt-5.2-codex", 1_750_000, 14_000_000, 175_000),
            rule("gpt-5.1-codex", 1_250_000, 10_000_000, 125_000),
            rule("gpt-5.1-codex-mini", 250_000, 2_000_000, 25_000),
            rule("gpt-5.1-codex-max", 1_250_000, 10_000_000, 125_000),
            rule("codex-mini-latest", 1_500_000, 6_000_000, 375_000),

            // Anthropic. These entries use the 5-minute write price; logs merge cache TTLs.
            claudeRule("claude-fable-5-2", rate(8_000_000, 40_000_000, 200_000, 10_000_000), fast: true),
            claudeRule("claude-mythos-5-2", rate(8_000_000, 40_000_000, 200_000, 10_000_000), fast: true),
            claudeRule("claude-fable-5-1", rate(10_000_000, 50_000_000, 250_000, 12_500_000)),
            claudeRule("claude-mythos-5-1", rate(10_000_000, 50_000_000, 250_000, 12_500_000)),
            claudeRule("claude-opus-5-5", rate(4_000_000, 20_000_000, 200_000, 5_000_000), fast: true),
            claudeRule("claude-sonnet-5-5", rate(2_000_000, 10_000_000, 100_000, 2_500_000)),
            claudeRule(
                "claude-haiku-5-5", rate(100_000, 500_000, 10_000, 125_000),
                long: rate(500_000, 2_500_000, 50_000, 625_000)
            ),
            // Older entries retain the normal input-rate estimate for cache creation.
            rule("claude-fable-5", 10_000_000, 50_000_000, 1_000_000),
            rule("claude-mythos-5", 10_000_000, 50_000_000, 1_000_000),
            rule("claude-opus-5", 5_000_000, 25_000_000, 500_000),
            rule("claude-opus-4-8", 5_000_000, 25_000_000, 500_000),
            rule("claude-opus-4-7", 5_000_000, 25_000_000, 500_000),
            rule("claude-opus-4-6", 5_000_000, 25_000_000, 500_000),
            rule("claude-opus-4-5", 5_000_000, 25_000_000, 500_000),
            rule("claude-opus-4-1", 15_000_000, 75_000_000, 1_500_000),
            rule("claude-opus-4", 15_000_000, 75_000_000, 1_500_000),
            rule(
                "claude-sonnet-5",
                2_000_000,
                10_000_000,
                200_000,
                effectiveUntil: Date(timeIntervalSince1970: 1_788_220_800)
            ),
            rule(
                "claude-sonnet-5",
                3_000_000,
                15_000_000,
                300_000,
                effectiveFrom: Date(timeIntervalSince1970: 1_788_220_800)
            ),
            rule("claude-sonnet-4-6", 3_000_000, 15_000_000, 300_000),
            rule("claude-sonnet-4-5", 3_000_000, 15_000_000, 300_000),
            rule("claude-sonnet-4", 3_000_000, 15_000_000, 300_000),
            rule("claude-haiku-4-5", 1_000_000, 5_000_000, 100_000),
            rule("claude-haiku-3-5", 800_000, 4_000_000, 80_000),

            // Google Gemini. Text rates are used for coding-tool telemetry.
            gemini4Rule("gemini-4-carbon", 4_000_000, 20_000_000, 200_000),
            gemini4Rule("gemini-4-argon", 4_000_000, 20_000_000, 200_000),
            gemini4Rule("gemini-4-neon", 3_000_000, 15_000_000, 150_000),
            gemini4Rule("gemini-4-hydrogen", 1_500_000, 7_500_000, 75_000),
            rule("gemini-3-6-flash", 1_500_000, 7_500_000, 150_000),
            rule("gemini-3-5-flash", 1_500_000, 9_000_000, 150_000),
            rule("gemini-3-5-flash-lite", 300_000, 2_500_000, 30_000),
            rule("gemini-3-1-pro-preview", 2_000_000, 12_000_000, 200_000),
            rule("gemini-3-1-flash-lite", 250_000, 1_500_000, 25_000),
            rule("gemini-3-flash-preview", 500_000, 3_000_000, 50_000),
            rule("gemini-2-5-pro", 1_250_000, 10_000_000, 125_000),
            rule("gemini-2-5-flash", 300_000, 2_500_000, 30_000),
            rule("gemini-2-5-flash-lite", 100_000, 400_000, 10_000),
            rule("gemini-2-0-flash", 100_000, 400_000, 25_000),
            rule("gemini-2-0-flash-lite", 75_000, 300_000, nil)
        ],
        aliases: [
            "gpt-6": "gpt-6-astra",
            "gpt-5.6": "gpt-5.6-sol",
            "gpt-5-6": "gpt-5.6-sol",
            "gpt-5-6-sol": "gpt-5.6-sol",
            "gpt-5-6-terra": "gpt-5.6-terra",
            "gpt-5-6-luna": "gpt-5.6-luna",
            "claude-fable-5.2": "claude-fable-5-2",
            "claude-mythos-5.2": "claude-mythos-5-2",
            "claude-fable-5.1": "claude-fable-5-1",
            "claude-mythos-5.1": "claude-mythos-5-1",
            "claude-opus-5.5": "claude-opus-5-5",
            "claude-sonnet-5.5": "claude-sonnet-5-5",
            "claude-haiku-5.5": "claude-haiku-5-5",
            "claude-opus-4.8": "claude-opus-4-8",
            "claude-opus-4.7": "claude-opus-4-7",
            "claude-opus-4.6": "claude-opus-4-6",
            "claude-opus-4.5": "claude-opus-4-5",
            "claude-opus-4.1": "claude-opus-4-1",
            "claude-sonnet-4.6": "claude-sonnet-4-6",
            "claude-sonnet-4.5": "claude-sonnet-4-5",
            "claude-haiku-4.5": "claude-haiku-4-5",
            "claude-haiku-3.5": "claude-haiku-3-5",
            "claude-opus-4-1-20250805": "claude-opus-4-1",
            "claude-opus-4-20250514": "claude-opus-4",
            "claude-opus-4-5-20251101": "claude-opus-4-5",
            "claude-sonnet-4-20250514": "claude-sonnet-4",
            "claude-sonnet-4-5-20250929": "claude-sonnet-4-5",
            "claude-haiku-4-5-20251001": "claude-haiku-4-5",
            "gemini-3.6-flash": "gemini-3-6-flash",
            "gemini-3.5-flash": "gemini-3-5-flash",
            "gemini-3.5-flash-lite": "gemini-3-5-flash-lite",
            "gemini-3.1-pro-preview": "gemini-3-1-pro-preview",
            "gemini-3.1-pro-preview-customtools": "gemini-3-1-pro-preview",
            "gemini-3.1-flash-lite": "gemini-3-1-flash-lite",
            "gemini-2.5-pro": "gemini-2-5-pro",
            "gemini-2.5-flash": "gemini-2-5-flash",
            "gemini-2.5-flash-lite": "gemini-2-5-flash-lite",
            "gemini-2.5-flash-lite-preview-09-2025": "gemini-2-5-flash-lite",
            "gemini-2.0-flash": "gemini-2-0-flash",
            "gemini-2.0-flash-lite": "gemini-2-0-flash-lite"
        ]
    )

    private static func rule(
        _ model: String,
        _ input: Int64,
        _ output: Int64,
        _ cachedInput: Int64?,
        cacheWriteInput: Int64? = nil,
        tiers: [String: TokenPriceRate] = [:],
        longContextRate: TokenPriceRate? = nil,
        longContextTierRates: [String: TokenPriceRate] = [:],
        effectiveFrom: Date? = nil,
        effectiveUntil: Date? = nil
    ) -> ModelPricingRule {
        ModelPricingRule(
            canonicalModel: model,
            standardRate: rate(input, output, cachedInput, cacheWriteInput),
            longContextRate: longContextRate,
            tierRates: tiers,
            longContextTierRates: longContextTierRates,
            effectiveFrom: effectiveFrom,
            effectiveUntil: effectiveUntil
        )
    }

    private static func claudeRule(
        _ model: String, _ standard: TokenPriceRate, long: TokenPriceRate? = nil, fast: Bool = false
    ) -> ModelPricingRule {
        // Batch 和 Fast 的倍数同样适用于缓存读写。
        var tiers = ["batch": standard.scaled(by: 1, over: 2)]
        if fast { tiers["fast"] = standard.scaled(by: 2) }
        return ModelPricingRule(
            canonicalModel: model,
            standardRate: standard,
            longContextRate: long,
            tierRates: tiers,
            longContextTierRates: long.map { ["batch": $0.scaled(by: 1, over: 2)] } ?? [:],
            effectiveFrom: nil,
            effectiveUntil: nil
        )
    }

    private static func gemini4Rule(
        _ model: String, _ input: Int64, _ output: Int64, _ cached: Int64
    ) -> ModelPricingRule {
        let standard = rate(input, output, cached)
        let discounted = standard.scaled(by: 1, over: 2)
        return rule(model, input, output, cached, tiers: [
            "batch": discounted, "flex": discounted, "priority": standard.scaled(by: 9, over: 5)
        ])
    }

    private static func contextPricedRule(
        _ model: String,
        standardShort: TokenPriceRate,
        standardLong: TokenPriceRate,
        flexShort: TokenPriceRate? = nil,
        flexLong: TokenPriceRate? = nil,
        fastShort: TokenPriceRate,
        fastLong: TokenPriceRate,
        batchShort: TokenPriceRate? = nil,
        batchLong: TokenPriceRate? = nil,
        ultrafastShort: TokenPriceRate? = nil,
        ultrafastLong: TokenPriceRate? = nil,
        effectiveFrom: Date? = nil,
        effectiveUntil: Date? = nil
    ) -> ModelPricingRule {
        let tiers: [String: TokenPriceRate?] = [
            "batch": batchShort ?? flexShort, "flex": flexShort,
            "fast": fastShort, "priority": fastShort, "ultrafast": ultrafastShort
        ]
        let longTiers: [String: TokenPriceRate?] = [
            "batch": batchLong ?? flexLong, "flex": flexLong,
            "fast": fastLong, "priority": fastLong, "ultrafast": ultrafastLong
        ]
        return ModelPricingRule(
            canonicalModel: model,
            standardRate: standardShort,
            longContextRate: standardLong,
            tierRates: tiers.compactMapValues { $0 },
            longContextTierRates: longTiers.compactMapValues { $0 },
            effectiveFrom: effectiveFrom,
            effectiveUntil: effectiveUntil
        )
    }

    private static func rate(
        _ input: Int64,
        _ output: Int64,
        _ cachedInput: Int64?,
        _ cacheWriteInput: Int64? = nil
    ) -> TokenPriceRate {
        TokenPriceRate(
            inputMicrosPerMillion: input,
            outputMicrosPerMillion: output,
            cachedInputMicrosPerMillion: cachedInput,
            cacheWriteInputMicrosPerMillion: cacheWriteInput
        )
    }
}

private extension TokenPriceRate {
    func scaled(by numerator: Int64, over denominator: Int64 = 1) -> TokenPriceRate {
        func scale(_ value: Int64) -> Int64 { value * numerator / denominator }
        return TokenPriceRate(
            inputMicrosPerMillion: scale(inputMicrosPerMillion),
            outputMicrosPerMillion: scale(outputMicrosPerMillion),
            cachedInputMicrosPerMillion: cachedInputMicrosPerMillion.map(scale),
            cacheWriteInputMicrosPerMillion: cacheWriteInputMicrosPerMillion.map(scale)
        )
    }
}
