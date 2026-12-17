import Foundation

enum PricingContext: String, Equatable, Sendable {
    case short
    case long

    static let longContextThresholdTokens: Int64 = 272_000
    static let haiku55LongContextThresholdTokens: Int64 = 100_000
    static let geminiProLongContextThresholdTokens: Int64 = 200_000
    static let openCodeEmberLongContextThresholdTokens: Int64 = 200_000
    static let grokLongContextMinimumTokens: Int64 = 200_000
    static let miniMaxM3LongContextThresholdTokens: Int64 = 512_000
}

struct TokenPriceRate: Equatable, Sendable {
    let inputMicrosPerMillion: Int64
    let outputMicrosPerMillion: Int64
    let cachedInputMicrosPerMillion: Int64?
    let cacheWriteInputMicrosPerMillion: Int64?
}

struct ModelPricingRule: Equatable, Sendable {
    let canonicalModel: String
    let standardRate: TokenPriceRate
    let longContextRate: TokenPriceRate?
    let tierRates: [String: TokenPriceRate]
    let longContextTierRates: [String: TokenPriceRate]
    let effectiveFrom: Date?
    let effectiveUntil: Date?
    var currencyCode = "USD"
}

struct MatchedModelPricing: Equatable, Sendable {
    let canonicalModel: String
    let tier: String?
    let rate: TokenPriceRate
    let catalogVersion: String
    let currencyCode: String

    // Token 单价仍为每百万 Token 的微货币单位；时长单价为每秒的微货币单位。
    enum MediaRate {
        case live(audio: Int64, cachedAudio: Int64, visual: Int64, cachedVisual: Int64, audioOutput: Int64)
        case duplex(audioSecond: Int64, videoSecond: Int64)
        case ark(audio: Int64, cachedAudio: Int64)
    }

    var mediaRate: MediaRate? {
        switch canonicalModel {
        case "gemini-live-1":
            .live(audio: 3_000_000, cachedAudio: 150_000, visual: 1_000_000,
                  cachedVisual: 50_000, audioOutput: 12_000_000)
        case "gemini-live-duplex-1":
            .duplex(audioSecond: 1_500, videoSecond: 1_750)
        case "doubao-seed-evolving", "doubao-seed-2-2-turbo-261215", "coze-2-2-turbo-261215":
            .ark(audio: tier == nil ? 45_000_000 : 22_500_000, cachedAudio: 2_250_000)
        default: nil
        }
    }
}

struct CostEstimate: Equatable, Sendable {
    let amount: MoneyAmount
    let matchedModel: String
    let tier: String?
    let catalogVersion: String
}

struct CostCoverageEstimate: Equatable, Sendable {
    let amounts: [MoneyAmount]
    let pricedTokens: Int64
    let totalTokens: Int64
    let isComplete: Bool

    var coveragePercentage: Decimal {
        guard totalTokens > 0 else { return 100 }
        return Decimal(pricedTokens) * 100 / Decimal(totalTokens)
    }
}
