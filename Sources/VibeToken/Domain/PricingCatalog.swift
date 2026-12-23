import Foundation

struct PricingCatalog: Sendable {
    let version: String
    let verifiedAt: Date
    let sourceURLs: [String]
    let effectiveBoundaries: [Date]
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
        self.effectiveBoundaries = Set(rules.flatMap { [$0.effectiveFrom, $0.effectiveUntil] }.compactMap { $0 }).sorted()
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
        let (normalizedModel, tier) = Self.splitTier(Self.normalize(rawModel))

        let canonicalModel = aliases[normalizedModel] ?? normalizedModel
        guard let rule = rules[canonicalModel]?.first(where: { rule in
            let isAfterStart = rule.effectiveFrom.map { date >= $0 } ?? true
            let isBeforeEnd = rule.effectiveUntil.map { date < $0 } ?? true
            return isAfterStart && isBeforeEnd
        }) else { return nil }
        // 明确带档位的模型只能使用已公布的对应价格，不能静默降为 Standard。
        let usesLongRate = context == .long && rule.longContextRate != nil
        let rate: TokenPriceRate
        if let tier {
            let tiers = usesLongRate ? rule.longContextTierRates : rule.tierRates
            guard let tierRate = tiers[tier] else { return nil }
            rate = tierRate
        } else {
            rate = context == .long ? rule.longContextRate ?? rule.standardRate : rule.standardRate
        }

        let effectiveRate: TokenPriceRate
        if tier == nil, let schedule = DeepSeekPricing.schedule[canonicalModel] {
            guard let multiplier = schedule.multiplier(at: date) else { return nil }
            effectiveRate = rate.scaled(by: multiplier)
        } else {
            effectiveRate = rate
        }
        return MatchedModelPricing(
            canonicalModel: canonicalModel,
            tier: tier,
            rate: effectiveRate,
            catalogVersion: version,
            currencyCode: rule.currencyCode
        )
    }

    // 与采集端共用同一组后缀，保留供应商前缀及模型本身的大小写。
    static let tierSuffixes = ["ultrafast", "priority", "fast", "flex", "batch", "background-2h", "background-8h"]

    static func splitTier(_ model: String) -> (base: String, tier: String?) {
        let lowercased = model.lowercased()
        // 部分线路的完整 ID 就以 -fast 结尾，不是可拆分的服务档位。
        if openCodeModelIDs.contains(lowercased) { return (model, nil) }
        if lowercased.hasSuffix("-unpriced") { return (String(model.dropLast("-unpriced".count)), "unpriced") }
        for tier in tierSuffixes where lowercased.hasSuffix("-\(tier)") {
            return (String(model.dropLast(tier.count + 1)), tier)
        }
        return (model, nil)
    }

    private static func normalize(_ model: String) -> String {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if openCodeModelIDs.contains(trimmed) { return trimmed }
        guard let separator = trimmed.lastIndex(of: "/") else { return trimmed }
        let base = splitTier(trimmed).base
        let routeID = trimmed[..<separator].lastIndex(of: "/").map { String(base[base.index(after: $0)...]) } ?? base
        if let route = routeAliases[routeID] { return route + trimmed.dropFirst(base.count) }
        // 万擎是百炼的独立报价线路。即使有外层 provider 或服务档位，也不能按裸 ID 回退到直连价。
        if let route = trimmed.range(of: "vanchin/", options: .backwards),
           route.lowerBound == trimmed.startIndex || trimmed[trimmed.index(before: route.lowerBound)] == "/" {
            return String(trimmed[route.lowerBound...])
        }
        return String(trimmed[trimmed.index(after: separator)...])
    }
}

