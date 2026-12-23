import Foundation
import XCTest
@testable import VibeToken

final class CostEstimatorTests: XCTestCase {
    private let estimator = CostEstimator(catalog: .officialAPI)

    func testKimiFlashSeparatesCurrenciesAndShortAndLongWrites() throws {
        let day = try Date("2026-12-23T00:00:00Z", strategy: .iso8601)
        func row(_ id: String) -> TokenUsageSnapshot {
            snapshot(model: id, cacheWriteTokens: 2_000_000, longCacheWriteTokens: 1_000_000,
                     reasoningTokens: 0, recordedAt: day, pricingContext: .long)
        }
        let usd = row("k3.2-flash")
        let cny = row("moonshotai-cn/kimi-k3.2-flash")
        let total = try XCTUnwrap(estimator.estimateKnown(for: [usd, cny]))
        XCTAssertEqual(total.amounts, [MoneyAmount(micros: 2_406_000, currencyCode: "USD"),
                                       MoneyAmount(micros: 16_040_000, currencyCode: "CNY")])
        XCTAssertTrue(total.isComplete)
        XCTAssertEqual(total.pricedTokens, 10_000_000)
        XCTAssertEqual(estimator.estimate(for: row("kimi-code-plan-cn/k3.2-flash"))?.amount, total.amounts.last)
        XCTAssertEqual(estimator.estimate(for: row("moonshotai/kimi-k3.2-flash"))?.amount, total.amounts.first)
        XCTAssertNil(estimator.estimate(for: row("kimi-k3.2-flash-batch")))
        XCTAssertNil(estimator.estimate(for: row("kimi-k3.2-flash-fast")))
        XCTAssertNil(estimator.catalog.match(model: "k3.2-flash", at: day.addingTimeInterval(-3 * 86400)))
    }

    func testHyperAndVeniceRatesStayOnTheirRoutesAcrossPromotionEnd() throws {
        let end = try Date("2026-12-23T20:00:00Z", strategy: .iso8601)
        let catalog = estimator.catalog
        let venice = "venice/deepseek-v4-1-flash-1214-unrestricted"
        XCTAssertNil(catalog.match(model: venice, at: end.addingTimeInterval(-2 * 86400)))
        XCTAssertEqual(catalog.match(model: venice, at: end.addingTimeInterval(-1))?.rate,
                       PricingCatalog.rate(75_000, 300_000, 3_750))
        XCTAssertEqual(catalog.match(model: venice, at: end)?.rate, PricingCatalog.rate(150_000, 600_000, 7_500))
        XCTAssertNil(catalog.match(model: venice + "-batch", at: end))
        let rates = [
            "glm-5.4-economy": PricingCatalog.rate(1_100_000, 3_600_000, 240_000),
            "glm-5.4": PricingCatalog.rate(1_700_000, 5_000_000, 280_000),
            "deepseek-v4.1-flash-1214-economy": PricingCatalog.rate(200_000, 750_000, 4_000),
            "deepseek-v4.1-flash-1214": PricingCatalog.rate(350_000, 1_400_000, 10_000)
        ]
        for (id, rate) in rates {
            XCTAssertEqual(catalog.match(model: "hyper/" + id, at: end)?.rate, rate)
            XCTAssertNil(catalog.match(model: "hyper/" + id, at: end.addingTimeInterval(-86400)))
            XCTAssertNotEqual(catalog.match(model: id, at: end)?.rate, rate)
        }
        XCTAssertNil(catalog.match(model: "other/glm-5.4-economy", at: end))
    }

    func testClaude56UsesReportedVersionCacheDurationsAndExplicitFastRoute() throws {
        let start = try Date("2026-12-21T00:00:00Z", strategy: .iso8601)
        let catalog = estimator.catalog
        let opus = PricingCatalog.rate(4_000_000, 20_000_000, 200_000, 5_000_000)
        let sonnet = PricingCatalog.rate(2_000_000, 10_000_000, 100_000, 2_500_000)
        for (id, rate) in [("claude-opus-5-6", opus), ("claude-sonnet-5-6", sonnet)] {
            XCTAssertNil(catalog.match(model: id, at: start.addingTimeInterval(-1)))
            XCTAssertEqual(catalog.match(model: id, at: start, context: .long)?.rate, rate)
            XCTAssertEqual(catalog.match(model: "global.anthropic." + id, at: start)?.rate, rate)
            XCTAssertEqual(catalog.match(model: id + "-batch", at: start)?.rate, rate.scaled(by: 1, over: 2))
            XCTAssertNil(catalog.match(model: id + "-fast", at: start))
        }
        let fast = try XCTUnwrap(UsagePricing.model("claude-opus-5-6", from: ["speed": "fast"],
                                                    ["provider": "google-vertex-anthropic"]))
        XCTAssertEqual(catalog.match(model: fast, at: start)?.rate, opus.scaled(by: 2))
        XCTAssertEqual(estimator.estimate(for: snapshot(model: fast, cacheWriteTokens: 2_000_000,
            longCacheWriteTokens: 1_000_000, reasoningTokens: 0, recordedAt: start))?.amount.micros, 74_400_000)
        XCTAssertEqual(catalog.match(model: "claude-opus-5.6", at: start)?.rate, opus)
        XCTAssertEqual(catalog.match(model: "claude-sonnet-5.6", at: start)?.rate, sonnet)
        XCTAssertNil(catalog.match(model: "opus", at: start))
    }

    func testKimiCodeAndGLMVKeepNamedVariantsSeparate() throws {
        let day = try Date("2026-12-23T00:00:00Z", strategy: .iso8601)
        let prices = [
            "kimi-k2.6": PricingCatalog.rate(950_000, 4_000_000, 160_000),
            "kimi-k2.7-code": PricingCatalog.rate(950_000, 4_000_000, 190_000),
            "kimi-k2.7-code-highspeed": PricingCatalog.rate(1_900_000, 8_000_000, 380_000),
            "glm-4.6v": PricingCatalog.rate(300_000, 900_000, 50_000, 0),
            "glm-4.6v-flashx": PricingCatalog.rate(40_000, 400_000, 4_000, 0),
            "glm-4.6v-flash": PricingCatalog.rate(0, 0, 0, 0),
            "glm-4.5v": PricingCatalog.rate(600_000, 1_800_000, 110_000, 0)
        ]
        for (id, rate) in prices {
            XCTAssertEqual(estimator.catalog.match(model: id, at: day)?.rate, rate, id)
            XCTAssertNil(estimator.catalog.match(model: id + "-priority", at: day))
        }
    }

    func testDecision2ChargesOnlyReportedInput() throws {
        let start = try Date("2026-12-15T00:00:00Z", strategy: .iso8601)
        let request = snapshot(model: "google/gemini-decision-2", cachedInputTokens: 0, cacheWriteTokens: 0,
                               outputTokens: 0, reasoningTokens: 0, recordedAt: start)
        XCTAssertEqual(estimator.estimate(for: request)?.amount.micros, 100_000)
        XCTAssertNil(estimator.catalog.match(model: "gemini-decision-2", at: start.addingTimeInterval(-1)))
        XCTAssertNil(estimator.catalog.match(model: "gemini-decision-2-batch", at: start))
        XCTAssertNil(estimator.estimate(for: snapshot(model: "gemini-decision-2", recordedAt: start)))
    }

