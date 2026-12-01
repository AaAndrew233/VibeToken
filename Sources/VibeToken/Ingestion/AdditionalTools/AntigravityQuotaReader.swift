import Darwin
import Foundation

// The running macOS desktop app publishes its local service descriptor in this profile.
actor AntigravityQuotaReader {
  static let currentProfileID = "antigravity-desktop"
  let home: URL
  private var inFlight: Task<[AgentQuotaAccount], Never>?
  private var lastAttempt: ContinuousClock.Instant?
  private var cached: [AgentQuotaAccount] = []

  init(home: URL) { self.home = home }

  private nonisolated var profile: URL { home.appendingPathComponent(".gemini/antigravity") }
  private nonisolated var bundles: [URL] {
    [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")].map {
      $0.appendingPathComponent("Antigravity.app")
    }
  }

  nonisolated var isInstalled: Bool {
    FileUsageParser.isDirectory(profile) || bundles.contains(where: FileUsageParser.isDirectory)
  }

  func accounts(force: Bool) async -> [AgentQuotaAccount] {
    if let inFlight { return await inFlight.value }
    if !force, let lastAttempt, lastAttempt.duration(to: .now) < .seconds(60) { return cached }
    lastAttempt = .now
    let task = Task { await readCurrentProfile() }
    inFlight = task
    cached = await task.value
    inFlight = nil
    return cached
  }

  private struct Descriptor: Decodable {
    let pid: Int32
    let httpPort: Int
    let csrfToken: String
  }

  private nonisolated func readCurrentProfile() async -> [AgentQuotaAccount] {
    let directory = profile.appendingPathComponent("daemon")
    guard
      let entries = FileManager.default.enumerator(
        at: directory, includingPropertiesForKeys: [.contentModificationDateKey],
        options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants])
    else { return [] }
    let files = entries.prefix(64).compactMap { $0 as? URL }.filter {
      $0.lastPathComponent.range(of: #"^hub_[0-9]{1,10}\.json$"#, options: .regularExpression)
        != nil
    }.sorted { lhs, rhs in
      let left = try? lhs.resourceValues(forKeys: [.contentModificationDateKey])
        .contentModificationDate
      let right = try? rhs.resourceValues(forKeys: [.contentModificationDateKey])
        .contentModificationDate
      return (left ?? .distantPast) > (right ?? .distantPast)
    }
    for file in files.prefix(4) {
      guard !Task.isCancelled, let descriptor = descriptor(at: file), ownsListener(descriptor),
        let data = await quotaSummary(descriptor), let account = Self.decode(data, now: Date())
      else { continue }
      // Descriptors identify processes, not separate subscription accounts.
      return [account]
    }
    return []
  }

  private nonisolated func descriptor(at url: URL) -> Descriptor? {
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
      info.st_mode & 0o077 == 0, (1...8192).contains(info.st_size),
      let data = try? handle.read(upToCount: 8193), data.count <= 8192,
      let entry = try? JSONDecoder().decode(Descriptor.self, from: data), entry.pid > 0,
      (1...65535).contains(entry.httpPort), (1...512).contains(entry.csrfToken.utf8.count),
      entry.csrfToken.utf8.allSatisfy({ (33...126).contains($0) })
    else { return nil }
    return entry
  }

  private nonisolated func ownsListener(_ entry: Descriptor) -> Bool {
    var path = [CChar](repeating: 0, count: 4096)
    guard proc_pidpath(entry.pid, &path, UInt32(path.count)) > 0 else { return false }
    let executable = String(
      decoding: path.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    guard
      bundles.contains(where: {
        $0.appendingPathComponent("Contents/Resources/bin/language_server").path == executable
      }),
      let output = ProcessOutput.run(
        executable: "/usr/sbin/lsof",
        arguments: [
          "-nP", "-a", "-p", String(entry.pid),
          "-i4TCP:\(entry.httpPort)", "-sTCP:LISTEN", "-Fn",
        ], timeout: 1)
    else { return false }
    let lines = output.split(separator: "\n")
    return lines.contains("n127.0.0.1:\(entry.httpPort)") || lines.contains("n*:\(entry.httpPort)")
  }

  private nonisolated func quotaSummary(_ entry: Descriptor) async -> Data? {
    guard
      let url = URL(
        string:
          "http://127.0.0.1:\(entry.httpPort)/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary"
      )
    else { return nil }
    let config = URLSessionConfiguration.ephemeral
    config.connectionProxyDictionary = [:]
    config.httpShouldSetCookies = false
    config.timeoutIntervalForResource = 3
    let session = URLSession(configuration: config, delegate: LocalOnly(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    var request = URLRequest(url: url, timeoutInterval: 2)
    request.httpMethod = "POST"
    request.httpBody = Data("{}".utf8)
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
    request.setValue(entry.csrfToken, forHTTPHeaderField: "X-Codeium-Csrf-Token")
    do {
      let (bytes, response) = try await session.bytes(for: request)
      guard (response as? HTTPURLResponse)?.statusCode == 200,
        response.expectedContentLength <= 131072
      else { return nil }
      var data = Data()
      for try await byte in bytes {
        guard data.count < 131072 else { return nil }
        data.append(byte)
      }
      return data
    } catch { return nil }
  }

  private final class LocalOnly: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _ session: URLSession, task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
      completionHandler(nil)
    }
  }

  static func decode(_ data: Data, now: Date) -> AgentQuotaAccount? {
    struct Summary: Decodable {
      struct Response: Decodable {
        struct Group: Decodable {
          struct Bucket: Decodable {
            let bucketId: String?
            let window: String?
            let remainingFraction: Double?
            let resetTime: String?
            let disabled: Bool?
          }
          let buckets: [Bucket]?
        }
        let groups: [Group]?
      }
      let response: Response
    }
    guard let groups = (try? JSONDecoder().decode(Summary.self, from: data))?.response.groups else {
      return nil
    }
    var windows: [AgentQuotaWindow] = []
    var seen = Set<String>()
    var canUseModelGroup = false
    for group in groups {
      var groupWindows: [AgentQuotaWindow] = []
      for bucket in group.buckets ?? [] {
        guard let id = bucket.bucketId, LocalQuotaLog.safeBucket(id), bucket.disabled != true,
          let fraction = bucket.remainingFraction, (0...1).contains(fraction)
        else { continue }
        let minutes: Int? =
          switch bucket.window {
          case "weekly": 10080
          case "5h": 300
          default: nil
          }
        let reset = LocalUsageValue.date(bucket.resetTime)
        guard bucket.resetTime == nil || reset != nil, seen.insert(id).inserted else { continue }
        groupWindows.append(
          .init(
            bucket: id, minutes: minutes, remaining: fraction * 100, reset: reset, observed: now))
      }
      if !groupWindows.isEmpty, groupWindows.count == group.buckets?.count,
        groupWindows.allSatisfy({ $0.remaining > 0 })
      {
        canUseModelGroup = true
      }
      windows += groupWindows.sorted {
        ($0.minutes ?? .max, $0.bucket) < ($1.minutes ?? .max, $1.bucket)
      }
    }
    guard !windows.isEmpty else { return nil }
    return .init(
      id: currentProfileID, identified: false, windows: windows,
      usageAllowed: canUseModelGroup ? true : nil)
  }
}
