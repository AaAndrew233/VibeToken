import Foundation

enum DeepSeekPricing {
    case direct, ark

    static let schedule: [String: Self] = [
        "deepseek-flash": .direct, "deepseek-v4-pro": .direct,
        "alibaba/deepseek-v4.1-flash": .direct, "alibaba/deepseek-v4.1-flash-1214": .direct,
        "alibaba-cn/deepseek-v4.1-flash": .direct, "alibaba-cn/deepseek-v4.1-flash-1214": .direct,
        "deepseek-v4-1-flash-261214": .ark, "deepseek-v4-1-flash-economy-261214": .ark
    ]

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    // 国务院办公厅公布的放假日期（MMdd），从分时计价启用日开始。
    private static let holidays: [Int: [ClosedRange<Int>]] = [
        2026: [925...927, 1001...1007],
        2027: [101...103, 205...213, 403...405, 501...505, 609...609, 915...915, 1001...1007]
    ]

    func multiplier(at date: Date) -> Int64? {
        let parts = Self.utc.dateComponents([.year, .month, .day, .weekday, .hour], from: date)
        guard let hour = parts.hour, let weekday = parts.weekday,
              let month = parts.month, let day = parts.day, let year = parts.year else { return nil }
        guard (2...6).contains(weekday), (1..<4).contains(hour) || (6..<10).contains(hour) else { return 1 }
        // 方舟按北京时间周一至周五计峰值，未列直连线路的节假日例外。
        if self == .ark { return 2 }
        // 未收录的年份不能确定工作日是否为节假日，避免把未知价格算成峰值。
        guard let dates = Self.holidays[year] else { return nil }
        return dates.contains { $0.contains(month * 100 + day) } ? 1 : 2
    }
}

extension PricingCatalog {
    // 只保留能确定报价的线路，不保存日志中的任意供应商名或地址。
    static let routeAliases: [String: String] = {
        let china = "moonshotai-cn/kimi-k3.2-flash"
        var routes = ["moonshotai-cn/k3.2-flash": china, "kimi-code-plan-cn/k3.2-flash": china,
                      "kimi-code-plan-cn/kimi-k3.2-flash": china]
        routes["google-vertex-anthropic/claude-opus-5.6"] = "google-vertex-anthropic/claude-opus-5-6"
        for rule in providerRules { routes[rule.canonicalModel] = rule.canonicalModel }
        return routes
    }()

    static let kimiFlashStart = Date(timeIntervalSince1970: 1_797_811_200) // 2026-12-21 UTC
    static let providerRules: [ModelPricingRule] = {
        let snapshot = Date(timeIntervalSince1970: 1_797_350_400)
        // 百炼不带日期的别名于 12 月 22 日北京时间 10:00 切到 1214，不反推旧版本。
        let cutover = Date(timeIntervalSince1970: 1_797_904_800)
        // Hyper 目录没有上架时间，仅从本次核价日开始估算。
        let hyperStart = Date(timeIntervalSince1970: 1_797_984_000)
        let venice = "venice/deepseek-v4-1-flash-1214-unrestricted"
        let veniceStart = Date(timeIntervalSince1970: 1_797_897_600) // 2026-12-22 UTC
        let veniceEnd = Date(timeIntervalSince1970: 1_798_056_000) // 2026-12-23 20:00 UTC
        return [
            claudeRule("google-vertex-anthropic/claude-opus-5-6", opus56Rate, fast: true, from: claude56Start),
            rule("moonshotai-cn/kimi-k3.2-flash", 2_000_000, 8_000_000, 40_000, cacheWriteInput: 2_000_000,
                 effectiveFrom: kimiFlashStart, currencyCode: "CNY"),
            rule("alibaba-cn/deepseek-v4.1-flash", 1_000_000, 4_000_000, 20_000,
                 effectiveFrom: cutover, currencyCode: "CNY"),
            rule("alibaba-cn/deepseek-v4.1-flash-1214", 1_000_000, 4_000_000, 20_000,
                 effectiveFrom: snapshot, currencyCode: "CNY"),
            rule("alibaba/deepseek-v4.1-flash", 150_000, 600_000, 3_000, effectiveFrom: cutover),
            rule("alibaba/deepseek-v4.1-flash-1214", 150_000, 600_000, 3_000, effectiveFrom: snapshot),
            rule("hyper/glm-5.4", 1_700_000, 5_000_000, 280_000, effectiveFrom: hyperStart),
            rule("hyper/glm-5.4-economy", 1_100_000, 3_600_000, 240_000, effectiveFrom: hyperStart),
            rule("hyper/deepseek-v4.1-flash-1214", 350_000, 1_400_000, 10_000, effectiveFrom: hyperStart),
            rule("hyper/deepseek-v4.1-flash-1214-economy", 200_000, 750_000, 4_000, effectiveFrom: hyperStart),
            rule(venice, 75_000, 300_000, 3_750, effectiveFrom: veniceStart, effectiveUntil: veniceEnd),
            rule(venice, 150_000, 600_000, 7_500, effectiveFrom: veniceEnd)
        ]
    }()