    func testOpenCodeRoutesKeepTheirCatalogAndContextBoundaries() throws {
        let date = Date(timeIntervalSince1970: 1_797_379_200)
        let prices: [(String, Int64, Int64, Int64, Int64?)] = [
            ("deepseek-v4.1-flash", 120_000, 480_000, 2_400, nil),
            ("deepseek-v4.1-flash-fast", 600_000, 2_400_000, 12_000, nil),
            ("deepseek-v4.1-flash-ultra-fast", 1_200_000, 4_800_000, 24_000, nil),
            ("gpt-5.3-codex-spark", 1_750_000, 14_000_000, 175_000, nil),
            ("qwen3.8-flash", 150_000, 470_000, 16_000, 200_000),
            ("amazon-ergo-1.0", 1_100_000, 3_300_000, 33_000, 1_375_000),
            ("muse-ember-1.0", 100_000, 500_000, 4_000, nil)
        ]
        for (id, input, output, cached, write) in prices {
            let match = try XCTUnwrap(PricingCatalog.officialAPI.match(model: "opencode/" + id, at: date), id)
            XCTAssertEqual(match.rate, PricingCatalog.rate(input, output, cached, write), id)
            XCTAssertNil(match.tier)
            XCTAssertNil(PricingCatalog.officialAPI.match(model: "other/" + id, at: date), id)
        }
        XCTAssertEqual(PricingCatalog.officialAPI.match(model: "opencode/muse-ember-1.0", at: date, context: .long)?.rate,
                       PricingCatalog.rate(300_000, 1_500_000, 12_000))
        XCTAssertNil(PricingCatalog.officialAPI.match(model: "opencode/qwen3.8-flash-priority", at: date))
    }

    func testStandaloneServiceTiersUseReportedRatesWithoutInventingPrices() throws {
        let cases: [(String, [String: Any], String, Int64?)] = [
            ("claude-opus-5-5", ["speed": "fast", "service_tier": "standard"], "claude-opus-5-5-fast", 8_000_000),
            ("claude-opus-5-5-fast", ["speed": "standard"], "claude-opus-5-5", 4_000_000),
            ("claude-opus-5-5", ["service_tier": "priority"], "claude-opus-5-5-priority", nil),
            ("claude-opus-5-5", ["speed": "standard", "service_tier": "batch"], "claude-opus-5-5-batch", 2_000_000),
            ("gpt-6.3-astra", ["service_tier": "flex"], "gpt-6.3-astra-flex", nil),
            ("gpt-6.3-astra", ["service_tier": "auto"], "gpt-6.3-astra", 8_000_000),
            ("gpt-6.3-astra-fast", ["service_tier": "fast"], "gpt-6.3-astra-fast", 16_000_000),
            ("gpt-6.3-astra", ["service_tier": "unknown-plan"], "gpt-6.3-astra-unpriced", nil),
            ("grok-4.7", ["serviceTier": "priority"], "grok-4.7-priority", 4_000_000),
            ("grok-4.7", ["speed": "fast"], "grok-4.7", 2_000_000),
            ("minimax-m3", ["service_tier": "PRIORITY"], "minimax-m3-priority", 450_000),
            ("kimi-k3", ["service_tier": "batch"], "kimi-k3-batch", 1_800_000),
            ("auto", ["service_tier": "priority"], "auto-priority", nil)
        ]
        let date = Date(timeIntervalSince1970: 1_797_379_200)
        for (raw, usage, expected, input) in cases {
            let model = try XCTUnwrap(UsagePricing.model(raw, from: usage))
            XCTAssertEqual(model, expected)
            XCTAssertEqual(PricingCatalog.officialAPI.match(model: model, at: date)?.rate.inputMicrosPerMillion, input, model)
        }
    }

    func testBackgroundWindowsOnlyDiscountEligibleStandardRequests() throws {
        let date = Date(timeIntervalSince1970: 1_797_379_200)
        for (window, factor) in [("2h", Int64(7)), ("8h", Int64(6))] {
            let request: [String: Any] = ["background": true, "background_options": ["completion_window": window]]
            for raw in ["gpt-6.3-astra", "gpt-6.2-astra", "gpt-6.2-sol", "gpt-6.1-terra", "gpt-6-luna"] {
                let model = try XCTUnwrap(UsagePricing.model(raw, from: ["service_tier": "default"], request))
                for context in [PricingContext.short, .long] {
                    let base = try XCTUnwrap(PricingCatalog.officialAPI.match(model: raw, at: date, context: context))
                    let match = try XCTUnwrap(PricingCatalog.officialAPI.match(model: model, at: date, context: context))
                    XCTAssertEqual(match.rate, base.rate.scaled(by: factor, over: 10), model)
                }
            }
            for (raw, tier) in [("gpt-6.1-sol", "standard"), ("gpt-6.3-astra", "auto"), ("gpt-6.2-sol", "fast")] {
                let model = try XCTUnwrap(UsagePricing.model(raw, from: ["service_tier": tier], request))
                XCTAssertNil(PricingCatalog.officialAPI.match(model: model, at: date), model)
            }
        }
    }

    func testAntigravityEffortAndDisplayNamesKeepModelAndPriceTierSeparate() throws {
        let asOf = Date(timeIntervalSince1970: 1_797_379_200)
        let cases = [
            ("Gemini 4 Neon", ["Low", "Medium", "High", "XHigh"], 3_000_000),
            ("Gemini 4 Carbon", ["Low", "Medium", "High"], 4_000_000),
            ("Gemini 4 Hydrogen", ["Low", "Medium", "High", "XHigh"], 1_500_000),
            ("Gemini 4 Argon", ["Medium", "High"], 4_000_000),
            ("Gemini 3.8 Flash", ["Medium", "High"], 750_000),
            ("Gemini 3.7 Flash", ["Medium", "High"], 750_000),
            ("Gemini 3.6 Flash", ["Medium", "High"], 750_000)
        ]
        for (display, levels, input) in cases {
            let slug = display.lowercased().replacingOccurrences(of: " ", with: "-")
            for level in levels {
                for model in ["google/\(slug)-\(level)", "\(display) (\(level))"] {
                    let match = try XCTUnwrap(PricingCatalog.officialAPI.match(model: model, at: asOf), model)
                    XCTAssertEqual(match.rate.inputMicrosPerMillion, Int64(input), model)
                    XCTAssertNil(match.tier)
                }
            }
        }
        XCTAssertEqual(PricingCatalog.officialAPI.match(model: "gemini-4-carbon-high-priority", at: asOf)?
            .rate.inputMicrosPerMillion, 7_200_000)
        for model in ["gemini-4-carbon-xhigh", "gemini-4-argon-low", "gemini-4-carbon-high-fast",
                      "gemini-pro-orchestrator", "gemini-3.1-pro-high", "private-high", "auto"] {
            XCTAssertNil(PricingCatalog.officialAPI.match(model: model, at: asOf), model)
        }
    }

    func testDatedModelNamesUseOnlyKnownSnapshots() {
        for (snapshot, model) in [("gpt-5.4-mini-2026-03-17", "gpt-5.4-mini"),
                                  ("gpt-5.4-nano-2026-03-17", "gpt-5.4-nano"),
                                  ("claude-3-5-haiku-20241022", "claude-haiku-3-5")] {
            XCTAssertEqual(PricingCatalog.officialAPI.match(model: snapshot, at: Date())?.canonicalModel, model)
        }
        XCTAssertNil(PricingCatalog.officialAPI.match(model: "gpt-5.4-mini-2099-01-01", at: Date()))
    }