extension PricingCatalog {
    // 2027-03-01 00:00 America/Los_Angeles，按官方公布的优惠截止时间切换。
    private static let gpt62UltrafastPromotionEnd = Date(timeIntervalSince1970: 1_803_888_000)
    // 只标注日期的价格变更按 UTC 零点估算，生效区间左闭右开。
    private static let solPromotionStart = Date(timeIntervalSince1970: 1_787_270_400) // 2026-08-21
    private static let solPromotionEnd = Date(timeIntervalSince1970: 1_795_996_800) // 2026-11-30
    static let claude56Start = Date(timeIntervalSince1970: 1_797_811_200) // 2026-12-21
    static let opus56Rate = rate(4_000_000, 20_000_000, 200_000, 5_000_000)

    static let officialAPI = PricingCatalog(
        version: "official-api-2026-12-23-v10",
        verifiedAt: Date(timeIntervalSince1970: 1_797_984_000),
        sourceURLs: [
            "https://developers.openai.com/api/docs/pricing/",
            "https://developers.openai.com/api/docs/guides/background/",
            "https://platform.claude.com/docs/en/about-claude/pricing",
            "https://platform.claude.com/docs/en/build-with-claude/fast-mode",
            "https://platform.claude.com/docs/en/models/overview",
            "https://docs.cloud.google.com/gemini/platform/models/partner-models/claude/opus-5-6",
            "https://aistudio.google.com/docs/pricing",
            "https://aistudio.google.com/docs/live-api/live-interactions",
            "https://aistudio.google.com/api-reference/interactions-api",
            "https://antigravity.google/docs/cli/headless/",
            "https://opencode.ai/docs/console/models/",
            "https://hyper.charm.land/v1/models",
            "https://docs.venice.ai/changelog",
            "https://venice.ai/models/deepseek-v4-1-flash-1214-unrestricted",
            "https://docs.grok.com/developers/pricing",
            "https://api-docs.deepseek.com/quick_start/pricing/",
            "https://platform.minimax.io/docs/pricing/overview",
            "https://platform.kimi.ai/docs/pricing/chat",
            "https://www.kimi.com/en/blog/kimi-k3-2-flash",
            "https://www.kimi.com/resources/kimi-k3-2-flash-pricing",
            "https://platform.kimi.ai/docs/guide/context-caching",
            "https://mimo.mi.com/docs/en-US/price/pay-as-you-go.md",
            "https://docs.z.ai/guides/overview/pricing",
            "https://www.alibabacloud.com/help/en/model-studio/model-pricing",
            "https://www.alibabacloud.com/help/en/model-studio/deepseek-v4-1-flash",
            "https://help.aliyun.com/zh/model-studio/model-pricing",
            "https://help.aliyun.com/zh/model-studio/context-cache",
            "https://help.aliyun.com/zh/model-studio/newly-released-models",
            "https://console.volcengine.com/ark/region:cn-beijing/docs/model-pricing",
            "https://docs.volcengine.com/docs/ark/chat-api",
            "https://console.volcengine.com/ark/region:cn-beijing/docs/model-release-announcement",
            "https://docs.mistral.ai/inference/pricing",
            "https://aws.amazon.com/products/ergo/pricing/",
            "https://dev.meta.ai/products/meta-model-api",
            "https://dev.meta.ai/help/policies-and-privacy/contributor-tier"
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
            rule("gpt-5.1", 1_250_000, 10_000_000, 125_000, tiers: openAITiers(
                fast: rate(2_500_000, 20_000_000, 250_000), discounted: rate(625_000, 5_000_000, 62_500))),
            rule("gpt-5.2", 1_750_000, 14_000_000, 175_000, tiers: openAITiers(
                fast: rate(3_500_000, 28_000_000, 350_000), discounted: rate(875_000, 7_000_000, 87_500))),
            rule("gpt-5.3-codex", 1_750_000, 14_000_000, 175_000,
                 tiers: openAITiers(fast: rate(3_500_000, 28_000_000, 350_000))),
            rule(
                "gpt-5.4", 2_500_000, 15_000_000, 250_000,
                tiers: openAITiers(fast: rate(5_000_000, 30_000_000, 500_000),
                                   discounted: rate(1_250_000, 7_500_000, 130_000)),
                longContextRate: rate(5_000_000, 22_500_000, 500_000),
                longContextTierRates: openAITiers(discounted: rate(2_500_000, 11_250_000, 250_000))
            ),
            rule("gpt-5.4-mini", 750_000, 4_500_000, 75_000, tiers: openAITiers(
                fast: rate(1_500_000, 9_000_000, 150_000), discounted: rate(375_000, 2_250_000, 37_500))),
            rule("gpt-5.4-nano", 200_000, 1_250_000, 20_000,
                 tiers: openAITiers(discounted: rate(100_000, 625_000, 10_000))),
            rule(
                "gpt-5.5", 5_000_000, 30_000_000, 500_000,
                tiers: openAITiers(fast: rate(12_500_000, 75_000_000, 1_250_000),
                                   discounted: rate(2_500_000, 15_000_000, 250_000)),
                longContextRate: rate(10_000_000, 45_000_000, 1_000_000),
                longContextTierRates: openAITiers(discounted: rate(5_000_000, 22_500_000, 500_000))
            ),
            rule("gpt-5.5-pro", 30_000_000, 180_000_000, nil,
                 tiers: openAITiers(discounted: rate(15_000_000, 90_000_000, nil)),
                 longContextRate: rate(60_000_000, 270_000_000, nil)),
            rule("gpt-5.4-pro", 30_000_000, 180_000_000, nil,
                 tiers: openAITiers(discounted: rate(15_000_000, 90_000_000, nil)),
                 longContextRate: rate(60_000_000, 270_000_000, nil),
                 longContextTierRates: openAITiers(discounted: rate(30_000_000, 135_000_000, nil))),
            rule("gpt-5.2-pro", 21_000_000, 168_000_000, nil, tiers: ["batch": rate(10_500_000, 84_000_000, nil)]),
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
            solRule(until: solPromotionStart),
            solRule(from: solPromotionStart, until: solPromotionEnd, promotional: true),
            solRule(from: solPromotionEnd),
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
            rule("chat-latest", 5_000_000, 30_000_000, 500_000),
            rule("gpt-5-search-api", 1_250_000, 10_000_000, 125_000),
            rule("gpt-4.1", 2_000_000, 8_000_000, 500_000, tiers: openAITiers(
                fast: rate(3_500_000, 14_000_000, 875_000), batch: rate(1_000_000, 4_000_000, nil))),
            rule("gpt-4.1-mini", 400_000, 1_600_000, 100_000, tiers: openAITiers(
                fast: rate(700_000, 2_800_000, 175_000), batch: rate(200_000, 800_000, nil))),
            rule("gpt-4o", 2_500_000, 10_000_000, 1_250_000, tiers: openAITiers(
                fast: rate(4_250_000, 17_000_000, 2_125_000), batch: rate(1_250_000, 5_000_000, nil))),
            rule("gpt-4o-mini", 150_000, 600_000, 75_000, tiers: openAITiers(
                fast: rate(250_000, 1_000_000, 125_000), batch: rate(75_000, 300_000, nil))),

            // Anthropic. The base write price is for 5 minutes; CostEstimator prices 1h writes separately.
            claudeRule("claude-opus-5-6", opus56Rate, from: claude56Start),
            claudeRule("claude-sonnet-5-6", rate(2_000_000, 10_000_000, 100_000, 2_500_000), from: claude56Start),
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
            claudeRule("claude-fable-5", rate(10_000_000, 50_000_000, 1_000_000, 12_500_000)),
            claudeRule("claude-mythos-5", rate(10_000_000, 50_000_000, 1_000_000, 12_500_000)),
            claudeRule("claude-opus-5", rate(5_000_000, 25_000_000, 500_000, 6_250_000), fast: true),
            claudeRule("claude-opus-4-8", rate(5_000_000, 25_000_000, 500_000, 6_250_000)),
            claudeRule("claude-opus-4-7", rate(5_000_000, 25_000_000, 500_000, 6_250_000)),
            claudeRule("claude-opus-4-6", rate(5_000_000, 25_000_000, 500_000, 6_250_000)),
            claudeRule("claude-opus-4-5", rate(5_000_000, 25_000_000, 500_000, 6_250_000)),
            claudeRule("claude-opus-4-1", rate(15_000_000, 75_000_000, 1_500_000, 18_750_000)),
            claudeRule("claude-opus-4", rate(15_000_000, 75_000_000, 1_500_000, 18_750_000)),
            claudeRule("claude-sonnet-5", rate(2_000_000, 10_000_000, 200_000, 2_500_000)),
            claudeRule("claude-sonnet-4-6", rate(3_000_000, 15_000_000, 300_000, 3_750_000)),
            claudeRule("claude-sonnet-4-5", rate(3_000_000, 15_000_000, 300_000, 3_750_000)),
            claudeRule("claude-sonnet-4", rate(3_000_000, 15_000_000, 300_000, 3_750_000)),
            claudeRule("claude-haiku-4-5", rate(1_000_000, 5_000_000, 100_000, 1_250_000)),
            claudeRule("claude-haiku-3-5", rate(800_000, 4_000_000, 80_000, 1_000_000))
        ] + geminiRules() + additionalTextRules() + openCodeRules + chinaRouteRules() + providerRules,
        aliases: [
            "gpt-6": "gpt-6-astra",
            "gpt-5.4-2026-03-05": "gpt-5.4",
            "gpt-5.4-mini-2026-03-17": "gpt-5.4-mini",
            "gpt-5.4-nano-2026-03-17": "gpt-5.4-nano",
            "gpt-5.5-2026-04-23": "gpt-5.5",
            "gpt-5.6": "gpt-5.6-sol",
            "gpt-5-6": "gpt-5.6-sol",
            "gpt-5-6-sol": "gpt-5.6-sol",
            "gpt-5-6-terra": "gpt-5.6-terra",
            "gpt-5-6-luna": "gpt-5.6-luna",
            "claude-fable-5.2": "claude-fable-5-2",
            "claude-mythos-5.2": "claude-mythos-5-2",
            "claude-fable-5.1": "claude-fable-5-1",
            "claude-mythos-5.1": "claude-mythos-5-1",
            "claude-opus-5.6": "claude-opus-5-6",
            "claude-sonnet-5.6": "claude-sonnet-5-6",
            "global.anthropic.claude-opus-5-6": "claude-opus-5-6",
            "global.anthropic.claude-sonnet-5-6": "claude-sonnet-5-6",
            "claude-opus-5.5": "claude-opus-5-5",
            "claude-sonnet-5.5": "claude-sonnet-5-5",
            "claude-haiku-5.5": "claude-haiku-5-5",
            "claude-opus-5-5-high": "claude-opus-5-5",
            "claude-sonnet-5-5-max": "claude-sonnet-5-5",
            "claude-opus-4.8": "claude-opus-4-8",
            "claude-opus-4.7": "claude-opus-4-7",
            "claude-opus-4.6": "claude-opus-4-6",
            "claude-opus-4.5": "claude-opus-4-5",
            "claude-opus-4.1": "claude-opus-4-1",
            "claude-sonnet-4.6": "claude-sonnet-4-6",
            "claude-sonnet-4.5": "claude-sonnet-4-5",
            "claude-haiku-4.5": "claude-haiku-4-5",
            "claude-haiku-3.5": "claude-haiku-3-5",
            "claude-3-5-haiku-20241022": "claude-haiku-3-5",
            "claude-opus-4-1-20250805": "claude-opus-4-1",
            "claude-opus-4-20250514": "claude-opus-4",
            "claude-opus-4-5-20251101": "claude-opus-4-5",
            "claude-sonnet-4-20250514": "claude-sonnet-4",
            "claude-sonnet-4-5-20250929": "claude-sonnet-4-5",
            "claude-haiku-4-5-20251001": "claude-haiku-4-5",
            "gemini-3.8-flash": "gemini-3-8-flash",
            "gemini-3.7-flash": "gemini-3-7-flash",
            "gemini-3.6-flash": "gemini-3-6-flash",
            "gemini-3.5-flash": "gemini-3-5-flash",
            "gemini-3.5-flash-lite": "gemini-3-5-flash-lite",
            "gemini-3.1-pro-preview": "gemini-3-1-pro-preview",
            "gemini-3.1-pro-preview-customtools": "gemini-3-1-pro-preview",
            "gemini-3-1-pro-preview-customtools": "gemini-3-1-pro-preview",
            "gemini-3.1-flash-lite": "gemini-3-1-flash-lite",
            "gemini-2.5-pro": "gemini-2-5-pro",
            "gemini-2.5-flash": "gemini-2-5-flash",
            "gemini-2.5-flash-lite": "gemini-2-5-flash-lite",
            "gemini-2.5-flash-lite-preview-09-2025": "gemini-2-5-flash-lite",
            "gemini-2.0-flash": "gemini-2-0-flash",
            "gemini-2.0-flash-lite": "gemini-2-0-flash-lite",
            "deepseek-v4-flash": "deepseek-flash",
            "k3.2-flash": "kimi-k3.2-flash",
            "deepseek-v4-flash-vision-exp": "deepseek-flash",
            "deepseek-v4.1-flash-1214": "deepseek-flash",
            "deepseek-v4-pro-0813": "deepseek-v4-pro",
            "mistral-large-4-0": "mistral-large-4"
        ].merging(antigravityAliases(), uniquingKeysWith: { existing, _ in existing })
    )

