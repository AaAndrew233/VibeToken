import Foundation

/// 复用已有模型后缀分组，避免不同服务档位在估算前合并。只持久化已知标记。
enum UsagePricing {
    static func model(_ model: String?, from sources: [String: Any]...) -> String? {
        guard let model = LocalUsageValue.string(model) else { return nil }
        let tier = sources.lazy.compactMap { source in
            LocalUsageValue.string(source["service_tier"]) ?? LocalUsageValue.string(source["serviceTier"])
        }.first?.lowercased()
        let speed = LocalUsageValue.string(sources.first?["speed"])?.lowercased()
        let window = sources.lazy.compactMap { source -> String? in
            guard source["background"] as? Bool == true else { return nil }
            let options = LocalUsageValue.dictionary(source["background_options"])
            return LocalUsageValue.string(options?["completion_window"])
        }.first
        guard tier != nil || speed != nil || window != nil else { return model }

        let (base, existing) = PricingCatalog.splitTier(model)
        let selected = tier.map { $0.hasPrefix("service_tier_") ? String($0.dropFirst("service_tier_".count)) : $0 }
        if let window, window != "soonest" {
            guard selected == "default" || selected == "standard",
                  window == "2h" || window == "8h" else { return base + "-unpriced" }
            return base + "-background-" + window
        }
        // Anthropic 的 speed 是实际执行速度，和 Priority 容量、Batch 处理方式不同。
        if let speed, base.split(separator: "/").last?.lowercased().hasPrefix("claude-") == true,
           ["standard", "standard_only", "default", "auto"].contains(selected ?? "auto") {
            if speed == "fast" { return base + "-fast" }
            if speed == "standard" { return base }
            return base + "-unpriced"
        }
        switch selected {
        case nil, "auto": return model
        case "default", "standard", "standard_only", "unspecified": return base
        case let value? where !value.hasPrefix("background-") && PricingCatalog.tierSuffixes.contains(value):
            // 线路 ID 和服务档位不能拼成另一条单独计价的 OpenCode 线路。
            if PricingCatalog.openCodeModelIDs.contains(base.lowercased()) { return base + "-unpriced" }
            return existing == value ? model : base + "-" + value
        default: return base + "-unpriced"
        }
    }
}