    func testGPT63AstraTokensReceivePricingCoverage() throws {
        let rows = [snapshot(model: "gpt-6.3-astra"), snapshot(model: "gpt-6.3-astra", pricingContext: .long)]
        let result = try XCTUnwrap(estimator.estimateKnown(for: rows))

        XCTAssertEqual(result.amounts.first?.micros, 98_400_000 + 156_800_000)
        XCTAssertEqual(result.pricedTokens, 10_000_000)
        XCTAssertEqual(result.coveragePercentage, 100)
        XCTAssertTrue(result.isComplete)
        XCTAssertEqual(estimator.estimate(for: rows), result.amounts.first)
        XCTAssertEqual(estimator.estimate(for: rows[0])?.matchedModel, "gpt-6.3-astra")
    }

    func testGPT62AstraTokensReceivePricingCoverage() throws {
        let result = try XCTUnwrap(estimator.estimateKnown(for: [
            snapshot(model: "gpt-6.2-astra")
        ]))

        XCTAssertEqual(result.amounts.first?.micros, 98_400_000)
        XCTAssertEqual(result.pricedTokens, 5_000_000)
        XCTAssertEqual(result.coveragePercentage, 100)
        XCTAssertTrue(result.isComplete)
    }

    func testUsesDocumentedFormulaForStandardCodexPricing() throws {
        let estimate = try XCTUnwrap(estimator.estimate(for: snapshot(
            model: "gpt-5.6-sol", recordedAt: Date(timeIntervalSince1970: 1_795_996_800)
        )))

        XCTAssertEqual(estimate.amount, MoneyAmount(micros: 71_750_000, currencyCode: "USD"))
        XCTAssertEqual(estimate.matchedModel, "gpt-5.6-sol")
        XCTAssertNil(estimate.tier)
    }

    func testGPT6SeriesMatchOfficialContextAndTierPrices() throws {
        let cases: [(String, PricingContext, TokenPriceRate)] = [
            ("gpt-6.3-astra", .short, priceRate(8, 0.4, 10, 40)),
            ("gpt-6.3-astra", .long, priceRate(16, 0.8, 20, 60)),
            ("gpt-6.3-astra-batch", .short, priceRate(4, 0.2, 5, 20)),
            ("gpt-6.3-astra-batch", .long, priceRate(8, 0.4, 10, 30)),
            ("gpt-6.3-astra-fast", .short, priceRate(16, 0.8, 20, 80)),
            ("gpt-6.3-astra-fast", .long, priceRate(32, 1.6, 40, 120)),
            ("gpt-6.3-astra-priority", .long, priceRate(32, 1.6, 40, 120)),
            ("gpt-6.2-astra", .short, priceRate(8, 0.4, 10, 40)),
            ("gpt-6.2-astra", .long, priceRate(16, 0.8, 20, 60)),
            ("gpt-6.2-astra-batch", .long, priceRate(8, 0.4, 10, 30)),
            ("gpt-6.2-astra-fast", .short, priceRate(16, 0.8, 20, 80)),
            ("gpt-6.2-astra-priority", .long, priceRate(32, 1.6, 40, 120)),
            ("gpt-6.2-sol", .short, priceRate(2, 0.1, 2.5, 10)),
            ("gpt-6.2-sol", .long, priceRate(4, 0.2, 5, 15)),
            ("gpt-6.2-sol-batch", .short, priceRate(1, 0.05, 1.25, 5)),
            ("gpt-6.2-sol-fast", .long, priceRate(8, 0.4, 10, 30)),
            ("gpt-6.1-sol", .short, priceRate(2, 0.1, 2.5, 10)),
            ("gpt-6.1-sol", .long, priceRate(4, 0.2, 5, 15)),
            ("gpt-6.1-sol-flex", .long, priceRate(2, 0.1, 2.5, 7.5)),
            ("gpt-6.1-sol-batch", .short, priceRate(1, 0.05, 1.25, 5)),
            ("gpt-6.1-sol-fast", .long, priceRate(8, 0.4, 10, 30)),
            ("gpt-6.1-sol-ultrafast", .short, priceRate(12, 0.6, 15, 60)),
            ("gpt-6.1-sol-ultrafast", .long, priceRate(24, 1.2, 30, 90)),
            ("gpt-6.1-terra", .short, priceRate(1, 0.05, 1.25, 5)),
            ("gpt-6.1-terra", .long, priceRate(2, 0.1, 2.5, 7.5)),
            ("gpt-6.1-terra-flex", .short, priceRate(0.5, 0.025, 0.625, 2.5)),
            ("gpt-6.1-terra-batch", .long, priceRate(1, 0.05, 1.25, 3.75)),
            ("gpt-6.1-terra-priority", .long, priceRate(4, 0.2, 5, 15)),
            ("gpt-6-astra-ultrafast", .long, priceRate(120, 12, 150, 450))
        ]
        for (model, context, expected) in cases {
            let match = try XCTUnwrap(PricingCatalog.officialAPI.match(
                model: " OpenAI/\(model.uppercased()) ",
                at: Date(timeIntervalSince1970: 1_797_206_400),
                context: context
            ))
            XCTAssertEqual(match.rate, expected, "\(model) \(context)")
        }
    }

    func testGPT62UltrafastPromotionEndsAtPacificMidnight() throws {
        let boundary = Date(timeIntervalSince1970: 1_803_888_000)
        let cases: [(String, PricingContext, TokenPriceRate, TokenPriceRate)] = [
            ("gpt-6.2-astra-ultrafast", .short,
             priceRate(24, 1.2, 30, 120), priceRate(48, 2.4, 60, 240)),
            ("gpt-6.2-astra-ultrafast", .long,
             priceRate(48, 2.4, 60, 180), priceRate(96, 4.8, 120, 360)),
            ("gpt-6.2-sol-ultrafast", .short,
             priceRate(6, 0.3, 7.5, 30), priceRate(12, 0.6, 15, 60)),
            ("gpt-6.2-sol-ultrafast", .long,
             priceRate(12, 0.6, 15, 45), priceRate(24, 1.2, 30, 90))
        ]
        for (model, context, promotional, regular) in cases {
            let before = try XCTUnwrap(PricingCatalog.officialAPI.match(
                model: model, at: boundary.addingTimeInterval(-1), context: context
            ))
            let after = try XCTUnwrap(PricingCatalog.officialAPI.match(
                model: model, at: boundary, context: context
            ))
            XCTAssertEqual(before.rate, promotional, model)
            XCTAssertEqual(after.rate, regular, model)
            XCTAssertEqual(after.tier, "ultrafast")
        }
        for model in ["gpt-6.2-astra", "gpt-6.2-sol-fast", "gpt-6.2-astra-batch"] {
            XCTAssertEqual(
                PricingCatalog.officialAPI.match(model: model, at: boundary.addingTimeInterval(-1))?.rate,
                PricingCatalog.officialAPI.match(model: model, at: boundary)?.rate
            )
        }
    }