    // 仅映射已确认的模型与推理强度组合。Orchestrator 不是实际计费模型。
    private static func antigravityAliases() -> [String: String] {
        let models = [
            "gemini-4-neon": ["low", "medium", "high", "xhigh"],
            "gemini-4-carbon": ["low", "medium", "high"],
            "gemini-4-hydrogen": ["low", "medium", "high", "xhigh"],
            "gemini-4-argon": ["medium", "high"],
            "gemini-3.8-flash": ["medium", "high"],
            "gemini-3.7-flash": ["medium", "high"],
            "gemini-3.6-flash": ["medium", "high"]
        ]
        var aliases: [String: String] = [:]
        for (slug, efforts) in models {
            let canonical = slug.replacingOccurrences(of: ".", with: "-")
            let display = slug.replacingOccurrences(of: "-", with: " ")
            aliases[display] = canonical
            for effort in efforts {
                aliases["\(slug)-\(effort)"] = canonical
                aliases["\(display) (\(effort))"] = canonical
            }
        }
        return aliases
    }

    static func rule(
        _ model: String,
        _ input: Int64,
        _ output: Int64,
        _ cachedInput: Int64?,
        cacheWriteInput: Int64? = nil,
        tiers: [String: TokenPriceRate] = [:],
        longContextRate: TokenPriceRate? = nil,
        longContextTierRates: [String: TokenPriceRate] = [:],
        effectiveFrom: Date? = nil,
        effectiveUntil: Date? = nil,
        currencyCode: String = "USD"
    ) -> ModelPricingRule {
        ModelPricingRule(
            canonicalModel: model,
            standardRate: rate(input, output, cachedInput, cacheWriteInput),
            longContextRate: longContextRate,
            tierRates: tiers,
            longContextTierRates: longContextTierRates,
            effectiveFrom: effectiveFrom,
            effectiveUntil: effectiveUntil,
            currencyCode: currencyCode
        )
    }

