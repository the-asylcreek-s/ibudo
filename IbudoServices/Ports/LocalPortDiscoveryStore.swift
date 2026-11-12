import Foundation
import IbudoCore
import IbudoDiagnostics

public protocol LocalPortScanning: Sendable {
  func scan(requestID: LocalPortRequestID?, generation: Int) async -> LocalPortSnapshot
}

extension LocalPortScanner: LocalPortScanning {}

public enum LocalPortRefreshOutcomeKind: Sendable, Equatable {
  case completed
  case coalesced
  case cancelled
  case stale
}

public struct LocalPortRefreshOutcome: Sendable, Equatable {
  public let kind: LocalPortRefreshOutcomeKind
  public let request: LocalPortRefreshRequest
  public let scannerSnapshot: LocalPortSnapshot
  public let snapshot: LocalPortSnapshot

  public init(
    kind: LocalPortRefreshOutcomeKind,
    request: LocalPortRefreshRequest,
    scannerSnapshot: LocalPortSnapshot,
    snapshot: LocalPortSnapshot
  ) {
    self.kind = kind
    self.request = request
    self.scannerSnapshot = scannerSnapshot
    self.snapshot = snapshot
  }
}

public struct LocalPortPendingRefresh: Sendable, Equatable {
  public let request: LocalPortRefreshRequest
  public let coalescedRefreshCount: Int
  public let latestCoalescedReason: LocalPortRefreshReason?
  public let latestCoalescedContext: LocalPortRequestContext?

  public init(
    request: LocalPortRefreshRequest,
    coalescedRefreshCount: Int = 0,
    latestCoalescedReason: LocalPortRefreshReason? = nil,
    latestCoalescedContext: LocalPortRequestContext? = nil
  ) {
    self.request = request
    self.coalescedRefreshCount = coalescedRefreshCount
    self.latestCoalescedReason = latestCoalescedReason
    self.latestCoalescedContext = latestCoalescedContext
  }
}

