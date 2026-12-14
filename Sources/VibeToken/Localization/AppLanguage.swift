import Foundation

enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case simplifiedChinese = "zh-Hans"
    case english = "en"

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .simplifiedChinese: "中"
        case .english: "EN"
        }
    }
}

enum CopyKey: String, Sendable {
    case live
    case today
    case totalTokens
    case cachedTokens
    case input
    case output
    case reasoning
    case estimatedCost
    case currentSession
    case sessionCount
    case exact
    case estimatedUsage
    case updatedJustNow
    case noData
    case sourceUnavailable
    case retry
    case overview
    case dataSources
    case settings
    case settingsSync
    case settingsDisplay
    case settingsRefresh
    case settingsDockStartup
    case settingsRelay
    case lastSync
    case notConfigured
    case reconnect
    case accountCount
    case dockIcon
    case dockIconAlways
    case dockIconMenuBarOnly
    case dockAndStartup
    case launchAtLogin
    case launchAtLoginPendingApproval
    case launchAtLoginUpdateFailed
    case refreshMode
    case eventDriven
    case realTimeRefresh
    case fiveMinuteRefresh
    case thirtyMinuteRefresh
    case manualRefresh
    case localOnly
    case localFirst
    case credentialsSavedLocally
    case connected
    case language
    case enabled
    case source
    case model
    case modelDistribution
    case toolDistribution
    case usageTrend
    case hourly
    case daily
    case tokensMetric
    case costMetric
    case other
    case unknownModel
    case noPricedCost
    case partialPricing
    case lastUpdated
    case syncing
    case refreshSucceeded
    case refreshFailed
    case refreshConfirmationTitle
    case refreshConfirmationMessage
    case refreshPlanAndQuota
    case refreshQuotaOnly
    case relayCapacity
    case fiveHourWindow
    case sevenDayWindow
    case effectiveCapacity
    case windowBalances
    case currentAvailableAccounts
    case availableAccountsByPlan
    case windowLimitedAccounts
    case dataIssues
    case nextRecovery
    case limitedByFiveHour
    case limitedBySevenDay
    case limitedByBothWindows
    case remainingCapacity
    case equivalentAccounts
    case schedulableAccounts
    case unavailableAccounts
    case staleData
    case missingWindow
    case excludedShadows
    case connectSub2API
    case configureConnection
    case configureAccountCapacity
    case detectedPlan
    case capacityType
    case account
    case accountRateLimited
    case accountUnavailable
    case accountInactive
    case accountPaused
    case accountOverloaded
    case accountCoolingDown
    case accountQuotaExhausted
    case availableAccountTab
    case unavailableAccountTab
    case saveConfiguration
    case capacityConfigurationHint
    case skipCapacityAggregation
    case noAccountsFound
    case selectCapacityType
    case unconfiguredCapacity
    case serverAddress
    case adminEmail
    case password
    case verificationCode
    case connect
    case verify
    case restartLogin
    case disconnect
    case disconnectTitle
    case disconnectMessage
    case cancel
    case noWindowData
    case resetsAt
    case quit
}

enum Localizer {
    static func text(_ key: CopyKey, language: AppLanguage) -> String {
        switch language {
        case .simplifiedChinese:
            chinese[key] ?? key.rawValue
        case .english:
            english[key] ?? key.rawValue
        }
    }

