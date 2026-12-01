import CloudQuotaKit
import SwiftUI

struct CloudQuotaCards: View {
  let monitor: CloudQuotaMonitor
  let language: AppLanguage
  var compact = false
  var query = ""
  var attentionOnly = false
  @State var expanded = Set<CloudService>()

  private func t(_ zh: String, _ en: String) -> String { language.quotaText(zh, en) }
  private func title(_ service: CloudService) -> String {
    service == .colab
      ? t("Google Colab 云端显卡计算单元", "Google Colab compute units")
      : t("Gemini API 轮换池", "Gemini API rotation pool")
  }
  private func reading(_ service: CloudService) -> CloudQuotaMonitor.Reading {
    service == .colab ? monitor.colab : monitor.gemini
  }
  var visible: [CloudService] {
    CloudService.allCases.filter { service in
      var matches = title(service).localizedCaseInsensitiveContains(query)
      var attention = false
      switch reading(service) {
      case .ready(.colab(let u)):
        attention = u.charging || u.reporting.count != u.accounts.count
        matches =
          matches
          || u.accounts.contains { $0.alias?.localizedCaseInsensitiveContains(query) == true }
      case .ready(.gemini(let u)):
        attention =
          u.combinedMonthlyGrantUsd > 0 && u.estimatedTotalUsd >= u.combinedMonthlyGrantUsd
        matches =
          matches
          || u.accounts.contains { $0.alias?.localizedCaseInsensitiveContains(query) == true }
      case .failed: attention = true
      case .pending: break
      }
      return (!attentionOnly || attention) && (query.isEmpty || matches)
    }
  }
  var body: some View {
    if !visible.isEmpty {
      let columns = Array(repeating: GridItem(.flexible(), alignment: .top), count: compact ? 1 : 2)
      LazyVGrid(columns: columns, alignment: .leading, spacing: 9) {
        ForEach(visible, id: \.self) { service in
          VStack(alignment: .leading, spacing: 7) {
            Button {
              if !expanded.insert(service).inserted { expanded.remove(service) }
            } label: {
              HStack(spacing: 7) {
                Image(systemName: service == .colab ? "cpu" : "arrow.triangle.2.circlepath")
                  .foregroundStyle(QuotaInk.short)
                Text(title(service)).font(InkType.row)
                Spacer(minLength: 4)
                if case .ready(let report) = reading(service) {
                  let n =
                    switch report {
                    case .colab(let u): u.accounts.count
                    case .gemini(let u): u.accounts.count
                    }
                  Text(t("\(n) 个账号", "\(n) accounts")).font(.caption).foregroundStyle(
                    QuotaInk.muted)
                }
                Image(systemName: expanded.contains(service) ? "chevron.up" : "chevron.down").font(
                  .caption2)
              }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            switch reading(service) {
            case .pending: Text(t("正在读取…", "Reading…")).foregroundStyle(QuotaInk.muted)
            case .failed(let error): Text(failure(error)).foregroundStyle(QuotaInk.muted)
            case .ready(.colab(let usage)): colab(usage)
            case .ready(.gemini(let usage)): gemini(usage)
            }
            if service == .gemini && expanded.contains(service) { monthSelector }
          }
          .font(.callout).padding(12).frame(maxWidth: .infinity, alignment: .leading)
          .inkPanel()
        }
      }.padding(.horizontal, compact ? 0 : 24).padding(.vertical, 8)
    }
  }

  private func number(_ value: Double, digits: Int = 2) -> String {
    value.formatted(
      .number.precision(.fractionLength(digits)).locale(Locale(identifier: "en_US_POSIX")))
  }
  private func alias(_ value: String?, _ index: Int) -> String {
    value ?? t("账号 \(index + 1)", "Account \(index + 1)")
  }
  private func time(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .shortened) }
  private func balance(_ name: String, _ value: String, _ fraction: Double?) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack {
        Text(name).foregroundStyle(QuotaInk.muted)
        Spacer()
        Text(value).font(InkType.data)
      }
      if let fraction {
        ProgressView(value: min(1, max(0, fraction)))
          .progressViewStyle(InkMeterStyle(color: QuotaInk.short)).accessibilityLabel(name)
      }
    }
  }

  @ViewBuilder private func colab(_ u: ColabUsage) -> some View {
    let known = u.reporting
    let partial = known.count != u.accounts.count
    let cap = partial ? known.reduce(0) { $0 + ($1.monthlyQuota ?? 0) } : u.combinedMonthlyQuota
    let amount = partial ? known.reduce(0) { $0 + ($1.balance ?? 0) } : u.combinedBalance
    if partial {
      Text(
        t(
          "已读取 \(known.count) / \(u.accounts.count) 个账号",
          "Read \(known.count) / \(u.accounts.count) accounts")
      ).font(.caption).bold()
    }
    if !known.isEmpty {
      balance(
        partial ? t("已读取余额", "Reported balance") : t("剩余计算单元", "Remaining"),
        "\(number(amount)) / \(number(cap, digits: cap.rounded() == cap ? 0 : 2)) CU",
        cap > 0 ? amount / cap : nil)
      Text(
        t(
          "消耗 \(number(u.combinedUsageRateHourly)) CU/hr  ·  \(u.totalActiveAssignments) 个活跃实例",
          "\(number(u.combinedUsageRateHourly)) CU/hr  ·  \(u.totalActiveAssignments) active instances"
        )
      )
      .font(.caption).foregroundStyle(QuotaInk.muted)
    }
    if u.charging {
      Label(
        t("有云端实例正在计费运行中", "Cloud instances are incurring charges"),
        systemImage: "exclamationmark.triangle.fill"
      )
      .font(InkType.label.bold()).foregroundStyle(QuotaInk.ochre)
      .padding(.horizontal, 6).padding(.vertical, 3)
      .background(QuotaInk.ochre.opacity(0.1), in: RoundedRectangle(cornerRadius: 3))
    }
    if expanded.contains(.colab) || !query.isEmpty {
      ForEach(Array(u.accounts.enumerated()), id: \.offset) { i, a in
        Divider()
        HStack {
          Text(alias(a.alias, i)).bold()
          Spacer()
          if a.readable, let amount = a.balance { Text("\(number(amount)) CU").monospacedDigit() }
        }
        if a.readable, let rate = a.usageRateHourly, let instances = a.activeAssignments {
          Text(
            t(
              "\(number(rate)) CU/hr · \(instances) 个活跃实例",
              "\(number(rate)) CU/hr · \(instances) active instances")
          ).font(.caption)
        } else {
          Text(reason(a.error)).font(.caption).foregroundStyle(QuotaInk.muted)
        }
      }
      Text(t("更新于 ", "Updated ") + time(u.updatedAt)).font(.caption2).foregroundStyle(
        QuotaInk.muted)
    }
  }

  @ViewBuilder private func gemini(_ u: GeminiUsage) -> some View {
    balance(
      t("本地估算 · Pro 赠金", "Local estimate · Pro grant"),
      "~$\(number(u.estimatedTotalUsd)) / $\(number(u.combinedMonthlyGrantUsd))",
      u.combinedMonthlyGrantUsd > 0 ? u.estimatedTotalUsd / u.combinedMonthlyGrantUsd : nil)
    Text(t("\(u.month) · \(u.totalCalls) 次调用", "\(u.month) · \(u.totalCalls) calls"))
    Text(
      t(
        "路由 \(u.route ?? "—")  ·  最近命中 \(u.recentAlias ?? "—")",
        "Route \(u.route ?? "—")  ·  Last used \(u.recentAlias ?? "—")")
    ).font(.caption).foregroundStyle(QuotaInk.muted)
    if expanded.contains(.gemini) || !query.isEmpty {
      ForEach(Array(u.accounts.enumerated()), id: \.offset) { i, a in
        Divider()
        HStack {
          Text(alias(a.alias, i)).bold()
          Spacer()
          Text(t("\(a.calls) 次调用", "\(a.calls) calls"))
          Text("~$\(number(a.estimatedSpendUsd))").monospacedDigit()
        }
        if !a.byCommand.isEmpty {
          Text(
            a.byCommand.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(
              separator: "  ·  ")
          ).font(.caption)
        }
        HStack {
          Text(
            a.lastCall.map { t("最近 ", "Last ") + time($0) } ?? t("当月暂无调用", "No calls this month"))
          Spacer()
          if let url = a.billingURL { Link(t("官方账单 ↗", "Billing ↗"), destination: url) }
        }.font(.caption).foregroundStyle(QuotaInk.muted)
      }
      if let url = u.spendURL {
        Link("AI Studio · " + t("消费明细 ↗", "Spend ↗"), destination: url).font(.caption)
      }
    }
  }

  @State private var monthText = ""
  private var monthSelector: some View {
    HStack {
      TextField("YYYY-MM", text: $monthText).textFieldStyle(.roundedBorder).frame(width: 88)
      Button(t("查月份", "View month")) { monitor.selectMonth(monthText) }.disabled(
        !CloudReport.validMonth(monthText))
      if monitor.month != nil {
        Button(t("返回本月", "Current month")) {
          monthText = ""
          monitor.selectMonth(nil)
        }
      }
    }.controlSize(.small)
  }

  private func failure(_ e: CloudQuotaFailure) -> String {
    switch e {
    case .missingCLI, .noProfiles: t("未配置", "Not configured")
    case .timeout: t("读取超时", "Query timed out")
    case .invalidData: t("额度数据格式异常", "Invalid usage report")
    case .unavailable: t("读取失败", "Query failed")
    }
  }
  private func reason(_ e: ColabUsage.Reason?) -> String {
    switch e {
    case .credentials: t("登录凭据缺失或已过期", "Sign-in missing or expired")
    case .denied: t("访问被拒绝", "Access denied")
    case .rateLimit: t("请求受限", "Rate limited")
    case .connection: t("连接失败", "Connection failed")
    case .timeout: failure(.timeout)
    default: failure(.unavailable)
    }
  }
}