    static func claudeRule(
        _ model: String, _ standard: TokenPriceRate, long: TokenPriceRate? = nil, fast: Bool = false,
        from: Date? = nil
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
            effectiveFrom: from,
            effectiveUntil: nil
        )
    }

    private static func openAITiers(
        fast: TokenPriceRate? = nil, discounted: TokenPriceRate? = nil, batch: TokenPriceRate? = nil
    ) -> [String: TokenPriceRate] {
        ["fast": fast, "priority": fast, "batch": batch ?? discounted, "flex": discounted].compactMapValues { $0 }
    }

    private static func solRule(from: Date? = nil, until: Date? = nil, promotional: Bool = false) -> ModelPricingRule {
        let short = promotional ? rate(4_000_000, 20_000_000, 400_000, 5_000_000)
                                : rate(5_000_000, 30_000_000, 500_000, 6_250_000)
        let long = promotional ? rate(8_000_000, 30_000_000, 800_000, 10_000_000)
                               : rate(10_000_000, 45_000_000, 1_000_000, 12_500_000)
        return contextPricedRule(
            "gpt-5.6-sol", standardShort: short, standardLong: long,
            flexShort: short.scaled(by: 1, over: 2), flexLong: long.scaled(by: 1, over: 2),
            fastShort: short.scaled(by: 2), fastLong: long.scaled(by: 2),
            effectiveFrom: from, effectiveUntil: until
        )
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
        var tiers: [String: TokenPriceRate?] = [
            "batch": batchShort ?? flexShort, "flex": flexShort,
            "fast": fastShort, "priority": fastShort, "ultrafast": ultrafastShort
        ]
        var longTiers: [String: TokenPriceRate?] = [
            "batch": batchLong ?? flexLong, "flex": flexLong,
            "fast": fastLong, "priority": fastLong, "ultrafast": ultrafastLong
        ]
        if ["gpt-6.3-astra", "gpt-6.2-astra", "gpt-6.2-sol", "gpt-6.1-terra", "gpt-6-luna"].contains(model) {
            for (window, percent) in [("background-2h", Int64(70)), ("background-8h", Int64(60))] {
                tiers[window] = standardShort.scaled(by: percent, over: 100)
                longTiers[window] = standardLong.scaled(by: percent, over: 100)
            }
        }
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

    static func rate(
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

private extension PricingCatalog {
    // 文本基础价；Live 的媒体分项见 MatchedModelPricing.mediaRate。重定向不改变原始模型名。
    static func geminiRules() -> [ModelPricingRule] {
        let liveStart = Date(timeIntervalSince1970: 1_797_379_200) // 2026-12-16 UTC
        let october = Date(timeIntervalSince1970: 1_791_417_600) // 2026-10-08
        let december = Date(timeIntervalSince1970: 1_796_083_200) // 2026-12-01
        let flashChange = Date(timeIntervalSince1970: 1_798_761_600) // 2027-01-01
        let writeChange = Date(timeIntervalSince1970: 1_799_712_000) // 2027-01-12
        let liteTiers = ["batch": rate(150_000, 1_250_000, 15_000),
                         "flex": rate(150_000, 1_250_000, 20_000),
                         "priority": rate(540_000, 4_500_000, 50_000)]
        var rules = [
            rule("gemini-decision-2", 100_000, 0, nil, effectiveFrom: Date(timeIntervalSince1970: 1_797_292_800)),
            rule("gemini-live-1", 750_000, 4_500_000, 37_500, effectiveFrom: liveStart),
            rule("gemini-live-duplex-1", 1_500_000, 7_500_000, 75_000, effectiveFrom: liveStart),
            rule("gemini-3-5-flash", 1_500_000, 9_000_000, 150_000, effectiveUntil: october),
            rule("gemini-3-5-flash-lite", 300_000, 2_500_000, 30_000, tiers: liteTiers),
            rule("gemini-3-1-pro-preview", 2_000_000, 12_000_000, 200_000,
                 tiers: geminiTiers(rate(2_000_000, 12_000_000, 200_000), keepCacheRate: true),
                 longContextRate: rate(4_000_000, 18_000_000, 400_000),
                 longContextTierRates: geminiTiers(rate(4_000_000, 18_000_000, 400_000), keepCacheRate: true)),
            rule("gemini-3-1-flash-lite", 250_000, 1_500_000, 25_000,
                 tiers: geminiTiers(rate(250_000, 1_500_000, 25_000))),
            rule("gemini-3-flash-preview", 500_000, 3_000_000, 50_000,
                 tiers: geminiTiers(rate(500_000, 3_000_000, 50_000), keepCacheRate: true)),
            rule("gemini-2-5-pro", 1_250_000, 10_000_000, 125_000,
                 longContextRate: rate(2_500_000, 15_000_000, 250_000), effectiveUntil: december),
            rule("gemini-2-5-flash", 300_000, 2_500_000, 30_000, effectiveUntil: december),
            rule("gemini-2-5-flash", 300_000, 2_500_000, 30_000, tiers: liteTiers, effectiveFrom: december),
            rule("gemini-2-5-flash-lite", 100_000, 400_000, 10_000,
                 tiers: geminiTiers(rate(100_000, 400_000, 10_000), keepCacheRate: true)),
            rule("gemini-2-0-flash", 100_000, 400_000, 25_000),
            rule("gemini-2-0-flash-lite", 75_000, 300_000, nil)
        ]
        let flashModels: [(String, Date?)] = [
            ("gemini-3-8-flash", nil), ("gemini-3-6-flash", nil),
            ("gemini-3-7-flash", nil), ("gemini-3-5-flash", october), ("gemini-2-5-pro", december)
        ]
        for (model, start) in flashModels {
            rules.append(rule(model, 750_000, 3_750_000, 75_000,
                              tiers: geminiTiers(rate(750_000, 3_750_000, 75_000)),
                              effectiveFrom: start, effectiveUntil: flashChange))
            rules.append(rule(model, 1_500_000, 7_500_000, 150_000,
                              tiers: geminiTiers(rate(1_500_000, 7_500_000, 150_000)), effectiveFrom: flashChange))
        }

        let models: [(String, Int64, Int64, Int64, Bool)] = [
            ("gemini-4-carbon", 4_000_000, 20_000_000, 200_000, true),
            ("gemini-4-argon", 4_000_000, 20_000_000, 200_000, true),
            ("gemini-4-neon", 3_000_000, 15_000_000, 150_000, false),
            ("gemini-4-hydrogen", 1_500_000, 7_500_000, 75_000, false)
        ]
        for (model, input, output, cached, promotion) in models {
            if promotion {
                rules.append(rule(model, 2_000_000, 10_000_000, 100_000,
                                  tiers: geminiTiers(rate(2_000_000, 10_000_000, 100_000)), effectiveUntil: december))
            }
            rules.append(rule(model, input, output, cached, tiers: geminiTiers(rate(input, output, cached)),
                              effectiveFrom: promotion ? december : nil, effectiveUntil: writeChange))
            let write = input * 5 / 4
            rules.append(rule(model, input, output, cached, cacheWriteInput: write,
                              tiers: geminiTiers(rate(input, output, cached, write)), effectiveFrom: writeChange))
        }
        return rules
    }

    static func geminiTiers(_ base: TokenPriceRate, keepCacheRate: Bool = false) -> [String: TokenPriceRate] {
        let half = base.scaled(by: 1, over: 2)
        let cached = keepCacheRate ? base.cachedInputMicrosPerMillion : half.cachedInputMicrosPerMillion
        // Gemini 4 的新写入费不适用于 Batch。
        return ["batch": rate(half.inputMicrosPerMillion, half.outputMicrosPerMillion, cached),
                "flex": rate(half.inputMicrosPerMillion, half.outputMicrosPerMillion, cached,
                             half.cacheWriteInputMicrosPerMillion),
                "priority": base.scaled(by: 9, over: 5)]
    }
}

extension TokenPriceRate {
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