    func testUnsupportedExplicitTiersDoNotFallBackToStandard() {
        for model in ["gpt-5.4-fast", "gpt-5.5-priority", "gpt-5.5-pro-flex"] {
            XCTAssertNil(estimator.estimate(for: snapshot(model: model, pricingContext: .long)), model)
        }
        for model in ["gpt-6.3-astra-flex", "gpt-6.3-astra-ultrafast",
                      "gpt-6.2-astra-flex", "gpt-6.2-sol-flex", "gpt-6.1-terra-ultrafast",
                      "unknown-private-model-ultrafast"] {
            XCTAssertNil(estimator.estimate(for: snapshot(model: model)), model)
        }
    }

    func testNewModelsRestoreCoverageWithoutChangingTokenCounts() throws {
        let rows = [snapshot(model: "gpt-6.2-astra"), snapshot(model: "gpt-6.2-sol"),
                    snapshot(model: "gpt-6.1-sol"), snapshot(model: "gpt-6.1-terra")]
        let total = try XCTUnwrap(estimator.estimateKnown(for: rows))
        XCTAssertEqual(total.totalTokens, 20_000_000)
        XCTAssertEqual(total.pricedTokens, total.totalTokens)
        XCTAssertTrue(total.isComplete)
        let mixed = try XCTUnwrap(estimator.estimateKnown(for: rows + [snapshot(model: "unknown-private-model")]))
        XCTAssertEqual(mixed.totalTokens, 25_000_000)
        XCTAssertEqual(mixed.pricedTokens, 20_000_000)
        XCTAssertFalse(mixed.isComplete)
    }

    func testUsesTierPricingWhenModelCarriesFlexSuffix() throws {
        let estimate = try XCTUnwrap(estimator.estimate(for: snapshot(model: "gpt-5.6-sol-flex")))

        XCTAssertEqual(estimate.amount, MoneyAmount(micros: 35_875_000, currencyCode: "USD"))
        XCTAssertEqual(estimate.tier, "flex")
    }

    func testUsesPublicAliasForDefaultGpt56Model() throws {
        let estimate = try XCTUnwrap(estimator.estimate(for: snapshot(
            model: "openai/gpt-5.6", recordedAt: Date(timeIntervalSince1970: 1_795_996_799)
        )))

        XCTAssertEqual(estimate.matchedModel, "gpt-5.6-sol")
        XCTAssertEqual(estimate.amount.micros, 49_400_000)
    }

    func testPricesGPT6AstraShortAndLongContextWithDistinctCacheWrites() throws {
        let short = try XCTUnwrap(estimator.estimate(for: snapshot(model: "gpt-6-astra")))
        let long = try XCTUnwrap(estimator.estimate(for: snapshot(
            model: "openai/gpt-6",
            pricingContext: .long
        )))

        XCTAssertEqual(short.matchedModel, "gpt-6-astra")
        XCTAssertEqual(short.amount.micros, 123_500_000)
        XCTAssertEqual(long.matchedModel, "gpt-6-astra")
        XCTAssertEqual(long.amount.micros, 197_000_000)
    }

    func testPricesGPT6SolAndLunaAcrossContextBands() throws {
        let solShort = try XCTUnwrap(estimator.estimate(for: snapshot(model: "gpt-6-sol")))
        let solLong = try XCTUnwrap(estimator.estimate(for: snapshot(
            model: "gpt-6-sol",
            pricingContext: .long
        )))
        let lunaShort = try XCTUnwrap(estimator.estimate(for: snapshot(model: "gpt-6-luna")))
        let lunaLong = try XCTUnwrap(estimator.estimate(for: snapshot(
            model: "gpt-6-luna",
            pricingContext: .long
        )))

        XCTAssertEqual(solShort.amount.micros, 24_700_000)
        XCTAssertEqual(solLong.amount.micros, 39_400_000)
        XCTAssertEqual(lunaShort.amount.micros, 1_235_000)
        XCTAssertEqual(lunaLong.amount.micros, 1_970_000)
    }

    func testGPT5FamilyUsesPublishedContextAndTierPrices() throws {
        let cases: [(String, PricingContext, Int64, Int64)] = [
            ("gpt-5.5-pro", .short, 30_000_000, 180_000_000),
            ("gpt-5.4-pro", .short, 30_000_000, 180_000_000),
            ("gpt-5.2-pro", .short, 21_000_000, 168_000_000),
            ("gpt-5-pro", .short, 15_000_000, 120_000_000),
            ("gpt-5.4", .long, 5_000_000, 22_500_000),
            ("gpt-5.5-2026-04-23", .long, 10_000_000, 45_000_000),
            ("gpt-5.5-pro", .long, 60_000_000, 270_000_000),
            ("gpt-5.4-pro-batch", .long, 30_000_000, 135_000_000),
            ("gpt-5.3-codex-fast", .short, 3_500_000, 28_000_000),
            ("gpt-5.5-batch", .long, 5_000_000, 22_500_000),
            ("gpt-5.4-mini-flex", .short, 375_000, 2_250_000)
        ]

        for (model, context, input, output) in cases {
            let match = try XCTUnwrap(PricingCatalog.officialAPI.match(
                model: model,
                at: Date(timeIntervalSince1970: 1_790_208_000), context: context
            ), model)
            XCTAssertEqual(match.rate.inputMicrosPerMillion, input, model)
            XCTAssertEqual(match.rate.outputMicrosPerMillion, output, model)
        }
    }

    func testPricesGPT6AstraProcessingTiersForBothContextBands() throws {
        let flexShort = try XCTUnwrap(estimator.estimate(for: snapshot(model: "gpt-6-astra-flex")))
        let flexLong = try XCTUnwrap(estimator.estimate(for: snapshot(
            model: "gpt-6-astra-flex",
            pricingContext: .long
        )))
        let batch = try XCTUnwrap(estimator.estimate(for: snapshot(model: "gpt-6-astra-batch")))
        let fastShort = try XCTUnwrap(estimator.estimate(for: snapshot(model: "gpt-6-astra-fast")))
        let priorityLong = try XCTUnwrap(estimator.estimate(for: snapshot(
            model: "gpt-6-astra-priority",
            pricingContext: .long
        )))

        XCTAssertEqual(flexShort.amount.micros, 61_750_000)
        XCTAssertEqual(flexLong.amount.micros, 98_500_000)
        XCTAssertEqual(batch.amount.micros, 61_750_000)
        XCTAssertEqual(fastShort.amount.micros, 247_000_000)
        XCTAssertEqual(priorityLong.amount.micros, 394_000_000)
        XCTAssertEqual(fastShort.tier, "fast")
        XCTAssertEqual(priorityLong.tier, "priority")
    }

    func testGPT6AstraCacheWriteUsesOfficialWriteRate() throws {
        let estimate = try XCTUnwrap(estimator.estimate(for: snapshot(
            model: "gpt-6-astra",
            inputTokens: 0,
            cachedInputTokens: 0,
            cacheWriteTokens: 1_000_000,
            outputTokens: 0,
            reasoningTokens: 0
        )))

        XCTAssertEqual(estimate.amount.micros, 12_500_000)
        let mixed = snapshot(model: "claude-sonnet-4-5", inputTokens: 10, cachedInputTokens: 30,
                             cacheWriteTokens: 25, longCacheWriteTokens: 10, outputTokens: 40, reasoningTokens: 0)
        let coverage = try XCTUnwrap(estimator.estimateKnown(for: [mixed]))
        XCTAssertEqual(coverage.amounts.first?.micros, 755)
        XCTAssertEqual(coverage.totalTokens, 105)
    }