public actor LocalPortDiscoveryStore {
  public typealias Clock = @Sendable () -> Date
  public typealias RequestIDGenerator = @Sendable () -> LocalPortRequestID

  private struct WaitingRefresh: Sendable {
    let kind: LocalPortRefreshOutcomeKind
    let continuation: CheckedContinuation<LocalPortRefreshOutcome, Never>
  }

  private struct PendingScan: Sendable {
    let request: LocalPortRefreshRequest
    let task: Task<Void, Never>
    let span: RuntimeTraceSpan?
    var waiters: [WaitingRefresh]
    var coalescedRefreshCount: Int
    var latestCoalescedReason: LocalPortRefreshReason?
    var latestCoalescedContext: LocalPortRequestContext?
  }

  private let scanner: any LocalPortScanning
  private let traceRecorder: AsyncServiceTraceRecorder?
  private let diagnostics: LocalPortDiagnostics?
  private let requestIDGenerator: RequestIDGenerator
  private let now: Clock
  private var currentSnapshot: LocalPortSnapshot?
  private var acceptedSnapshot: LocalPortSnapshot?
  private var generation = 0
  private var pending: PendingScan?

  public init(
    scanner: any LocalPortScanning = LocalPortScanner(),
    traceRecorder: AsyncServiceTraceRecorder? = nil,
    diagnostics: LocalPortDiagnostics? = nil,
    requestIDGenerator: @escaping RequestIDGenerator = { LocalPortRequestID(UUID().uuidString) },
    now: @escaping Clock = Date.init
  ) {
    self.scanner = scanner
    self.traceRecorder = traceRecorder
    self.diagnostics = diagnostics
    self.requestIDGenerator = requestIDGenerator
    self.now = now
  }

  public func refresh(
    reason: LocalPortRefreshReason,
    context: LocalPortRequestContext = LocalPortRequestContext(),
    force: Bool = false
  ) async -> LocalPortRefreshOutcome {
    await withCheckedContinuation { continuation in
      enqueueRefresh(reason: reason, context: context, force: force, continuation: continuation)
    }
  }

  public func snapshot() -> LocalPortSnapshot? {
    currentSnapshot
  }

  public func lastAcceptedSnapshot() -> LocalPortSnapshot? {
    acceptedSnapshot
  }

  public func status() -> LocalPortScanStatus {
    pending == nil ? currentSnapshot?.status ?? .idle : .refreshing
  }

  public func pendingRefresh() -> LocalPortPendingRefresh? {
    pending.map {
      LocalPortPendingRefresh(
        request: $0.request,
        coalescedRefreshCount: $0.coalescedRefreshCount,
        latestCoalescedReason: $0.latestCoalescedReason,
        latestCoalescedContext: $0.latestCoalescedContext
      )
    }
  }

  public func completeForTesting(_ snapshot: LocalPortSnapshot) -> LocalPortRefreshOutcome {
    complete(snapshot)
  }

  private func enqueueRefresh(
    reason: LocalPortRefreshReason,
    context: LocalPortRequestContext,
    force: Bool,
    continuation: CheckedContinuation<LocalPortRefreshOutcome, Never>
  ) {
    if var active = pending {
      if force {
        cancel(active)
      } else {
        active.coalescedRefreshCount += 1
        active.latestCoalescedReason = reason
        active.latestCoalescedContext = context
        active.waiters.append(WaitingRefresh(kind: .coalesced, continuation: continuation))
        pending = active
        return
      }
    }

    generation += 1
    let request = LocalPortRefreshRequest(
      requestID: requestIDGenerator(),
      refreshGeneration: generation,
      requestedAt: now(),
      reason: reason,
      context: context
    )
    let span = diagnostics?.startRefreshSpan(request: request)
    let task = Task {
      let snapshot = await scanner.scan(
        requestID: request.requestID, generation: request.refreshGeneration)
      self.finishScannerTask(snapshot)
    }
    pending = PendingScan(
      request: request,
      task: task,
      span: span,
      waiters: [WaitingRefresh(kind: .completed, continuation: continuation)],
      coalescedRefreshCount: 0,
      latestCoalescedReason: nil,
      latestCoalescedContext: nil
    )
  }

  private func finishScannerTask(_ snapshot: LocalPortSnapshot) {
    _ = complete(snapshot)
  }

  private func complete(_ scannerSnapshot: LocalPortSnapshot) -> LocalPortRefreshOutcome {
    guard let active = pending else {
      return staleOutcome(
        request: request(from: scannerSnapshot),
        scannerSnapshot: scannerSnapshot,
        reason: "refresh_not_pending"
      )
    }

    guard active.request.requestID == scannerSnapshot.requestID,
      active.request.refreshGeneration == scannerSnapshot.generation,
      generation == scannerSnapshot.generation
    else {
      return staleOutcome(
        request: request(from: scannerSnapshot),
        scannerSnapshot: scannerSnapshot,
        reason: "generation_mismatch"
      )
    }

    pending = nil
    diagnostics?.recordSnapshotDiagnostics(
      scannerSnapshot.diagnostics,
      span: active.span ?? NoopRuntimeTraceSpan.shared,
      commandLabel: commandLabel(for: scannerSnapshot),
      timeout: LocalPortScanner.defaultTimeout,
      processCount: processCount(in: scannerSnapshot)
    )
    let published = publishedSnapshot(from: scannerSnapshot)
    if isAcceptedSnapshot(scannerSnapshot) {
      acceptedSnapshot = scannerSnapshot
    }
    currentSnapshot = published
    if let span = active.span {
      diagnostics?.finishRefreshSpan(span, snapshot: scannerSnapshot)
    }

    let completed = LocalPortRefreshOutcome(
      kind: .completed,
      request: active.request,
      scannerSnapshot: scannerSnapshot,
      snapshot: published
    )
    active.waiters.forEach { waiter in
      waiter.continuation.resume(
        returning: LocalPortRefreshOutcome(
          kind: waiter.kind,
          request: active.request,
          scannerSnapshot: scannerSnapshot,
          snapshot: published
        )
      )
    }
    return completed
  }

  private func cancel(_ active: PendingScan) {
    pending = nil
    active.task.cancel()
    let scannerSnapshot = LocalPortSnapshot(
      requestID: active.request.requestID,
      generation: active.request.refreshGeneration,
      status: .cancelled,
      scannedAt: now(),
      diagnostics: [LocalPortDiagnostic(code: .portsScanCancelled, message: "cancelled")]
    )
    if let span = active.span {
      diagnostics?.recordSnapshotDiagnostics(
        scannerSnapshot.diagnostics, span: span, commandLabel: commandLabel(for: scannerSnapshot))
      diagnostics?.finishRefreshSpan(span, snapshot: scannerSnapshot)
    }
    let snapshot = publishedSnapshot(from: scannerSnapshot)
    active.waiters.forEach { waiter in
      waiter.continuation.resume(
        returning: LocalPortRefreshOutcome(
          kind: .cancelled,
          request: active.request,
          scannerSnapshot: scannerSnapshot,
          snapshot: snapshot
        )
      )
    }
  }

  private func staleOutcome(
    request: LocalPortRefreshRequest,
    scannerSnapshot: LocalPortSnapshot,
    reason: String
  ) -> LocalPortRefreshOutcome {
    let span = diagnostics?.startRefreshSpan(request: request)
    if let span {
      diagnostics?.recordStaleResultDiscarded(span: span, reason: reason)
      span.cancel()
    }
    if let traceRecorder {
      let serviceSpan = traceRecorder.startServiceSpan(
        name: "ports.scan.refresh",
        taskID: request.requestID.rawValue
      )
      traceRecorder.recordStaleResultDiscarded(span: serviceSpan, reason: reason)
      serviceSpan.finish(status: .cancelled)
    }
    let snapshot = currentSnapshot ?? scannerSnapshot
    return LocalPortRefreshOutcome(
      kind: .stale, request: request, scannerSnapshot: scannerSnapshot, snapshot: snapshot)
  }

  private func publishedSnapshot(from scannerSnapshot: LocalPortSnapshot) -> LocalPortSnapshot {
    switch scannerSnapshot.status {
    case .ready, .empty, .partial:
      return scannerSnapshot
    case .failed, .cancelled, .unavailable:
      guard let acceptedSnapshot else {
        return scannerSnapshot
      }
      return LocalPortSnapshot(
        requestID: scannerSnapshot.requestID,
        generation: scannerSnapshot.generation,
        status: scannerSnapshot.status,
        scannedAt: scannerSnapshot.scannedAt,
        listeners: acceptedSnapshot.listeners,
        freshness: acceptedSnapshot.freshness,
        diagnostics: scannerSnapshot.diagnostics,
        host: acceptedSnapshot.host
      )
    case .idle, .refreshing:
      return scannerSnapshot
    }
  }

  private func isAcceptedSnapshot(_ snapshot: LocalPortSnapshot) -> Bool {
    switch snapshot.status {
    case .ready, .empty, .partial:
      return true
    case .idle, .refreshing, .failed, .cancelled, .unavailable:
      return false
    }
  }

  private func request(from snapshot: LocalPortSnapshot) -> LocalPortRefreshRequest {
    LocalPortRefreshRequest(
      requestID: snapshot.requestID ?? LocalPortRequestID("unknown"),
      refreshGeneration: snapshot.generation,
      requestedAt: snapshot.scannedAt ?? now(),
      reason: .manual
    )
  }

  private func commandLabel(for snapshot: LocalPortSnapshot) -> String? {
    if snapshot.diagnostics.contains(where: { $0.code == .portsMetadataPartial }) {
      return "ps"
    }
    if snapshot.diagnostics.isEmpty {
      return nil
    }
    return "lsof"
  }

  private func processCount(in snapshot: LocalPortSnapshot) -> Int {
    Set(snapshot.listeners.compactMap(\.process.pid)).count
  }
}

private enum NoopRuntimeTraceSpan {
  static let shared = RuntimeTraceRecorder(lineSink: { _ in })
    .startSpan(name: "ports.scan.refresh", category: .asyncService)
}