    private static let chinese: [CopyKey: String] = [
        .live: "实时",
        .today: "今日",
        .totalTokens: "总 Token",
        .cachedTokens: "缓存 Token",
        .input: "输入",
        .output: "输出",
        .reasoning: "推理",
        .estimatedCost: "估算花费",
        .currentSession: "当前会话",
        .sessionCount: "会话数",
        .exact: "精确",
        .estimatedUsage: "估算",
        .updatedJustNow: "刚刚更新",
        .noData: "暂无用量数据",
        .sourceUnavailable: "未检测到本地用量",
        .retry: "重试",
        .overview: "概览",
        .dataSources: "数据源",
        .settings: "设置",
        .settingsSync: "同步",
        .settingsDisplay: "显示",
        .settingsRefresh: "刷新",
        .settingsDockStartup: "程序坞与启动",
        .settingsRelay: "中转额度",
        .lastSync: "上次同步",
        .notConfigured: "未配置",
        .reconnect: "重新连接",
        .accountCount: "账号",
        .dockIcon: "程序坞图标",
        .dockIconAlways: "常驻",
        .dockIconMenuBarOnly: "仅菜单栏",
        .dockAndStartup: "程序坞与启动",
        .launchAtLogin: "开机自动启动",
        .launchAtLoginPendingApproval: "已保存，请在系统设置的登录项中允许",
        .launchAtLoginUpdateFailed: "已保存，系统登录项更新失败，下次启动重试",
        .refreshMode: "刷新方式",
        .eventDriven: "实时（事件驱动）",
        .realTimeRefresh: "实时",
        .fiveMinuteRefresh: "每 5 分钟",
        .thirtyMinuteRefresh: "每 30 分钟",
        .manualRefresh: "手动刷新",
        .localOnly: "数据处理",
        .localFirst: "本地优先",
        .credentialsSavedLocally: "本地保存",
        .connected: "已连接",
        .language: "语言",
        .enabled: "开启",
        .source: "来源",
        .model: "模型",
        .modelDistribution: "模型分布",
        .toolDistribution: "工具分布",
        .usageTrend: "用量趋势",
        .hourly: "每小时",
        .daily: "每天",
        .tokensMetric: "Token",
        .costMetric: "费用",
        .other: "其他",
        .unknownModel: "未知模型",
        .noPricedCost: "暂无已定价费用",
        .partialPricing: "费用仅包含已定价模型",
        .lastUpdated: "最后更新",
        .syncing: "正在同步",
        .refreshSucceeded: "同步完成",
        .refreshFailed: "同步失败",
        .refreshConfirmationTitle: "更新套餐信息和额度？",
        .refreshConfirmationMessage: "更新套餐信息会让 Sub2API 刷新 OAuth 凭证，可能需要较长时间；仅刷新额度不会修改凭证。",
        .refreshPlanAndQuota: "更新套餐与额度",
        .refreshQuotaOnly: "仅刷新额度",
        .relayCapacity: "中转额度",
        .fiveHourWindow: "5 小时窗口",
        .sevenDayWindow: "7 天窗口",
        .effectiveCapacity: "当前可用账号",
        .windowBalances: "剩余额度 / 总额度",
        .currentAvailableAccounts: "当前可用",
        .availableAccountsByPlan: "套餐可用账号",
        .windowLimitedAccounts: "窗口受限",
        .dataIssues: "数据异常",
        .nextRecovery: "预计恢复",
        .limitedByFiveHour: "受 5 小时窗口限制",
        .limitedBySevenDay: "受 7 天窗口限制",
        .limitedByBothWindows: "两个窗口共同限制",
        .remainingCapacity: "剩余额度",
        .equivalentAccounts: "账号等效容量",
        .schedulableAccounts: "可调度",
        .unavailableAccounts: "不可用",
        .staleData: "数据过期",
        .missingWindow: "未探测",
        .excludedShadows: "已排除影子账号",
        .connectSub2API: "连接 Sub2API",
        .configureConnection: "连接设置",
        .configureAccountCapacity: "账号额度",
        .detectedPlan: "套餐",
        .capacityType: "估算倍数",
        .account: "账号",
        .accountRateLimited: "限流",
        .accountUnavailable: "不可用",
        .accountInactive: "后台停用或异常",
        .accountPaused: "后台暂停调度",
        .accountOverloaded: "暂时过载",
        .accountCoolingDown: "临时冷却",
        .accountQuotaExhausted: "额度耗尽",
        .availableAccountTab: "可用账号",
        .unavailableAccountTab: "不可用账号",
        .saveConfiguration: "保存配置",
        .capacityConfigurationHint: "Pro 套餐自动识别，可手动调整；估算倍数不按月费换算。选择“略过”不参与额度汇总。",
        .skipCapacityAggregation: "略过",
        .noAccountsFound: "未找到可同步账号",
        .selectCapacityType: "请选择",
        .unconfiguredCapacity: "权重未确认",
        .serverAddress: "服务地址",
        .adminEmail: "管理员邮箱",
        .password: "密码",
        .verificationCode: "6 位验证码",
        .connect: "连接",
        .verify: "验证",
        .restartLogin: "重新登录",
        .disconnect: "断开连接",
        .disconnectTitle: "断开 Sub2API？",
        .disconnectMessage: "本机保存的登录状态将被清除，账号池数据停止同步。",
        .cancel: "取消",
        .noWindowData: "暂无可用窗口数据",
        .resetsAt: "重置",
        .quit: "退出 VibeToken"
    ]