    func testGPT6AstraCatalogMatchesEveryOfficialPriceColumn() throws {
        let catalog = PricingCatalog.officialAPI
        let date = Date(timeIntervalSince1970: 1_788_566_400)
        let cases: [(String, PricingContext, TokenPriceRate)] = [
            ("gpt-6-astra", .short, priceRate(10, 1, 12.5, 50)),
            ("gpt-6-astra", .long, priceRate(20, 2, 25, 75)),
            ("gpt-6-astra-flex", .short, priceRate(5, 0.5, 6.25, 25)),
            ("gpt-6-astra-flex", .long, priceRate(10, 1, 12.5, 37.5)),
            ("gpt-6-astra-batch", .long, priceRate(10, 1, 12.5, 37.5)),
            ("gpt-6-astra-fast", .short, priceRate(20, 2, 25, 100)),
            ("gpt-6-astra-priority", .long, priceRate(40, 4, 50, 150))
        ]

        for (model, context, expectedRate) in cases {
            let match = try XCTUnwrap(catalog.match(model: model, at: date, context: context))
            XCTAssertEqual(match.rate, expectedRate, "\(model) \(context)")
        }
    }

    func testGPT56FlagshipModelsUseOfficialContextRates() throws {
        let cases: [(String, PricingContext, Int64)] = [
            ("gpt-5.6-terra", .short, 28_700_000),
            ("gpt-5.6-terra", .long, 45_400_000),
            ("gpt-5.6-luna", .short, 2_870_000),
            ("gpt-5.6-luna", .long, 4_540_000)
        ]

        for (model, context, expectedMicros) in cases {
            let estimate = try XCTUnwrap(estimator.estimate(for: snapshot(
                model: model,
                pricingContext: context
            )))
            XCTAssertEqual(estimate.amount.micros, expectedMicros, model)
        }
    }

    func testLegacyModelCacheWriteFallsBackToInputRate() throws {
        let estimate = try XCTUnwrap(estimator.estimate(for: snapshot(
            model: "gpt-5.2",
            inputTokens: 0,
            cachedInputTokens: 0,
            cacheWriteTokens: 1_000_000,
            outputTokens: 0,
            reasoningTokens: 0
        )))

        XCTAssertEqual(estimate.amount.micros, 1_750_000)
    }

    func testClaude55AndFableMythosPricesIncludeCacheAndSupportedTiers() throws {
        let cases: [(String, PricingContext, TokenPriceRate)] = [
            ("claude-opus-5-5", .short, priceRate(4, 0.2, 5, 20)),
            ("antigravity/claude-opus-5-5-high", .short, priceRate(4, 0.2, 5, 20)),
            ("antigravity/claude-sonnet-5-5-max", .short, priceRate(2, 0.1, 2.5, 10)),
            ("claude-opus-5-fast", .short, priceRate(10, 1, 12.5, 50)),
            ("anthropic/claude-opus-5.5-fast", .long, priceRate(8, 0.4, 10, 40)),
            ("claude-sonnet-5-5", .long, priceRate(2, 0.1, 2.5, 10)),
            ("claude-sonnet-5.5-batch", .short, priceRate(1, 0.05, 1.25, 5)),
            ("claude-haiku-5-5", .short, priceRate(0.1, 0.01, 0.125, 0.5)),
            ("claude-haiku-5.5", .long, priceRate(0.5, 0.05, 0.625, 2.5)),
            ("claude-haiku-5-5-batch", .short, priceRate(0.05, 0.005, 0.0625, 0.25)),
            ("anthropic/claude-haiku-5.5-batch", .long, priceRate(0.25, 0.025, 0.3125, 1.25)),
            ("claude-fable-5-2", .short, priceRate(8, 0.2, 10, 40)),
            ("claude-mythos-5.2-fast", .long, priceRate(16, 0.4, 20, 80)),
            ("claude-fable-5.1-batch", .short, priceRate(5, 0.125, 6.25, 25)),
            ("claude-mythos-5-1", .short, priceRate(10, 0.25, 12.5, 50))
        ]
        for (model, context, expected) in cases {
            let match = try XCTUnwrap(PricingCatalog.officialAPI.match(
                model: model, at: Date(timeIntervalSince1970: 1_797_206_400), context: context
            ), model)
            XCTAssertEqual(match.rate, expected, model)
        }
    }

    func testHaikuBatchPreservesPerRequestBandsWhenShortRequestsSumToOver100K() throws {
        let model = "anthropic/claude-haiku-5.5-batch"
        let short = snapshot(model: model, inputTokens: 160_000, cachedInputTokens: 20_000,
                             cacheWriteTokens: 20_000, outputTokens: 200, reasoningTokens: 0, pricingContext: .short)
        let long = snapshot(model: model, inputTokens: 80_000, cachedInputTokens: 10_000,
                            cacheWriteTokens: 10_001, outputTokens: 100, reasoningTokens: 0, pricingContext: .long)
        XCTAssertEqual(estimator.estimate(for: short)?.amount.micros, 9_400)
        XCTAssertEqual(estimator.estimate(for: long)?.amount.micros, 23_500)
        XCTAssertEqual(estimator.estimate(for: [short, long])?.micros, 32_900)
    }

    func testGemini4TextRatesKeepDistinctModelIDsAndPriorityPricing() throws {
        let models: [(String, Double, Double, Double)] = [
            ("gemini-4-argon", 4, 20, 0.20), ("gemini-4-carbon", 4, 20, 0.20),
            ("gemini-4-neon", 3, 15, 0.15), ("gemini-4-hydrogen", 1.5, 7.5, 0.075)
        ]
        for (model, input, output, cached) in models {
            for (suffix, factor) in [("", 1.0), ("-batch", 0.5), ("-flex", 0.5), ("-priority", 1.8)] {
                let id = "google/\(model)\(suffix)"
                let match = try XCTUnwrap(PricingCatalog.officialAPI.match(
                    model: id, at: Date(timeIntervalSince1970: 1_797_206_400)
                ), id)
                XCTAssertEqual(match.canonicalModel, model)
                XCTAssertEqual(match.rate.inputMicrosPerMillion, Int64((input * factor * 1e6).rounded()), id)
                XCTAssertEqual(match.rate.outputMicrosPerMillion, Int64((output * factor * 1e6).rounded()), id)
                XCTAssertEqual(match.rate.cachedInputMicrosPerMillion, Int64((cached * factor * 1e6).rounded()), id)
                XCTAssertNil(match.rate.cacheWriteInputMicrosPerMillion, id)
                let newRate = try XCTUnwrap(PricingCatalog.officialAPI.match(
                    model: id, at: Date(timeIntervalSince1970: 1_799_712_000)
                ), id).rate
                let write = Int64((input * factor * 1_250_000).rounded())
                XCTAssertEqual(newRate.cacheWriteInputMicrosPerMillion, suffix == "-batch" ? nil : write, id)
            }
        }
    }

    func testArgonKeepsItsLoggedIdentityAcrossCarbonRedirect() throws {
        for date in [Date(timeIntervalSince1970: 1_797_206_400), Date(timeIntervalSince1970: 1_797_379_200)] {
            let argon = try XCTUnwrap(PricingCatalog.officialAPI.match(model: "gemini-4-argon", at: date))
            let carbon = try XCTUnwrap(PricingCatalog.officialAPI.match(model: "gemini-4-carbon", at: date))
            XCTAssertEqual(argon.canonicalModel, "gemini-4-argon")
            XCTAssertEqual(carbon.canonicalModel, "gemini-4-carbon")
            XCTAssertEqual(argon.rate, carbon.rate)
        }
    }