    // 国内线路按发布日北京时间零点估算起点，单位为每百万 Token 的微元。
    static func chinaRouteRules() -> [ModelPricingRule] {
        let start = Date(timeIntervalSince1970: 1_797_350_400) // 2026-12-16 00:00 +08
        let turbo = rate(1_500_000, 7_500_000, 150_000)
        let flash = rate(1_000_000, 4_000_000, 20_000)
        return [
            rule("vanchin/deepseek-v4.1-flash-1214", 2_000_000, 8_000_000, 40_000,
                 effectiveFrom: start, currencyCode: "CNY"),
            rule("doubao-seed-evolving", 3_000_000, 15_000_000, 150_000,
                 effectiveFrom: start, currencyCode: "CNY"),
            rule("doubao-seed-2-2-turbo-261215", 3_000_000, 15_000_000, 150_000,
                 tiers: ["flex": turbo, "batch": turbo], effectiveFrom: start, currencyCode: "CNY"),
            rule("coze-2-2-turbo-261215", 3_000_000, 15_000_000, 150_000,
                 tiers: ["flex": turbo, "batch": turbo], effectiveFrom: start, currencyCode: "CNY"),
            rule("deepseek-v4-1-flash-261214", 1_000_000, 4_000_000, 20_000,
                 tiers: ["flex": flash, "batch": flash], effectiveFrom: start, currencyCode: "CNY"),
            rule("deepseek-v4-1-flash-economy-261214", 800_000, 3_200_000, 16_000,
                 effectiveFrom: start, currencyCode: "CNY")
        ]
    }

    // OpenCode Console 的公开线路，不是上游厂商的通用别名。V4.1 Flash 采用核价日的促销价，未公布截止日。
    static let openCodeRules = [
        rule("opencode/gpt-5.3-codex-spark", 1_750_000, 14_000_000, 175_000),
        rule("opencode/grok-build-0.1", 1_000_000, 2_000_000, 200_000),
        rule("opencode/muse-ember-1.0", 100_000, 500_000, 4_000,
             longContextRate: rate(300_000, 1_500_000, 12_000)),
        rule("opencode/qwen3.8-omni-flash", 113_000, 382_000, 14_000, cacheWriteInput: 113_000),
        rule("opencode/qwen3.8-max", 2_000_000, 6_000_000, 250_000, cacheWriteInput: 2_500_000),
        rule("opencode/qwen3.8-flash", 150_000, 470_000, 16_000, cacheWriteInput: 200_000),
        rule("opencode/qwen3.6-plus", 500_000, 3_000_000, 50_000, cacheWriteInput: 625_000),
        rule("opencode/qwen3.5-plus", 200_000, 1_200_000, 20_000, cacheWriteInput: 250_000),
        rule("opencode/deepseek-v4.1-flash-ultra-fast", 1_200_000, 4_800_000, 24_000),
        rule("opencode/deepseek-v4.1-flash-fast", 600_000, 2_400_000, 12_000),
        rule("opencode/deepseek-v4.1-flash", 120_000, 480_000, 2_400),
        rule("opencode/minimax-m2.7", 300_000, 1_200_000, 60_000),
        rule("opencode/minimax-m2.5", 300_000, 1_200_000, 60_000),
        rule("opencode/kimi-k2.5", 600_000, 3_000_000, 100_000),
        rule("opencode/kimi-k2.6", 950_000, 4_000_000, 160_000),
        rule("opencode/amazon-ergo-1.0", 1_100_000, 3_300_000, 33_000, cacheWriteInput: 1_375_000)
    ]
    static let openCodeModelIDs = Set(openCodeRules.map(\.canonicalModel))

