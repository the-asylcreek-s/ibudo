import Foundation
import IbudoCore
import IbudoDiagnostics

public enum GitReconcileDiagnosticPhase: String, Sendable {
  case entered = "git.refresh.reconcile_entered"
  case awaitEntered = "git.refresh.reconcile_await_entered"
  case awaitReturned = "git.refresh.reconcile_await_returned"
  case superseded = "git.refresh.reconcile_superseded"
}

public enum GitReconcileAwait: String, Sendable {
  case removeRepository = "remove_repository"
  case installWatchIfNeeded = "install_watch_if_needed"
  case submitCatchUp = "submit_catch_up"
}

public enum GitWatchDiagnosticPhase: String, Sendable, CaseIterable {
  case subscriptionStarted = "git.watch.subscription_started"
  case subscriptionStopped = "git.watch.subscription_stopped"
  case subscriptionFailed = "git.watch.subscription_failed"
  case eventReceived = "git.watch.event_received"
  case rescanRequested = "git.watch.rescan_requested"
}

public struct GitWatchDiagnostic: Sendable {
  public let phase: GitWatchDiagnosticPhase
  public let repositoryID: GitRepositoryID
  public let generation: Int?
  public let signal: GitRepositoryWatchSignal?
  public let reason: String?
  public let diagnosticCode: String?
  public let startedAt: Date?
  public let endedAt: Date?

  public init(
    phase: GitWatchDiagnosticPhase,
    repositoryID: GitRepositoryID,
    generation: Int? = nil,
    signal: GitRepositoryWatchSignal? = nil,
    reason: String? = nil,
    diagnosticCode: String? = nil,
    startedAt: Date? = nil,
    endedAt: Date? = nil
  ) {
    self.phase = phase
    self.repositoryID = repositoryID
    self.generation = generation
    self.signal = signal
    self.reason = reason
    self.diagnosticCode = diagnosticCode
    self.startedAt = startedAt
    self.endedAt = endedAt
  }
}

public enum GitRefreshDiagnosticPhase: String, Sendable, CaseIterable {
  case requested = "git.refresh.requested"
  case coalesced = "git.refresh.coalesced"
  case started = "git.refresh.started"
  case cancelled = "git.refresh.cancelled"
  case completed = "git.refresh.completed"
  case failed = "git.refresh.failed"
  case staleDiscarded = "git.refresh.stale_discarded"
}

public struct GitRefreshDiagnostic: Sendable {
  public let phase: GitRefreshDiagnosticPhase
  public let repositoryID: GitRepositoryID
  public let effect: GitRepositoryRefreshEffect
  public let requestedSlices: Set<GitRepositoryRefreshSlice>?
  public let consumerReceipts: Set<GitRefreshConsumerReceipt>
  public let refreshGeneration: Int?
  public let requestID: GitRequestID?
  public let coalescedCount: Int?
  public let cacheHit: Bool?
  public let reason: String?
  public let diagnosticCode: String?
  public let operationFamily: GitOperationFamily?
  public let startedAt: Date
  public let endedAt: Date

  public init(
    phase: GitRefreshDiagnosticPhase,
    repositoryID: GitRepositoryID,
    effect: GitRepositoryRefreshEffect,
    requestedSlices: Set<GitRepositoryRefreshSlice>? = nil,
    consumerReceipts: Set<GitRefreshConsumerReceipt>,
    refreshGeneration: Int? = nil,
    requestID: GitRequestID? = nil,
    coalescedCount: Int? = nil,
    cacheHit: Bool? = nil,
    reason: String? = nil,
    diagnosticCode: String? = nil,
    operationFamily: GitOperationFamily? = nil,
    startedAt: Date = Date(),
    endedAt: Date = Date()
  ) {
    self.phase = phase
    self.repositoryID = repositoryID
    self.effect = effect
    self.requestedSlices = requestedSlices
    self.consumerReceipts = consumerReceipts
    self.refreshGeneration = refreshGeneration
    self.requestID = requestID
    self.coalescedCount = coalescedCount
    self.cacheHit = cacheHit
    self.reason = reason
    self.diagnosticCode = diagnosticCode
    self.operationFamily = operationFamily
    self.startedAt = startedAt
    self.endedAt = endedAt
  }
}

