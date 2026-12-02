import SwiftUI

extension AppLanguage {
    func quotaText(_ chinese: String, _ english: String) -> String { self == .simplifiedChinese ? chinese : english }
}

enum QuotaInk {
    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(
            nsColor: NSColor(name: nil) { appearance in
                let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
                return NSColor(
                    srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                    blue: CGFloat(hex & 255) / 255, alpha: 1)
            })
    }
    static let paper = adaptive(0xf5f1e8, 0x242528)
    static let inset = adaptive(0xebe7dd, 0x2e3033)
    static let text = adaptive(0x302f32, 0xddd7cc)
    static let muted = adaptive(0x605c60, 0xb6b0ad)
    static let short = adaptive(0x45695e, 0x96afa2)
    static let long = adaptive(0x4f677e, 0x9baec1)
    static let rail = adaptive(0xc9c7bf, 0x47494d)
    static let rule = adaptive(0xb3aba0, 0x56545a)
    static let plum = adaptive(0x77535e, 0xc1a1ac)
    static let ochre = adaptive(0x835b32, 0xc6a780)
    static let iris = adaptive(0x695e81, 0xac9fbb)
    static let clay = adaptive(0x88594b, 0xbe998a)
}

struct QuotaMeter: View {
    let title: String
    let percent: Double?
    let longWindow: Bool
    let language: AppLanguage
    var lowBalanceColor: Color? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(title).foregroundStyle(QuotaInk.muted).lineLimit(1).help(title)
                Spacer(minLength: 1)
                Text(
                    percent.map { ($0 / 100).formatted(.percent.precision(.fractionLength(0...1))) }
                        ?? language.quotaText("待更新", "Pending")
                )
                .font(InkType.data).foregroundStyle(lowBalanceColor ?? QuotaInk.text).fixedSize()
            }.font(InkType.label)
            if let percent {
                ProgressView(value: min(100, max(0, percent)), total: 100)
                    .progressViewStyle(InkMeterStyle(color: longWindow ? QuotaInk.long : QuotaInk.short))
                    .accessibilityHidden(true)
            }
        }.accessibilityElement(children: .combine)
    }
}

extension AgentQuotaWindow {
    func title(_ language: AppLanguage) -> String {
        let period: String
        switch minutes {
        case 300: period = language.quotaText("5 小时", "5 hours")
        case 10080: period = language.quotaText("7 天", "7 days")
        case 1440: period = language.quotaText("24 小时", "24 hours")
        case let m?: period = language.quotaText("\(m) 分钟", "\(m) min")
        case nil: return bucket.replacingOccurrences(of: "_", with: " ")
        }
        switch bucket {
        case "codex", "claude": return period
        case "gemini-5h", "gemini-weekly": return "Gemini · \(period)"
        case "3p-5h", "3p-weekly": return "Claude / GPT · \(period)"
        default: return "\(bucket) · \(period)"
        }
    }
}

extension AgentQuotaAccount {
    var isActiveAntigravityProfile: Bool { !identified && id == AntigravityQuotaReader.currentProfileID }

    func label(index: Int, language: AppLanguage) -> String {
        if isActiveAntigravityProfile { return language.quotaText("当前桌面账号", "Active desktop account") }
        if identified {
            let number = id.hasPrefix("account-") ? String(id.dropFirst(8)) : String(index + 1)
            return language.quotaText("账号 \(number)", "Account \(number)")
        }
        return language.quotaText("本地配置 \(index + 1)", "Profile \(index + 1)")
    }
}

struct AgentQuotaRow: View {
    let group: AgentQuotaGroup
    let language: AppLanguage
    let now: Date
    let compact: Bool
    let expanded: Bool
    var toggle: () -> Void

