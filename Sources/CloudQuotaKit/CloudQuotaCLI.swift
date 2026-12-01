import Foundation

#if os(Windows)
  import WinSDK
#elseif canImport(Darwin)
  import Darwin
#else
  import Glibc
#endif

public enum CloudQuotaCLI {
  public static func read(_ service: CloudService, month: String? = nil) async throws -> CloudReport
  {
    if let month, service != .gemini || !CloudReport.validMonth(month) {
      throw CloudQuotaFailure.invalidData
    }
    guard let executable = locate(service) else { throw CloudQuotaFailure.missingCLI }
    let args =
      service == .colab
      ? ["usage-all", "--json"] : ["usage", "--json"] + (month.map { [$0] } ?? [])
    return try await Task.detached(priority: .utility) {
      let (data, status) = try run(executable, args, timeout: service.timeout)
      if status != 0 {
        // colab-use reports an empty installation as structured JSON with a nonzero exit code.
        struct Header: Decodable { let error: String? }
        if (try? JSONDecoder().decode(Header.self, from: data))?.error == "no_profiles" {
          throw CloudQuotaFailure.noProfiles
        }
        throw CloudQuotaFailure.unavailable
      }
      return try CloudReport.decode(data, service: service, month: month)
    }.value
  }

  static func locate(
    _ service: CloudService, environment: [String: String] = ProcessInfo.processInfo.environment,
    home: URL = FileManager.default.homeDirectoryForCurrentUser
  ) -> URL? {
    #if os(Windows)
      let separator: Character = ";"
      let names = [
        service.executable + ".exe", service.executable + ".cmd", service.executable + ".bat",
      ]
      let path = environment.first { $0.key.lowercased() == "path" }?.value ?? ""
    #else
      let separator: Character = ":"
      let names = [service.executable]
      let path = environment["PATH"] ?? ""
    #endif
    let directories =
      path.split(separator: separator).map(String.init).filter { ($0 as NSString).isAbsolutePath }
      .map { URL(fileURLWithPath: $0, isDirectory: true) } + [
        home.appendingPathComponent(".local/bin")
      ]
    for dir in directories {
      for name in names {
        let file = dir.appendingPathComponent(name)
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory),
          !isDirectory.boolValue,
          FileManager.default.isExecutableFile(atPath: file.path)
        {
          return file
        }
      }
    }
    return nil
  }

  // Drain stdout incrementally; neither stderr nor the unfiltered report goes to disk or logs.
  static func run(_ file: URL, _ arguments: [String], timeout: TimeInterval) throws -> (Data, Int32)
  {
    let process = Process()
    process.executableURL = file
    process.arguments = arguments
    #if os(Windows)
      if ["cmd", "bat"].contains(file.pathExtension.lowercased()) {
        guard let root = ProcessInfo.processInfo.environment["SystemRoot"],
          file.path.rangeOfCharacter(from: CharacterSet(charactersIn: "%!&|<>()^\"\r\n")) == nil
        else { throw CloudQuotaFailure.unavailable }
        // Only the fixed CLI verbs, flags and a validated month can enter this command.
        process.executableURL = URL(fileURLWithPath: root).appendingPathComponent(
          "System32/cmd.exe")
        var environment = ProcessInfo.processInfo.environment
        environment["VIBETOKEN_MONITOR_CLI"] = "\"\(file.path)\""
        process.environment = environment
        process.arguments = ["/d", "/v:off", "/c", "call", "%VIBETOKEN_MONITOR_CLI%"] + arguments
      }
    #endif
    let pipe = Pipe()
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    let reader = pipe.fileHandleForReading
    defer {
      try? reader.close()
      try? pipe.fileHandleForWriting.close()
    }
    do { try process.run() } catch { throw CloudQuotaFailure.unavailable }
    try? pipe.fileHandleForWriting.close()
    defer {
      if process.isRunning {
        #if os(Windows)
          process.terminate()
        #else
          _ = kill(process.processIdentifier, SIGKILL)
        #endif
      }
    }
    #if !os(Windows)
      let fd = reader.fileDescriptor
      guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw CloudQuotaFailure.unavailable }
    #endif
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    var data = Data()
    var eof = false
    var buffer = [UInt8](repeating: 0, count: 8192)
    while ProcessInfo.processInfo.systemUptime < deadline {
      if !eof {
        #if os(Windows)
          var available: DWORD = 0
          if !PeekNamedPipe(reader._handle, nil, 0, nil, &available, nil) {
            guard GetLastError() == ERROR_BROKEN_PIPE else { throw CloudQuotaFailure.unavailable }
            eof = true
          } else if available > 0 {
            let chunk = try reader.read(upToCount: min(Int(available), buffer.count)) ?? Data()
            data.append(chunk)
            eof = chunk.isEmpty
          }
        #else
          let count = buffer.withUnsafeMutableBytes { bytes in
            #if canImport(Darwin)
              Darwin.read(fd, bytes.baseAddress, bytes.count)
            #else
              Glibc.read(fd, bytes.baseAddress, bytes.count)
            #endif
          }
          if count > 0 {
            data.append(contentsOf: buffer.prefix(count))
          } else if count == 0 {
            eof = true
          } else if errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR {
            throw CloudQuotaFailure.unavailable
          }
        #endif
      }
      guard data.count <= 512 * 1024 else { throw CloudQuotaFailure.invalidData }
      if eof && !process.isRunning { return (data, process.terminationStatus) }
      Thread.sleep(forTimeInterval: 0.01)
    }
    throw CloudQuotaFailure.timeout
  }
}
