public import Foundation
public import Observation

/// One Health run at a time for the open store. A trigger during a run gives one more run after
/// it; closing the store cancels its run between two objects, and a trigger for the next store
/// that came meanwhile gets its run once the cancelled one has stopped.
@MainActor @Observable public final class HealthRuns {
  @ObservationIgnored private let writer: any HealthWriting
  @ObservationIgnored private let now: @Sendable () -> Date
  @ObservationIgnored private var running: (store: AccountStore, task: Task<Void, Never>)?
  @ObservationIgnored private var next: (store: AccountStore, owner: String, imports: Bool)?
  /// How far the history being sent is; nil when no run sends it.
  public private(set) var sending: HealthProgress?
  /// A run imported weigh-ins or steps: the sync sends them.
  @ObservationIgnored public var imported: (@MainActor () -> Void)?

  public init(writer: any HealthWriting, now: @escaping @Sendable () -> Date = { Date() }) {
    self.writer = writer
    self.now = now
  }

  /// A run for `store`, whose `ownerOf` is `owner`, now or once the run going has stopped;
  /// `imports` after a landed sync. A waiting run keeps the import a trigger before it asked.
  public func trigger(store: AccountStore, owner: String, imports: Bool = false) {
    guard running == nil else {
      let asked = next.map { $0.store === store && $0.imports } ?? false
      next = (store, owner, imports || asked)
      return
    }
    start(store, owner, imports)
  }

  /// The store closed: its run stops between two objects, and no run waits for it.
  public func cancel() {
    running?.task.cancel()
    next = nil
  }

  /// Returns once no run is going nor waiting.
  public func idle() async {
    while let task = running?.task { await task.value }
  }

  private func start(_ store: AccountStore, _ owner: String, _ imports: Bool) {
    let writer = writer
    let now = now
    let task = Task { [weak self] in
      let count = await runHealth(
        store: store, writer: writer, owner: owner, now: now(), imports: imports,
        progress: { [weak self] in self?.sending = $0 })
      if count > 0, !Task.isCancelled { self?.imported?() }
      self?.ended()
    }
    running = (store, task)
  }

  private func ended() {
    running = nil
    sending = nil
    guard let next else { return }
    self.next = nil
    start(next.store, next.owner, next.imports)
  }
}