    func testNewProviderPricesRestoreCoverageWithoutGuessingUnknownTiers() throws {
        let rows = [snapshot(model: "anthropic/claude-opus-5.5"),
                    snapshot(model: "models/gemini-4-carbon", recordedAt: Date(timeIntervalSince1970: 1_796_083_200))]
        let result = try XCTUnwrap(estimator.estimateKnown(for: rows))
        XCTAssertEqual(result.amounts.first?.micros, 49_200_000 + 48_200_000)
        XCTAssertEqual(result.pricedTokens, 10_000_000)
        XCTAssertTrue(result.isComplete)
        for id in ["claude-opus-5-5-priority", "claude-haiku-5-5-fast", "claude-fable-5-1-fast",
                   "claude-sonnet-5-5-flex", "gemini-4-neon-fast", "gemini-4-carbon-ultrafast", "gemini-4-unknown",
                   "grok-4.7-fast", "kimi-k3.1-pro-highspeed-batch", "mimo-v2.6-pro-ultraspeed-batch", "auto"] {
            XCTAssertNil(estimator.estimate(for: snapshot(model: id)), id)
        }
        let prices: [(String, Int64, Int64, Int64)] = [
            ("xai/grok-4.7", 2_000_000, 6_000_000, 500_000),
            ("deepseek-flash", 150_000, 600_000, 3_000),
            ("deepseek-v4-pro-0813", 660_000, 1_980_000, 22_000),
            ("MiniMax-M4", 800_000, 3_100_000, 50_000),
            ("moonshotai/kimi-k3.1-pro", 2_000_000, 10_000_000, 200_000),
            ("mimo-v2.6-pro", 435_000, 870_000, 3_600),
            ("z-ai/glm-5.4", 1_400_000, 4_400_000, 260_000),
            ("glm-5.3-flashx-legal", 370_000, 1_250_000, 75_000),
            ("glm-4.7-flashx", 70_000, 400_000, 10_000),
            ("glm-4.5-x", 2_200_000, 8_900_000, 450_000),
            ("glm-4.5-air", 200_000, 1_100_000, 30_000),
            ("glm-4.5-airx", 1_100_000, 4_500_000, 220_000),
            ("qwen4-max", 1_500_000, 4_500_000, 75_000),
            ("mistral-large-4-0", 700_000, 2_100_000, 70_000),
            ("global.amazon.ergo-1.0", 1_000_000, 3_000_000, 30_000),
            ("muse-spark-1.3", 1_250_000, 4_250_000, 150_000)
        ]
        let date = Date(timeIntervalSince1970: 1_797_292_800)
        for (model, input, output, cached) in prices {
            let rate = try XCTUnwrap(PricingCatalog.officialAPI.match(model: model, at: date), model).rate
            XCTAssertEqual(rate.inputMicrosPerMillion, input, model)
            XCTAssertEqual(rate.outputMicrosPerMillion, output, model)
            XCTAssertEqual(rate.cachedInputMicrosPerMillion, cached, model)
        }
        for (time, price): (TimeInterval, Int64) in [
            (0, 150_000), (3_600, 300_000), (14_400, 150_000), (21_600, 300_000), (36_000, 150_000),
            (349_200, 150_000), (1_472_400, 150_000)
        ] {
            let match = PricingCatalog.officialAPI.match(model: "deepseek-v4-flash", at: date.addingTimeInterval(time))
            XCTAssertEqual(match?.rate.inputMicrosPerMillion, price, "UTC offset \(time)")
        }
    }

    func testPricesClaudeModelFromClaudeCodeIdentifier() throws {
        let estimate = try XCTUnwrap(estimator.estimate(for: snapshot(model: "claude-sonnet-4-5")))

        XCTAssertEqual(estimate.matchedModel, "claude-sonnet-4-5")
        XCTAssertEqual(estimate.amount.micros, 37_050_000)
    }

    func testPricesVersionedClaudeModelFromOpenCodeProviderIdentifier() throws {
        let estimate = try XCTUnwrap(estimator.estimate(for: snapshot(
            model: "anthropic/claude-sonnet-4-5-20250929"
        )))

        XCTAssertEqual(estimate.matchedModel, "claude-sonnet-4-5")
        XCTAssertEqual(estimate.amount.micros, 37_050_000)
    }

    func testClaudeSonnet5IncludesCacheCreationBeforeSeptember2026() throws {
        let estimate = try XCTUnwrap(estimator.estimate(for: snapshot(
            model: "claude-sonnet-5",
            recordedAt: Date(timeIntervalSince1970: 1_788_220_799)
        )))

        XCTAssertEqual(estimate.amount.micros, 24_700_000)
    }

    func testClaudeSonnet5DoesNotIncreaseInSeptember2026() throws {
        let estimate = try XCTUnwrap(estimator.estimate(for: snapshot(
            model: "claude-sonnet-5",
            recordedAt: Date(timeIntervalSince1970: 1_788_220_800)
        )))

        XCTAssertEqual(estimate.amount.micros, 24_700_000)
    }

    func testPricesGeminiProFromGeminiCLIIdentifier() throws {
        let estimate = try XCTUnwrap(estimator.estimate(for: snapshot(model: "gemini-2.5-pro")))

        XCTAssertEqual(estimate.matchedModel, "gemini-2-5-pro")
        XCTAssertEqual(estimate.amount.micros, 22_625_000)
        let cases: [(String, TimeInterval, Int64, Int64)] = [
            ("gemini-2.5-pro", 1_796_083_199, 2_500_000, 15_000_000),
            ("gemini-2.5-pro", 1_796_083_200, 750_000, 3_750_000),
            ("gemini-3.1-pro-preview-customtools", 1_796_083_200, 4_000_000, 18_000_000),
            ("gemini-3.6-flash", 1_798_761_599, 750_000, 3_750_000),
            ("gemini-3.8-flash", 1_798_761_600, 1_500_000, 7_500_000),
            ("gemini-3.7-flash-batch", 1_796_083_200, 375_000, 1_875_000),
            ("gemini-4-argon", 1_796_083_199, 2_000_000, 10_000_000),
            ("gemini-4-neon-xhigh", 1_796_083_200, 3_000_000, 15_000_000)
        ]
        for (model, time, input, output) in cases {
            let rate = try XCTUnwrap(PricingCatalog.officialAPI.match(
                model: model, at: Date(timeIntervalSince1970: time), context: .long
            ), model).rate
            XCTAssertEqual(rate.inputMicrosPerMillion, input, model)
            XCTAssertEqual(rate.outputMicrosPerMillion, output, model)
        }
    }

    func testPricesGeminiModelFromOpenCodeProviderIdentifier() throws {
        let estimate = try XCTUnwrap(estimator.estimate(for: snapshot(
            model: "google/gemini-3.1-pro-preview-customtools"
        )))

        XCTAssertEqual(estimate.matchedModel, "gemini-3-1-pro-preview")
        XCTAssertEqual(estimate.amount.micros, 28_200_000)
    }