    private var count: String {
        if group.accounts.count == 1, group.accounts.first?.isActiveAntigravityProfile == true {
            return language.quotaText("仅当前账号", "Active only")
        }
        let profiles = group.accounts.count - group.knownAccounts
        if profiles > 0 && group.knownAccounts == 0 {
            return language.quotaText("\(profiles) 个本地配置", "\(profiles) profiles")
        }
        guard group.knownAccounts > 0 else { return "—" }
        let base = "\(group.available(at: now)) / \(group.knownAccounts)"
        return profiles > 0 ? base + language.quotaText(" · \(profiles) 配置", " · \(profiles) profiles") : base
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if compact {
                HStack {
                    disclosure
                    Spacer()
                    Text(count).font(InkType.label).monospacedDigit().foregroundStyle(QuotaInk.muted)
                }
                quotas
                if group.firstReset(at: now) != nil { reset.font(.caption) }
            } else {
                HStack(alignment: .center, spacing: 18) {
                    disclosure.frame(width: 152, alignment: .leading)
                    Text(count).font(InkType.data).frame(width: 98, alignment: .leading)
                    VStack(alignment: .leading, spacing: 6) { quotas }.frame(maxWidth: .infinity, alignment: .leading)
                    reset.frame(width: 160, alignment: .leading)
                }
            }
            if expanded {
                ForEach(Array(group.accounts.enumerated()), id: \.element.id) { index, account in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(account.label(index: index, language: language)).font(.callout.bold())
                            Text(statusText(account))
                            if let observed = account.windows.map(\.observed).max() {
                                Text(
                                    language.quotaText("采集 ", "Read ")
                                        + Sub2APIQuotaResetFormatter.string(from: observed, language: language))
                            }
                        }
                        if account.windows.isEmpty { Text(language.quotaText("待更新", "Pending")) }
                        ForEach(account.windows) { window in
                            let pct =
                                window.isCurrent(at: now)
                                ? (window.remaining / 100).formatted(.percent.precision(.fractionLength(0...1)))
                                : language.quotaText("待更新", "Pending")
                            Text(
                                [
                                    window.title(language), pct,
                                    window.reset.map {
                                        Sub2APIQuotaResetFormatter.string(from: $0, language: language)
                                    },
                                ].compactMap { $0 }.joined(separator: " · "))
                        }
                    }.font(.caption).foregroundStyle(QuotaInk.muted)
                }.padding(.leading, 18)
            }
        }
        .padding(.horizontal, compact ? 0 : 24).padding(.vertical, compact ? 9 : 12)
        .frame(minHeight: compact ? nil : 62, alignment: .leading)
    }

    private func statusText(_ account: AgentQuotaAccount) -> String {
        switch account.status(at: now) {
        case .available: language.quotaText("窗口有余量", "Quota remaining")
        case .limited: language.quotaText("受限", "Limited")
        case .pending: language.quotaText("待更新", "Pending")
        }
    }

    @ViewBuilder private var disclosure: some View {
        if group.accounts.isEmpty {
            Text(group.name).font(InkType.row).foregroundStyle(QuotaInk.muted).padding(.leading, 16)
        } else {
            Button(action: toggle) {
                HStack(spacing: 8) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption2).foregroundStyle(QuotaInk.muted).frame(width: 8)
                    Text(group.name).font(InkType.row)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
    }

    @ViewBuilder private var quotas: some View {
        if group.accounts.isEmpty {
            let message =
                switch group.id {
                case "claude-code": language.quotaText("等待 Claude 状态行传入额度", "Awaiting quota from Claude’s status line")
                case "antigravity": language.quotaText("等待 Antigravity 桌面端提供额度", "Waiting for quota from the Antigravity app")
                default:
                    group.supported
                        ? language.quotaText("暂未收到额度", "Awaiting quota") : language.quotaText("仅用量", "Usage only")
                }
            Text(message).font(.callout).foregroundStyle(QuotaInk.muted)
        } else if let windows = group.combinedWindows(at: now), !windows.isEmpty {
            meters(windows)
        } else {
            ForEach(Array(group.accounts.enumerated()), id: \.element.id) { index, account in
                VStack(alignment: .leading, spacing: 3) {
                    Text(account.label(index: index, language: language)).font(.caption).foregroundStyle(QuotaInk.muted)
                    if account.windows.isEmpty {
                        Text(language.quotaText("待更新", "Pending")).font(.caption)
                    } else {
                        meters(account.windows)
                    }
                }
            }
        }
    }

    private func meters(_ windows: [AgentQuotaWindow]) -> some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: min(2, max(1, windows.count))),
            alignment: .leading, spacing: 7
        ) {
            ForEach(windows) { w in
                QuotaMeter(
                    title: w.title(language), percent: w.isCurrent(at: now) ? w.remaining : nil,
                    longWindow: (w.minutes ?? 10080) >= 1440, language: language)
            }
        }
    }

    @ViewBuilder private var reset: some View {
        if let first = group.firstReset(at: now), let date = first.window.reset {
            let label = group.accounts[first.index].label(index: first.index, language: language)
            VStack(alignment: .leading, spacing: 2) {
                Text(
                    language.quotaText("重置 ", "Resets ")
                        + Sub2APIQuotaResetFormatter.string(from: date, language: language))
                Text("\(label) · \(first.window.title(language))").font(.caption).foregroundStyle(QuotaInk.muted)
            }
        } else {
            Text("—").foregroundStyle(QuotaInk.muted)
        }
    }
}