    // 与主表统一：每百万文本 Token 的微美元，顺序为输入、输出、缓存命中、缓存写入。
    static func additionalTextRules() -> [ModelPricingRule] {
        let deepSeekStart = Date(timeIntervalSince1970: 1_786_896_000) // 2026-08-16 16:00 UTC
        // Meta Model API 于 2026-12-16 08:00 PST 移除 Contributor，不会转为 Standard。
        let contributorEnd = Date(timeIntervalSince1970: 1_797_436_800)
        return [
            grokRule("grok-4.7", rate(2_000_000, 6_000_000, 500_000)),
            grokRule("grok-4.6", rate(2_000_000, 6_000_000, 500_000)),
            grokRule("grok-4.5", rate(2_000_000, 6_000_000, 300_000)),
            grokRule("grok-4.3", rate(1_250_000, 2_500_000, 200_000)),
            grokRule("grok-4.20-multi-agent-0309", rate(1_250_000, 2_500_000, 200_000)),
            grokRule("grok-4.20-0309-reasoning", rate(1_250_000, 2_500_000, 200_000)),
            grokRule("grok-4.20-0309-non-reasoning", rate(1_250_000, 2_500_000, 200_000)),
            rule("deepseek-flash", 150_000, 600_000, 3_000, effectiveFrom: deepSeekStart),
            rule("deepseek-v4-pro", 660_000, 1_980_000, 22_000, effectiveFrom: deepSeekStart),
            rule("minimax-m4", 800_000, 3_100_000, 50_000),
            rule("minimax-m4-highspeed", 1_600_000, 6_200_000, 100_000),
            rule("minimax-m3.1-flash", 150_000, 600_000, 15_000),
            rule("minimax-m3", 300_000, 1_200_000, 60_000,
                 tiers: ["priority": rate(450_000, 1_800_000, 90_000)],
                 longContextRate: rate(600_000, 2_400_000, 120_000),
                 longContextTierRates: ["priority": rate(900_000, 3_600_000, 180_000)]),
            rule("kimi-k3.2-flash", 300_000, 1_200_000, 6_000, cacheWriteInput: 300_000,
                 effectiveFrom: kimiFlashStart),
            rule("kimi-k3.1-pro", 2_000_000, 10_000_000, 200_000, cacheWriteInput: 2_000_000,
                 tiers: ["batch": rate(1_200_000, 6_000_000, 120_000, 1_200_000)]),
            rule("kimi-k3.1-pro-highspeed", 4_000_000, 20_000_000, 200_000, cacheWriteInput: 4_000_000),
            rule("kimi-k3", 3_000_000, 15_000_000, 300_000, cacheWriteInput: 3_000_000,
                 tiers: ["batch": rate(1_800_000, 9_000_000, 180_000, 1_800_000)]),
            rule("kimi-k2.7-code", 950_000, 4_000_000, 190_000),
            rule("kimi-k2.7-code-highspeed", 1_900_000, 8_000_000, 380_000),
            rule("kimi-k2.6", 950_000, 4_000_000, 160_000),
            // MiMo 海外美元价，缓存写入限时免费。Qwen 使用国际版（新加坡）。
            rule("mimo-v2.6-pro", 435_000, 870_000, 3_600, cacheWriteInput: 0,
                 tiers: ["batch": rate(217_500, 435_000, 1_800, 0)]),
            rule("mimo-v2.6-flash", 140_000, 280_000, 2_800, cacheWriteInput: 0,
                 tiers: ["batch": rate(70_000, 140_000, 1_400, 0)]),
            rule("mimo-v2.6-pro-ultraspeed", 4_350_000, 8_700_000, 36_000, cacheWriteInput: 0),
            rule("qwen4-max", 1_500_000, 4_500_000, 75_000, cacheWriteInput: 1_875_000),
            rule("glm-5.4", 1_400_000, 4_400_000, 260_000),
            rule("glm-5.3", 1_400_000, 4_400_000, 260_000),
            rule("glm-5.2", 1_400_000, 4_400_000, 260_000),
            rule("glm-5.1", 1_400_000, 4_400_000, 260_000),
            rule("glm-5.3-flash", 150_000, 500_000, 30_000),
            rule("glm-5.3-flashx", 370_000, 1_250_000, 75_000),
            rule("glm-5.3-flashx-legal", 370_000, 1_250_000, 75_000),
            rule("glm-5", 1_000_000, 3_200_000, 200_000),
            rule("glm-4.7", 600_000, 2_200_000, 110_000),
            rule("glm-4.7-flashx", 70_000, 400_000, 10_000),
            rule("glm-4.6", 600_000, 2_200_000, 110_000),
            // Z.ai 视觉模型的缓存写入限时免费，未公布结束日期。
            rule("glm-4.6v", 300_000, 900_000, 50_000, cacheWriteInput: 0),
            rule("glm-4.6v-flashx", 40_000, 400_000, 4_000, cacheWriteInput: 0),
            rule("glm-4.6v-flash", 0, 0, 0, cacheWriteInput: 0),
            rule("glm-4.5v", 600_000, 1_800_000, 110_000, cacheWriteInput: 0),
            rule("glm-4.5", 600_000, 2_200_000, 110_000),
            rule("glm-4.5-x", 2_200_000, 8_900_000, 450_000),
            rule("glm-4.5-air", 200_000, 1_100_000, 30_000),
            rule("glm-4.5-airx", 1_100_000, 4_500_000, 220_000),
            rule("glm-4.7-flash", 0, 0, 0),
            rule("glm-4.5-flash", 0, 0, 0),
            rule("mistral-large-4", 700_000, 2_100_000, 70_000),
            rule("mistral-small-4", 150_000, 600_000, nil),
            ergoRule("global.amazon.ergo-1.0", rate(1_000_000, 3_000_000, 30_000, 1_250_000)),
            ergoRule("us.amazon.ergo-1.0", rate(1_100_000, 3_300_000, 33_000, 1_375_000)),
            rule("muse-spark-1.3", 1_250_000, 4_250_000, 150_000),
            rule("muse-spark-1.2", 1_250_000, 4_250_000, 150_000),
            rule("muse-spark-1.1", 1_250_000, 4_250_000, 150_000),
            rule("muse-spark-1.3-contributor", 100_000, 200_000, 2_000, effectiveUntil: contributorEnd),
            rule("muse-spark-1.2-contributor", 100_000, 200_000, 2_000, effectiveUntil: contributorEnd),
            rule("muse-wonder-1.0", 4_000_000, 20_000_000, 200_000),
            rule("muse-ember-1.1", 70_000, 350_000, 2_000)
        ]
    }

    private static func grokRule(_ model: String, _ base: TokenPriceRate) -> ModelPricingRule {
        func tiers(_ price: TokenPriceRate) -> [String: TokenPriceRate] {
            ["batch": price.scaled(by: 4, over: 5), "priority": price.scaled(by: 2)]
        }
        let long = base.scaled(by: 2)
        return ModelPricingRule(canonicalModel: model, standardRate: base, longContextRate: long,
                                tierRates: tiers(base), longContextTierRates: tiers(long),
                                effectiveFrom: nil, effectiveUntil: nil)
    }

    private static func ergoRule(_ model: String, _ base: TokenPriceRate) -> ModelPricingRule {
        ModelPricingRule(canonicalModel: model, standardRate: base, longContextRate: nil,
                         tierRates: ["batch": base, "flex": base], longContextTierRates: [:],
                         effectiveFrom: nil, effectiveUntil: nil)
    }
}