public enum GitRefreshFailureActivityKind: String, Sendable {
  case watcher
  case automaticRefresh = "automatic_refresh"
}

public struct GitRefreshFailureActivity: Sendable {
  public let kind: GitRefreshFailureActivityKind
  public let repositoryID: GitRepositoryID
  public let diagnosticCode: String
  public let consumerReceipts: Set<GitRefreshConsumerReceipt>

  public init(
    kind: GitRefreshFailureActivityKind,
    repositoryID: GitRepositoryID,
    diagnosticCode: String,
    consumerReceipts: Set<GitRefreshConsumerReceipt>
  ) {
    self.kind = kind
    self.repositoryID = repositoryID
    self.diagnosticCode = diagnosticCode
    self.consumerReceipts = consumerReceipts
  }
}

public actor GitRefreshDiagnostics {
  public typealias ActivityRecorder = @Sendable (GitRefreshFailureActivity) async -> Void

  private struct FailureKey: Hashable {
    let repositoryID: GitRepositoryID
    let diagnosticCode: String
  }

  private let traceRecorder: RuntimeTraceRecorder?
  private let recordActivity: ActivityRecorder
  private var failures: Set<FailureKey> = []

  public init(
    traceRecorder: RuntimeTraceRecorder? = nil,
    recordActivity: @escaping ActivityRecorder = { _ in }
  ) {
    self.traceRecorder = traceRecorder
    self.recordActivity = recordActivity
  }

  // Synchronous tracing preserves the coordinator's epoch checks and demand recording.
  public nonisolated func recordReconcile(
    phase: GitReconcileDiagnosticPhase,
    epoch: Int,
    currentEpoch: Int,
    operation: GitReconcileAwait? = nil,
    repositoryID: GitRepositoryID? = nil,
    demands: Set<GitRepositoryDemand>? = nil,
    allowsConsumerCatchUp: Bool? = nil
  ) {
    guard let traceRecorder else { return }
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "reconcile.epoch": .number(Double(epoch)),
      "reconcile.current_epoch": .number(Double(currentEpoch)),
    ]
    if let operation {
      attributes["reconcile.await"] = .string(operation.rawValue)
    }
    if let repositoryID {
      attributes["repository.identity"] = .string(Self.repositoryIdentity(repositoryID))
    }
    if let demands {
      attributes["repository.identities"] = .string(
        Set(demands.map { Self.repositoryIdentity($0.repositoryID) }).sorted().joined(separator: ",")
      )
      let receipts = demands.compactMap { demand -> String? in
        guard case .diffPane(let receipt) = demand.source else { return nil }
        return "\(Self.bounded(receipt.paneContentID.rawValue)):\(receipt.paneAcquisitionGeneration)"
      }
      attributes["diff_pane.receipts"] = .string(Set(receipts).sorted().joined(separator: ","))
    }
    if let allowsConsumerCatchUp {
      attributes["reconcile.allows_consumer_catch_up"] = .bool(allowsConsumerCatchUp)
    }
    traceRecorder.startSpan(
      name: phase.rawValue,
      category: .asyncService,
      attributes: attributes
    ).finish(status: phase == .superseded ? .cancelled : .succeeded)
  }

  public func recordWatch(_ diagnostic: GitWatchDiagnostic) {
    guard let traceRecorder else { return }
    let span = traceRecorder.startSpan(
      name: diagnostic.phase.rawValue,
      category: .asyncService,
      attributes: Self.watchAttributes(diagnostic)
    )
    span.finish(status: Self.status(for: diagnostic.phase))
  }

  public func recordRefresh(_ diagnostic: GitRefreshDiagnostic) {
    guard let traceRecorder else { return }
    let span = traceRecorder.startSpan(
      name: diagnostic.phase.rawValue,
      category: .asyncService,
      attributes: Self.refreshAttributes(diagnostic)
    )
    span.finish(status: Self.status(for: diagnostic.phase))
  }

  public func recordRefreshLifecycle(_ diagnostic: GitRefreshDiagnostic) async {
    recordRefresh(diagnostic)
    switch diagnostic.phase {
    case .completed:
      recordRefreshSuccess(repositoryID: diagnostic.repositoryID)
    case .failed where diagnostic.effect.triggers.isDisjoint(with: [.manual, .mutation]):
      await recordAutomaticFailure(
        GitRefreshFailureActivity(
          kind: .automaticRefresh,
          repositoryID: diagnostic.repositoryID,
          diagnosticCode: diagnostic.diagnosticCode ?? "git_refresh_failed",
          consumerReceipts: diagnostic.consumerReceipts
        )
      )
    default:
      break
    }
  }

  public func recordAutomaticFailure(_ activity: GitRefreshFailureActivity) async {
    let safeActivity = GitRefreshFailureActivity(
      kind: activity.kind,
      repositoryID: activity.repositoryID,
      diagnosticCode: Self.safeDiagnosticCode(activity.diagnosticCode),
      consumerReceipts: activity.consumerReceipts
    )
    let key = FailureKey(
      repositoryID: safeActivity.repositoryID,
      diagnosticCode: safeActivity.diagnosticCode
    )
    guard failures.insert(key).inserted else { return }
    await recordActivity(safeActivity)
  }

  public func recordRefreshSuccess(repositoryID: GitRepositoryID) {
    clear(repositoryID: repositoryID)
  }

  public func recordWatchRestart(repositoryID: GitRepositoryID) {
    clear(repositoryID: repositoryID)
  }

  @discardableResult
  public func recordFailure(
    repositoryID: GitRepositoryID,
    diagnosticCode: String
  ) -> Bool {
    failures.insert(
      FailureKey(
        repositoryID: repositoryID,
        diagnosticCode: Self.bounded(diagnosticCode)
      )
    ).inserted
  }

  public func clear(repositoryID: GitRepositoryID) {
    failures = failures.filter { $0.repositoryID != repositoryID }
  }

  private static func watchAttributes(
    _ diagnostic: GitWatchDiagnostic
  ) -> [String: RuntimeTraceAttributeValue] {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "repository.identity": .string(repositoryIdentity(diagnostic.repositoryID))
    ]
    if let generation = diagnostic.generation {
      attributes["watch.generation"] = .number(Double(generation))
    }
    if let signal = diagnostic.signal {
      attributes["watch.signal"] = .string(signalKind(signal))
    }
    if let reason = diagnostic.reason {
      attributes["reason"] = .string(bounded(reason))
    }
    if let diagnosticCode = diagnostic.diagnosticCode {
      attributes["diagnostic.code"] = .string(bounded(diagnosticCode))
    }
    if let startedAt = diagnostic.startedAt, let endedAt = diagnostic.endedAt {
      attributes["duration.ms"] = .number(
        Double(max(0, Int((endedAt.timeIntervalSince(startedAt) * 1_000).rounded())))
      )
    }
    return attributes
  }

  private static func refreshAttributes(
    _ diagnostic: GitRefreshDiagnostic
  ) -> [String: RuntimeTraceAttributeValue] {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "repository.identity": .string(repositoryIdentity(diagnostic.repositoryID)),
      "refresh.trigger": .string(
        diagnostic.effect.triggers.map(\.rawValue).sorted().joined(separator: ",")
      ),
      "refresh.slices": .string(
        (diagnostic.requestedSlices ?? diagnostic.effect.repositorySlices)
          .map(\.rawValue).sorted().joined(separator: ",")
      ),
      "refresh.invalidates_active_diffs": .bool(diagnostic.effect.invalidatesActiveDiffs),
      "consumer.count": .number(Double(diagnostic.consumerReceipts.count)),
      "duration.ms": .number(
        Double(
          max(
            0,
            Int(
              (diagnostic.endedAt.timeIntervalSince(diagnostic.startedAt) * 1_000)
                .rounded()
            )
          )
        )
      ),
    ]
    if let refreshGeneration = diagnostic.refreshGeneration {
      attributes["refresh.generation"] = .number(Double(refreshGeneration))
    }
    if let requestID = diagnostic.requestID {
      attributes["request.id"] = .string(bounded(requestID.rawValue))
    }
    if diagnostic.effect.operationIDs.count == 1,
      let operationID = diagnostic.effect.operationIDs.first
    {
      attributes["operation.id"] = .string(bounded(operationID.rawValue))
    }
    if let operationFamily = diagnostic.operationFamily {
      attributes["operation.family"] = .string(operationFamily.rawValue)
    }
    if let coalescedCount = diagnostic.coalescedCount {
      attributes["coalesced.count"] = .number(Double(max(0, coalescedCount)))
    }
    if let cacheHit = diagnostic.cacheHit {
      attributes["cache.state"] = .string(cacheHit ? "hit" : "miss")
    }
    if let reason = diagnostic.reason {
      attributes["reason"] = .string(bounded(reason))
    }
    if let diagnosticCode = diagnostic.diagnosticCode {
      attributes["diagnostic.code"] = .string(bounded(diagnosticCode))
    }
    addConsumerAttributes(diagnostic.consumerReceipts, to: &attributes)
    return attributes
  }

  private static func addConsumerAttributes(
    _ receipts: Set<GitRefreshConsumerReceipt>,
    to attributes: inout [String: RuntimeTraceAttributeValue]
  ) {
    let sidebarReceipts = receipts.compactMap { receipt -> GitSidebarRefreshReceipt? in
      guard case .sidebar(let sidebar) = receipt else { return nil }
      return sidebar
    }.sorted { $0.workspaceTabID.rawValue < $1.workspaceTabID.rawValue }
    if let sidebar = sidebarReceipts.first {
      attributes["workspace.id"] = .string(bounded(sidebar.workspaceID.rawValue))
      attributes["workspace_tab.id"] = .string(bounded(sidebar.workspaceTabID.rawValue))
      attributes["source_pane.id"] = .string(bounded(sidebar.sourcePaneContentID.rawValue))
      attributes["context.generation"] = .number(Double(sidebar.resolvedContextGeneration))
      if sidebar.repositoryID.endpoint == .local, let generation = sidebar.terminalProviderGeneration {
        attributes["terminal_provider.generation"] = .number(Double(generation))
      }
    }
    let diffReceipts = receipts.compactMap {
      receipt -> GitDiffPaneRefreshReceipt? in
      guard case .diffPane(let changes) = receipt else { return nil }
      return changes
    }.sorted { $0.paneContentID.rawValue < $1.paneContentID.rawValue }
    if let changes = diffReceipts.first {
      attributes["diff_pane.id"] = .string(bounded(changes.paneContentID.rawValue))
      attributes["pane.generation"] = .number(Double(changes.paneAcquisitionGeneration))
      attributes["diff.source"] = .string(changes.capturedSourceIdentity.diagnosticName)
    }
  }

  private static func status(for phase: GitWatchDiagnosticPhase) -> RuntimeTraceStatus {
    phase == .subscriptionFailed ? .failed : .succeeded
  }

  private static func status(for phase: GitRefreshDiagnosticPhase) -> RuntimeTraceStatus {
    switch phase {
    case .failed:
      .failed
    case .cancelled, .staleDiscarded:
      .cancelled
    case .requested, .coalesced, .started, .completed:
      .succeeded
    }
  }

  private static func repositoryIdentity(_ repositoryID: GitRepositoryID) -> String {
    let hash = repositoryID.root.utf8.reduce(UInt64(14_695_981_039_346_656_037)) { value, byte in
      (value ^ UInt64(byte)) &* 1_099_511_628_211
    }
    return String(hash, radix: 16)
  }

  private static func bounded(_ value: String) -> String {
    String(value.prefix(160))
  }

  private static func safeDiagnosticCode(_ value: String) -> String {
    guard !value.isEmpty, value.count <= 80,
      value.unicodeScalars.allSatisfy({
        CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789_.-")
          .contains($0)
      })
    else {
      return "git_refresh_failed"
    }
    return value
  }

  private static func signalKind(_ signal: GitRepositoryWatchSignal) -> String {
    switch signal {
    case .worktreeContent(let event, _): "worktree_\(event.rawValue)"
    case .indexReplacement: "index_replacement"
    case .headReplacement: "head_replacement"
    case .refsChanged: "refs_changed"
    case .packedRefsChanged: "packed_refs_changed"
    case .configChanged: "config_changed"
    case .stashRefChanged: "stash_ref_changed"
    case .rootChanged: "root_changed"
    case .droppedDetail: "dropped_detail"
    case .unknown: "unknown"
    case .unclassifiable: "unclassifiable"
    case .streamFinished: "stream_finished"
    case .failure: "failure"
    }
  }
}