    func testBailianRouteDoesNotFallThroughToUpstreamPrice() throws {
        let start = try Date("2026-12-15T16:00:00Z", strategy: .iso8601)
        let model = "deepseek-v4.1-flash-1214"
        let route = "vanchin/" + model
        XCTAssertNil(estimator.catalog.match(model: route, at: start.addingTimeInterval(-1)))
        for id in [route, "bailian/" + route, route.uppercased()] {
            for date in [start, start.addingTimeInterval(10 * 3600)] {
                let charge = try XCTUnwrap(estimator.estimate(for: snapshot(
                    model: id, cacheWriteTokens: 0, reasoningTokens: 0, recordedAt: date
                )))
                XCTAssertEqual(charge.matchedModel, route)
                XCTAssertEqual(charge.amount, MoneyAmount(micros: 10_040_000, currencyCode: "CNY"))
                XCTAssertEqual(estimator.catalog.match(model: model, at: date)?.currencyCode, "USD")
                XCTAssertNil(estimator.catalog.match(model: id + "-fast", at: date))
            }
        }
        XCTAssertNil(estimator.catalog.match(model: "vanchin/deepseek-v4-pro", at: start))
    }

    func testArkPeakAndOffPeakPricesAreIndependentOfUpstreamHolidays() throws {
        let day = try Date("2027-01-01T00:00:00Z", strategy: .iso8601)
        let normal = "deepseek-v4-1-flash-261214"
        let economy = "volcengine/deepseek-v4-1-flash-economy-261214"
        for (offset, factor): (TimeInterval, Int64) in [(0, 1), (1, 2), (4, 1), (6, 2), (10, 1), (25, 1)] {
            let date = day.addingTimeInterval(offset * 3600)
            let rate = try XCTUnwrap(estimator.catalog.match(model: normal, at: date))
            XCTAssertEqual(rate.currencyCode, "CNY")
            XCTAssertEqual(rate.rate, PricingCatalog.rate(1_000_000, 4_000_000, 20_000).scaled(by: factor))
            XCTAssertEqual(estimator.catalog.match(model: economy, at: date)?.rate,
                           PricingCatalog.rate(800_000, 3_200_000, 16_000).scaled(by: factor))
            XCTAssertEqual(estimator.catalog.match(model: "deepseek-flash", at: date)?.rate.inputMicrosPerMillion, 150_000)
            for tier in ["-flex", "-batch"] {
                XCTAssertEqual(estimator.catalog.match(model: normal + tier, at: date)?.rate,
                               PricingCatalog.rate(1_000_000, 4_000_000, 20_000))
                XCTAssertNil(estimator.catalog.match(model: economy + tier, at: date))
            }
        }
    }

    func testArkDiscountsKeepCacheHitRateAndDoNotApplyToEvolving() throws {
        let start = try Date("2026-12-15T16:00:00Z", strategy: .iso8601)
        for model in ["doubao-seed-2-2-turbo-261215", "coze-2-2-turbo-261215", "volcengine/doubao-seed-evolving"] {
            XCTAssertNil(estimator.catalog.match(model: model, at: start.addingTimeInterval(-1)))
            let match = try XCTUnwrap(estimator.catalog.match(model: model, at: start, context: .long))
            XCTAssertEqual(match.rate, PricingCatalog.rate(3_000_000, 15_000_000, 150_000))
            XCTAssertEqual(match.currencyCode, "CNY")
            for tier in ["flex", "batch"] {
                let id = try XCTUnwrap(UsagePricing.model(model, from: ["service_tier": tier]))
                XCTAssertEqual(estimator.catalog.match(model: id, at: start)?.rate,
                               model.hasSuffix("evolving") ? nil : PricingCatalog.rate(1_500_000, 7_500_000, 150_000))
            }
            XCTAssertNil(estimator.catalog.match(model: model + "-fast", at: start))
        }
    }

    func testMixedCurrenciesStaySeparateInCoverageTrendAndDistribution() throws {
        let date = try Date("2026-12-17T00:00:00Z", strategy: .iso8601)
        let usd = snapshot(model: "gpt-6.3-astra", recordedAt: date)
        let cny = snapshot(model: "vanchin/deepseek-v4.1-flash-1214", cacheWriteTokens: 0, recordedAt: date)
        let rows = [cny, usd, cny, snapshot(model: "unknown")]
        let coverage = try XCTUnwrap(estimator.estimateKnown(for: rows))
        XCTAssertNil(estimator.estimate(for: [usd, cny]))
        XCTAssertEqual(estimator.estimate(for: [cny, cny])?.currencyCode, "CNY")
        XCTAssertFalse(coverage.isComplete)
        XCTAssertEqual(coverage.pricedTokens, 13_000_000)
        XCTAssertEqual(coverage.totalTokens, 18_000_000)
        XCTAssertEqual(coverage.amounts, [
            MoneyAmount(micros: 98_400_000, currencyCode: "USD"),
            MoneyAmount(micros: 36_080_000, currencyCode: "CNY")
        ])
        let series = UsageTrendSeries(granularity: .daily, buckets: [.init(bucketStart: date, modelSnapshots: rows)])
        let point = try XCTUnwrap(UsageTrendBuilder.points(from: series, costEstimator: estimator).first)
        XCTAssertEqual(point.estimatedCosts, coverage.amounts)
        XCTAssertFalse(point.isCostComplete)
        let item = UsageDistributionItem(id: "tool", displayName: "Tool", totalTokens: coverage.totalTokens,
                                         estimatedCosts: coverage.amounts, isCostComplete: false)
        for cost in coverage.amounts {
            let slices = UsageDistributionBuilder.slices(from: [item], metric: .cost, otherLabel: "Other",
                                                          currencyCode: cost.currencyCode)
            XCTAssertEqual(slices.map(\.value), [cost.micros])
        }
        let summary = MenuBarSummaryFormatter.string(tokens: coverage.totalTokens, estimatedCost: coverage.amounts,
                                                      locale: Locale(identifier: "zh_CN"))
        XCTAssertTrue(summary.hasSuffix("$98.40 · ¥36.08"), summary)
    }

    func testContributorEndIsExclusiveWithoutRedirectingToStandard() throws {
        let cutoff = try Date("2026-12-16T16:00:00Z", strategy: .iso8601)
        XCTAssertTrue(estimator.catalog.effectiveBoundaries.contains(cutoff))
        for model in ["muse-spark-1.2", "muse-spark-1.3"] {
            let retired = model + "-contributor"
            let previous = estimator.catalog.match(model: retired, at: cutoff.addingTimeInterval(-1))
            XCTAssertEqual(previous?.rate, PricingCatalog.rate(100_000, 200_000, 2_000))
            XCTAssertNil(estimator.catalog.match(model: retired, at: cutoff))
            XCTAssertNil(estimator.catalog.match(model: "meta/" + retired, at: cutoff.addingTimeInterval(1)))
            XCTAssertEqual(estimator.catalog.match(model: model, at: cutoff)?.rate.inputMicrosPerMillion, 1_250_000)
        }
    }

    func testCatalogRetainsOfficialVerificationMetadata() {
        XCTAssertEqual(PricingCatalog.officialAPI.version, "official-api-2026-12-23-v10")
        XCTAssertGreaterThanOrEqual(Set(PricingCatalog.officialAPI.sourceURLs).count, 13)
        XCTAssertEqual(
            PricingCatalog.officialAPI.verifiedAt,
            Date(timeIntervalSince1970: 1_797_984_000)
        )
    }

    func testUnknownModelRemainsUnpriced() {
        XCTAssertNil(estimator.estimate(for: snapshot(model: "unknown-private-model")))
    }

