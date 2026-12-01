import Foundation

public enum CloudQuotaFailure: Error, Equatable, Sendable {
  case missingCLI, noProfiles, timeout, unavailable, invalidData
}

public enum CloudService: CaseIterable, Sendable {
  case colab, gemini

  var executable: String { self == .colab ? "colab-use" : "gemini-use" }
  var timeout: TimeInterval { self == .colab ? 15 : 5 }
}

public enum CloudReport: Sendable {
  case colab(ColabUsage)
  case gemini(GeminiUsage)

  public static func decode(_ data: Data, service: CloudService, month: String? = nil) throws
    -> Self
  {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    decoder.dateDecodingStrategy = .iso8601
    struct EmptyReport: Decodable { let error: String? }
    if (try? decoder.decode(EmptyReport.self, from: data))?.error == "no_profiles" {
      throw CloudQuotaFailure.noProfiles
    }
    do {
      switch service {
      case .colab:
        let usage = try decoder.decode(ColabUsage.self, from: data)
        guard usage.combinedBalance.isFinite, usage.combinedMonthlyQuota >= 0,
          usage.combinedUsageRateHourly >= 0, usage.totalActiveAssignments >= 0,
          usage.accounts.count <= 256
        else { throw CloudQuotaFailure.invalidData }
        guard !usage.accounts.isEmpty else { throw CloudQuotaFailure.noProfiles }
        return .colab(usage)
      case .gemini:
        let usage = try decoder.decode(GeminiUsage.self, from: data)
        guard validMonth(usage.month), month == nil || month == usage.month,
          usage.totalCalls >= 0, usage.estimatedTotalUsd >= 0, usage.combinedMonthlyGrantUsd >= 0,
          usage.accounts.count <= 256
        else { throw CloudQuotaFailure.invalidData }
        guard !usage.accounts.isEmpty else { throw CloudQuotaFailure.noProfiles }
        return .gemini(usage)
      }
    } catch let failure as CloudQuotaFailure { throw failure } catch {
      throw CloudQuotaFailure.invalidData
    }
  }

  public static func validMonth(_ value: String) -> Bool {
    value.utf8.count == 7
      && value.range(of: #"^[0-9]{4}-(0[1-9]|1[0-2])$"#, options: .regularExpression) != nil
  }
}

// Only retain display fields. Free-form CLI errors, emails and raw billing metadata never enter the view model.
private struct ProfileAlias: Decodable, Sendable {
  let value: String?
  init(from decoder: Decoder) throws {
    let raw = try decoder.singleValueContainer().decode(String.self)
    value =
      raw.range(of: #"^[A-Za-z][A-Za-z0-9_-]{0,23}$"#, options: .regularExpression) != nil
        && !raw.lowercased().hasPrefix("sk-") ? raw : nil
  }
}

public struct ColabUsage: Decodable, Sendable {
  public let updatedAt: Date
  public let combinedBalance, combinedMonthlyQuota, combinedUsageRateHourly: Double
  public let totalActiveAssignments: Int
  public let accounts: [Account]
  public var reporting: [Account] { accounts.filter(\.readable) }
  public var charging: Bool { totalActiveAssignments > 0 || combinedUsageRateHourly > 0 }
  public struct Account: Decodable, Sendable {
    private let name: ProfileAlias
    public var alias: String? { name.value }
    public let monthlyQuota, balance, usageRateHourly: Double?
    public let activeAssignments: Int?
    public let ok: Bool
    public let error: Reason?
    public var readable: Bool {
      ok && balance != nil && (monthlyQuota ?? -1) >= 0 && (usageRateHourly ?? -1) >= 0
        && (activeAssignments ?? -1) >= 0
    }
  }
  public enum Reason: Decodable, Sendable {
    case credentials, denied, timeout, connection, rateLimit, unknown
    public init(from decoder: Decoder) throws {
      let text = try decoder.singleValueContainer().decode(String.self).lowercased()
      if ["missing_keychain_token", "invalid_grant", "unauthenticated", "401"].contains(
        where: text.contains)
      {
        self = .credentials
      } else if text.contains("403") || text.contains("permission") {
        self = .denied
      } else if text.contains("timeout") || text.contains("timed out") {
        self = .timeout
      } else if text.contains("429") || text.contains("rate limit") {
        self = .rateLimit
      } else if text.contains("connection") || text.contains("network") {
        self = .connection
      } else {
        self = .unknown
      }
    }
  }
}

public struct GeminiUsage: Decodable, Sendable {
  public let updatedAt: Date
  public let month: String
  private let routingMode: ProfileAlias
  private let lastUsed: ProfileAlias?
  public var route: String? { routingMode.value }
  public var recentAlias: String? { lastUsed?.value }
  public let totalCalls: Int
  public let estimatedTotalUsd, combinedMonthlyGrantUsd: Double
  public let accounts: [Account]
  private let links: Links?
  private struct Links: Decodable {
    let spendURL: URL?
    enum CodingKeys: CodingKey { case aiStudioSpend }
    init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      spendURL = GeminiUsage.safeURL(
        try c.decodeIfPresent(String.self, forKey: .aiStudioSpend), billing: false)
    }
  }
  public var spendURL: URL? { links?.spendURL }

  public struct Account: Decodable, Sendable {
    private let name: ProfileAlias
    public var alias: String? { name.value }
    public let calls: Int
    public let estimatedSpendUsd: Double
    public let byCommand: [String: Int]
    public let lastCall: Date?
    public let billingURL: URL?

    private enum CodingKeys: String, CodingKey {
      case name, calls, estimatedSpendUsd, byCommand, lastCall, billingUrl
    }
    public init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      name = try c.decode(ProfileAlias.self, forKey: .name)
      let callCount = try c.decode(Int.self, forKey: .calls)
      calls = callCount
      estimatedSpendUsd = try c.decode(Double.self, forKey: .estimatedSpendUsd)
      let values = try c.decode([String: Int].self, forKey: .byCommand)
      guard callCount >= 0, estimatedSpendUsd >= 0,
        values.values.allSatisfy({ (0...callCount).contains($0) })
      else { throw CloudQuotaFailure.invalidData }
      let known: Set<String> = [
        "image", "music", "tts", "video", "models", "text", "chat", "audio", "embed", "generate",
        "list",
      ]
      var counts: [String: Int] = [:]
      for (key, value) in values {
        let label = known.contains(key) ? key : "other"
        let (sum, overflow) = counts[label, default: 0].addingReportingOverflow(value)
        guard !overflow else { throw CloudQuotaFailure.invalidData }
        counts[label] = sum
      }
      byCommand = counts
      lastCall = try c.decodeIfPresent(Date.self, forKey: .lastCall)
      billingURL = GeminiUsage.safeURL(
        try c.decodeIfPresent(String.self, forKey: .billingUrl), billing: true)
    }
  }

  private static func safeURL(_ text: String?, billing: Bool) -> URL? {
    guard let text, let parts = URLComponents(string: text), parts.scheme == "https",
      parts.user == nil,
      parts.password == nil, parts.port == nil, parts.query == nil, parts.fragment == nil
    else { return nil }
    if billing {
      guard parts.host == "console.cloud.google.com",
        parts.percentEncodedPath.range(
          of: #"^/billing/[0-9A-Fa-f]{6}-[0-9A-Fa-f]{6}-[0-9A-Fa-f]{6}/?$"#,
          options: .regularExpression) != nil
      else { return nil }
    } else {
      guard parts.host == "aistudio.google.com", parts.percentEncodedPath == "/spend" else {
        return nil
      }
    }
    return parts.url
  }
}