    private static let english: [CopyKey: String] = [
        .live: "Live",
        .today: "Today",
        .totalTokens: "Total Tokens",
        .cachedTokens: "Cached Tokens",
        .input: "Input",
        .output: "Output",
        .reasoning: "Reasoning",
        .estimatedCost: "Estimated Cost",
        .currentSession: "Current Session",
        .sessionCount: "Sessions",
        .exact: "Exact",
        .estimatedUsage: "Estimated",
        .updatedJustNow: "Updated just now",
        .noData: "No usage data",
        .sourceUnavailable: "No local usage detected",
        .retry: "Retry",
        .overview: "Overview",
        .dataSources: "Data Sources",
        .settings: "Settings",
        .settingsSync: "Sync",
        .settingsDisplay: "Display",
        .settingsRefresh: "Refresh",
        .settingsDockStartup: "Dock & Startup",
        .settingsRelay: "Relay Capacity",
        .lastSync: "Last Sync",
        .notConfigured: "Not Configured",
        .reconnect: "Reconnect",
        .accountCount: "Accounts",
        .dockIcon: "Dock Icon",
        .dockIconAlways: "Always Show",
        .dockIconMenuBarOnly: "Menu Bar Only",
        .dockAndStartup: "Dock & Startup",
        .launchAtLogin: "Launch at Login",
        .launchAtLoginPendingApproval: "Saved. Allow VibeToken in System Settings → Login Items.",
        .launchAtLoginUpdateFailed: "Saved. Login item update failed; retrying on next launch.",
        .refreshMode: "Refresh Mode",
        .eventDriven: "Live (Event-driven)",
        .realTimeRefresh: "Real-time",
        .fiveMinuteRefresh: "Every 5 Minutes",
        .thirtyMinuteRefresh: "Every 30 Minutes",
        .manualRefresh: "Manual",
        .localOnly: "Data Processing",
        .localFirst: "Local-first",
        .credentialsSavedLocally: "Saved locally",
        .connected: "Connected",
        .language: "Language",
        .enabled: "On",
        .source: "Source",
        .model: "Model",
        .modelDistribution: "Model Distribution",
        .toolDistribution: "Tool Distribution",
        .usageTrend: "Usage Trend",
        .hourly: "Hourly",
        .daily: "Daily",
        .tokensMetric: "Tokens",
        .costMetric: "Cost",
        .other: "Other",
        .unknownModel: "Unknown Model",
        .noPricedCost: "No priced usage",
        .partialPricing: "Cost includes priced models only",
        .lastUpdated: "Last Updated",
        .syncing: "Syncing",
        .refreshSucceeded: "Synced",
        .refreshFailed: "Sync failed",
        .refreshConfirmationTitle: "Update plan information and quotas?",
        .refreshConfirmationMessage: "Updating plan information asks Sub2API to refresh OAuth credentials and may take longer. Quota-only refresh does not change credentials.",
        .refreshPlanAndQuota: "Update Plans & Quotas",
        .refreshQuotaOnly: "Refresh Quotas Only",
        .relayCapacity: "Relay Capacity",
        .fiveHourWindow: "5-Hour Window",
        .sevenDayWindow: "7-Day Window",
        .effectiveCapacity: "Accounts Available Now",
        .windowBalances: "Remaining / Total",
        .currentAvailableAccounts: "Available Now",
        .availableAccountsByPlan: "Available by Plan",
        .windowLimitedAccounts: "Window Limited",
        .dataIssues: "Data Issues",
        .nextRecovery: "Estimated Recovery",
        .limitedByFiveHour: "Limited by 5-hour window",
        .limitedBySevenDay: "Limited by 7-day window",
        .limitedByBothWindows: "Limited by both windows",
        .remainingCapacity: "Remaining",
        .equivalentAccounts: "Account-equivalent capacity",
        .schedulableAccounts: "Schedulable",
        .unavailableAccounts: "Unavailable",
        .staleData: "Stale",
        .missingWindow: "Unobserved",
        .excludedShadows: "Shadow accounts excluded",
        .connectSub2API: "Connect Sub2API",
        .configureConnection: "Connection Settings",
        .configureAccountCapacity: "Account Capacity",
        .detectedPlan: "Plan",
        .capacityType: "Est. weight",
        .account: "Account",
        .accountRateLimited: "Rate Limited",
        .accountUnavailable: "Unavailable",
        .accountInactive: "Disabled or errored",
        .accountPaused: "Scheduling paused",
        .accountOverloaded: "Overloaded",
        .accountCoolingDown: "Cooling down",
        .accountQuotaExhausted: "Quota exhausted",
        .availableAccountTab: "Available Accounts",
        .unavailableAccountTab: "Unavailable Accounts",
        .saveConfiguration: "Save Configuration",
        .capacityConfigurationHint: "Pro plans are detected automatically and can be adjusted. Weights are not derived from price. Choose Skip to exclude an account from totals.",
        .skipCapacityAggregation: "Skip",
        .noAccountsFound: "No syncable accounts found",
        .selectCapacityType: "Select",
        .unconfiguredCapacity: "Weight unknown",
        .serverAddress: "Server Address",
        .adminEmail: "Admin Email",
        .password: "Password",
        .verificationCode: "6-digit code",
        .connect: "Connect",
        .verify: "Verify",
        .restartLogin: "Sign In Again",
        .disconnect: "Disconnect",
        .disconnectTitle: "Disconnect Sub2API?",
        .disconnectMessage: "Saved login state will be removed from this Mac and pool syncing will stop.",
        .cancel: "Cancel",
        .noWindowData: "No window data available",
        .resetsAt: "Resets",
        .quit: "Quit VibeToken"
    ]
}

extension AppLanguage {
    func quotaText(_ chinese: String, _ english: String) -> String { self == .simplifiedChinese ? chinese : english }
}