    func testMissingModelRemainsUnpriced() {
        XCTAssertNil(estimator.estimate(for: snapshot(model: nil)))
    }

    func testNegativeTokenValuesAreTreatedAsZero() throws {
        let estimate = try XCTUnwrap(estimator.estimate(for: snapshot(
            model: "gpt-5.6-sol",
            inputTokens: -1,
            cachedInputTokens: -1,
            cacheWriteTokens: -1,
            outputTokens: -1,
            reasoningTokens: -1
        )))

        XCTAssertEqual(estimate.amount.micros, 0)
    }

    func testExtremeTokenValuesDoNotOverflowBeforeDecimalCalculation() {
        let estimate = estimator.estimate(for: snapshot(
            model: "gpt-5.6-sol",
            inputTokens: .max,
            cachedInputTokens: .max,
            cacheWriteTokens: .max,
            outputTokens: .max,
            reasoningTokens: .max
        ))

        XCTAssertNil(estimate)
    }

    func testAggregateCostSumsKnownModels() throws {
        let total = try XCTUnwrap(estimator.estimate(for: [
            snapshot(model: "gpt-5.6-sol"),
            snapshot(model: "gpt-5.6-sol-flex")
        ]))

        XCTAssertEqual(total.micros, 107_625_000)
    }

    func testAggregateCostIsUnavailableWhenAnyModelIsUnknown() {
        XCTAssertNil(estimator.estimate(for: [
            snapshot(model: "gpt-5.6-sol"),
            snapshot(model: "unknown-private-model")
        ]))
    }

    func testKnownCostRemainsAvailableWithCoverageWhenSomeModelsAreUnknown() throws {
        let known = snapshot(model: "gpt-5.6-sol")
        let unknown = snapshot(model: "unknown-private-model")

        let result = try XCTUnwrap(estimator.estimateKnown(for: [known, unknown]))

        XCTAssertEqual(result.amounts.first?.micros, 71_750_000)
        XCTAssertEqual(result.pricedTokens, 5_000_000)
        XCTAssertEqual(result.totalTokens, 10_000_000)
        XCTAssertFalse(result.isComplete)
        XCTAssertEqual(result.coveragePercentage, Decimal(50))
    }

    func testKnownCostIsUnavailableWhenNoModelsHavePricing() {
        XCTAssertNil(estimator.estimateKnown(for: [
            snapshot(model: "unknown-private-model")
        ]))
    }

    func testLiveMediaIsRemovedFromTextBaseAndTimeIsBilledOnce() throws {
        let live = "gemini-live-1"
        let duplex = "gemini-live-duplex-1"
        let start = Date(timeIntervalSince1970: 1_797_379_200)
        let estimator = CostEstimator(catalog: .officialAPI)
        func charge(_ model: String, _ media: MediaUsage?, date: Date? = nil) -> Int64? {
            estimator.estimate(for: snapshot(model: model, cacheWriteTokens: 0, recordedAt: date ?? start,
                                             mediaUsage: media))?.amount.micros
        }
        let usage = MediaUsage(audioInput: 500_000, cachedAudioInput: 250_000, visualInput: 250_000,
                               cachedVisualInput: 250_000, audioOutput: 500_000)
        // Input $1.9375 + cache $0.06875 + visible output $8.25 + reasoning $4.50.
        XCTAssertEqual(charge(live, usage), 14_756_250)
        XCTAssertEqual(charge(duplex, MediaUsage(audioSeconds: 60, audioVideoSeconds: 20)), 16_700_000)
        XCTAssertNil(charge(live, nil))
        XCTAssertNil(charge(duplex, nil))
        XCTAssertNil(charge(live, usage, date: start.addingTimeInterval(-1)))
        XCTAssertNil(charge(duplex, usage))
        XCTAssertNil(charge(live, MediaUsage(audioInput: 700_000, visualInput: 500_000)))
        XCTAssertNil(charge(live, MediaUsage(audioSeconds: 1)))
        XCTAssertNil(charge(duplex, MediaUsage(audioSeconds: Int64.max)))
        XCTAssertNil(charge(live + "-batch", usage))
    }

    func testArkAudioCacheIsNotChargedAsOrdinaryInput() throws {
        let model = "coze-2-2-turbo-261215"
        let estimator = CostEstimator(catalog: .officialAPI)
        let counters = LocalUsageValue.counters(input: 2_000_000, cachedInput: 0, cacheWrite: 0, output: 0, reasoning: 0)
        let details = ["audio_tokens": 2_000_000, "cached_tokens": 1_000_000, "audio_cached_tokens": 1_000_000]
        for (tier, cost) in [("", 47_250_000), ("-batch", 24_750_000), ("-flex", 24_750_000)] {
            let priced = UsagePricing.arkUsage(model: model + tier,
                usage: ["prompt_tokens": 2_000_000, "prompt_tokens_details": details], counters: counters)
            XCTAssertEqual(priced.counters.totalTokens, 2_000_000)
            let row = snapshot(model: priced.model, inputTokens: priced.counters.inputTokens,
                               cachedInputTokens: priced.counters.cachedInputTokens, cacheWriteTokens: 0,
                               outputTokens: 0, reasoningTokens: 0, recordedAt: Date(timeIntervalSince1970: 1_797_379_200),
                               mediaUsage: priced.media)
            XCTAssertEqual(estimator.estimate(for: row)?.amount, MoneyAmount(micros: Int64(cost), currencyCode: "CNY"))
        }
        let unknown = UsagePricing.arkUsage(model: model, usage: [
            "input_tokens_details": ["audio_tokens": 2, "cached_tokens": 1]
        ], counters: counters)
        XCTAssertEqual(unknown.model, model + "-unpriced")
    }

    private func snapshot(
        model: String?,
        inputTokens: Int64 = 1_000_000,
        cachedInputTokens: Int64 = 1_000_000,
        cacheWriteTokens: Int64 = 1_000_000,
        longCacheWriteTokens: Int64 = 0,
        outputTokens: Int64 = 1_000_000,
        reasoningTokens: Int64 = 1_000_000,
        recordedAt: Date = Date(timeIntervalSince1970: 0),
        pricingContext: PricingContext = .short,
        mediaUsage: MediaUsage? = nil
    ) -> TokenUsageSnapshot {
        TokenUsageSnapshot(
            source: "codex",
            model: model,
            sessionIdentifier: "test",
            inputTokens: inputTokens,
            cachedInputTokens: cachedInputTokens,
            cacheWriteTokens: cacheWriteTokens,
            outputTokens: outputTokens,
            reasoningTokens: reasoningTokens,
            totalTokens: 0,
            recordedAt: recordedAt,
            accuracy: .exact,
            pricingContext: pricingContext,
            longCacheWriteTokens: longCacheWriteTokens, mediaUsage: mediaUsage
        )
    }

    private func priceRate(
        _ input: Double,
        _ cachedInput: Double,
        _ cacheWriteInput: Double,
        _ output: Double
    ) -> TokenPriceRate {
        TokenPriceRate(
            inputMicrosPerMillion: Int64(input * 1_000_000),
            outputMicrosPerMillion: Int64(output * 1_000_000),
            cachedInputMicrosPerMillion: Int64(cachedInput * 1_000_000),
            cacheWriteInputMicrosPerMillion: Int64(cacheWriteInput * 1_000_000)
        )
    }
}
