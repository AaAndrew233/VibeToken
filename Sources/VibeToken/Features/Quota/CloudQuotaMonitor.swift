import CloudQuotaKit
import Foundation
import Observation

@MainActor @Observable
final class CloudQuotaMonitor {
  enum Reading {
    case pending
    case ready(CloudReport)
    case failed(CloudQuotaFailure)
  }

  private(set) var colab = Reading.pending
  private(set) var gemini = Reading.pending
  private(set) var month: String?
  @ObservationIgnored private var tasks: [CloudService: Task<Void, Never>] = [:]
  @ObservationIgnored private var lastAttempt: [CloudService: ContinuousClock.Instant] = [:]
  @ObservationIgnored private var poll: Task<Void, Never>?
  @ObservationIgnored private let read:
    @Sendable (CloudService, String?) async throws -> CloudReport

  init(
    read: @escaping @Sendable (CloudService, String?) async throws -> CloudReport = CloudQuotaCLI
      .read
  ) {
    self.read = read
  }

  func start() {
    guard poll == nil else { return }
    refresh(.colab)
    refresh(.gemini)
    poll = Task { [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(480)) } catch { return }
        self?.refresh(.colab)
        self?.refresh(.gemini)
      }
    }
  }

  func stop() {
    poll?.cancel()
    poll = nil
    for task in tasks.values { task.cancel() }
    tasks.removeAll()
    lastAttempt.removeAll()
  }

  func selectMonth(_ selection: String?) {
    guard month != selection, selection.map(CloudReport.validMonth) ?? true else { return }
    month = selection
    gemini = .pending
    refresh(.gemini, force: true)
  }

  @discardableResult
  func refresh(_ service: CloudService, force: Bool = false) -> Task<Void, Never>? {
    if let task = tasks[service] { return task }
    // A file watcher can fire repeatedly. Coalesce bursts of local ledger refreshes.
    let minimum: Duration = service == .colab ? .seconds(480) : .seconds(5)
    if !force, let previous = lastAttempt[service], previous.duration(to: .now) < minimum {
      return nil
    }
    lastAttempt[service] = .now
    let selected = service == .gemini ? month : nil
    let task = Task { [weak self, read] in
      let next: Reading
      do { next = .ready(try await read(service, selected)) } catch {
        next = .failed(error as? CloudQuotaFailure ?? .unavailable)
      }
      guard !Task.isCancelled, let self else { return }
      tasks[service] = nil
      if service == .gemini && selected != month {
        refresh(.gemini, force: true)
        return
      }
      if service == .colab { colab = next } else { gemini = next }
    }
    tasks[service] = task
    return task
  }
}
