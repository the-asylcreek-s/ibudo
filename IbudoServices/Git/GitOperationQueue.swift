import Foundation
import IbudoCore

public enum GitCommandStartedDisposition: Sendable, Codable, Equatable {
  case succeeded
  case failed(GitContractError)
}

public struct GitOperationCompletion: Sendable, Codable, Equatable {
  public let refreshDomains: Set<GitOperationRefreshDomain>
  public let commandStartedDisposition: GitCommandStartedDisposition?
  public let commandStartObserved: Bool?
  public let outcomeUncertain: Bool

  public init(
    refreshDomains: Set<GitOperationRefreshDomain> = [],
    commandStartedDisposition: GitCommandStartedDisposition? = nil,
    commandStartObserved: Bool? = nil,
    outcomeUncertain: Bool = false
  ) {
    self.refreshDomains = refreshDomains
    self.commandStartedDisposition = commandStartedDisposition
    self.commandStartObserved = commandStartObserved
    self.outcomeUncertain = outcomeUncertain
  }
}

public struct GitOperationRequest: Sendable, Codable, Equatable {
  public let operationID: GitOperationID
  public let family: GitOperationFamily
  public let repositoryID: GitRepositoryID
  public let repoRoot: String
  public let requestID: GitRequestID?
  public let retrySuitability: GitRetrySuitability

  public init(
    operationID: GitOperationID,
    family: GitOperationFamily,
    repoRoot: String,
    repositoryID: GitRepositoryID? = nil,
    requestID: GitRequestID? = nil,
    retrySuitability: GitRetrySuitability = .notRetryable
  ) {
    self.operationID = operationID
    self.family = family
    self.repositoryID = repositoryID ?? GitRepositoryID(root: repoRoot)
    self.repoRoot = self.repositoryID.root
    self.requestID = requestID
    self.retrySuitability = retrySuitability
  }
  private enum CodingKeys: String, CodingKey {
    case operationID, family, repoRoot, repositoryID, requestID, retrySuitability
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      operationID: try values.decode(GitOperationID.self, forKey: .operationID),
      family: try values.decode(GitOperationFamily.self, forKey: .family),
      repoRoot: try values.decode(String.self, forKey: .repoRoot),
      repositoryID: try values.decodeIfPresent(GitRepositoryID.self, forKey: .repositoryID),
      requestID: try values.decodeIfPresent(GitRequestID.self, forKey: .requestID),
      retrySuitability: try values.decode(GitRetrySuitability.self, forKey: .retrySuitability)
    )
  }

}

public struct GitOperationContext: Sendable, Equatable {
  public let request: GitOperationRequest
  public let pendingOperation: GitPendingOperation

  public init(request: GitOperationRequest, pendingOperation: GitPendingOperation) {
    self.request = request
    self.pendingOperation = pendingOperation
  }
}

public actor GitOperationQueue {
  public typealias Clock = @Sendable () -> Date
  public typealias Operation =
    @Sendable (GitOperationContext) async throws -> GitOperationCompletion

  public typealias OperationScope =
    @Sendable (GitOperationContext, @escaping Operation) async throws -> GitOperationCompletion

  private struct RepoTail {
    let token: UUID
    let task: Task<Void, Never>
  }

  private var isClosed = false
  private var executions: [GitOperationID: OperationCancellationController] = [:]
  private var disconnected: Set<GitOperationID> = []
  private var pendingByID: [GitOperationID: GitPendingOperation] = [:]
  private var repoTails: [GitRepositoryID: RepoTail] = [:]
  private let repositoryStore: GitRepositoryStore?
  private let clock: Clock
  private let operationScope: OperationScope?
  private let beforeStartGateOpen: @Sendable () async -> Void

  public init(
    repositoryStore: GitRepositoryStore? = nil,
    clock: @escaping Clock = { Date() },
    beforeStartGateOpen: @escaping @Sendable () async -> Void = {},
    operationScope: OperationScope? = nil
  ) {
    self.repositoryStore = repositoryStore
    self.clock = clock
    self.beforeStartGateOpen = beforeStartGateOpen
    self.operationScope = operationScope
  }

  public func enqueue(
    _ request: GitOperationRequest,
    operation: @escaping Operation
  ) async throws -> GitOperationCompletion {
    let cancellation = OperationCancellationController()
    return try await withTaskCancellationHandler {
      try await enqueue(request, cancellation: cancellation, operation: operation)
    } onCancel: {
      cancellation.cancel()
    }
  }

  private func enqueue(
    _ request: GitOperationRequest,
    cancellation: OperationCancellationController,
    operation: @escaping Operation
  ) async throws -> GitOperationCompletion {
    if isClosed || cancellation.isCancelled {
      throw GitErrorClassifier.operationFailure(CancellationError(), request: request)
    }
    if pendingByID[request.operationID] != nil {
      throw GitErrorClassifier.operationBusy(
        repoRoot: request.repoRoot,
        operationFamily: request.family,
        message: "A Git operation with this identifier is already active."
      )
    }

    let pending = GitPendingOperation(
      id: request.operationID,
      family: request.family,
      requestID: request.requestID,
      repoRoot: request.repoRoot,
      repositoryID: request.repositoryID,
      startedAt: clock(),
      retrySuitability: request.retrySuitability
    )
    pendingByID[pending.id] = pending
    let previousTail = repoTails[request.repositoryID]?.task
    let context = GitOperationContext(request: request, pendingOperation: pending)
    let startGate = OperationStartGate()
    let execution = Task {
      await startGate.wait()
      await previousTail?.value
      try Task.checkCancellation()
      if let operationScope { return try await operationScope(context, operation) }
      return try await operation(context)
    }
    cancellation.register(execution)
    executions[pending.id] = cancellation
    let tailToken = UUID()
    let tailTask = Task {
      _ = try? await execution.value
    }
    repoTails[request.repositoryID] = RepoTail(token: tailToken, task: tailTask)

    if let repositoryStore {
      await repositoryStore.recordPendingOperation(pending)
    }
    await beforeStartGateOpen()
    await startGate.open()

    do {
      let completion = try await execution.value
      await finishPendingOperation(
        pending, repositoryID: request.repositoryID, tailToken: tailToken)
      return completion
    } catch {
      let isDisconnected = disconnected.contains(pending.id)
      await finishPendingOperation(
        pending, repositoryID: request.repositoryID, tailToken: tailToken)
      let failure =
        error as? GitContractError ?? GitErrorClassifier.operationFailure(error, request: request)
      // Only what changed nothing throws `.cancelled`: a command that reached Git returns its outcome.
      if failure.code == .cancelled, isDisconnected {
        throw GitErrorClassifier.connectionDropped(
          repoRoot: request.repoRoot, family: request.family)
      }
      throw failure
    }
  }

  /// The server is gone. Cancels what is queued or running, and says so to what had not reached Git.
  /// The queue stays open.
  public func dropConnection() {
    disconnected.formUnion(executions.keys)
    for execution in executions.values { execution.cancel() }
  }

  public func close() {
    isClosed = true
    dropConnection()
  }

  public func pendingOperations(repoRoot: String? = nil) -> [GitPendingOperation] {
    let operations = pendingByID.values.sorted {
      ($0.startedAt ?? .distantPast, $0.id.rawValue) < (
        $1.startedAt ?? .distantPast, $1.id.rawValue
      )
    }
    guard let repoRoot else { return operations }
    return operations.filter { $0.repositoryID == GitRepositoryID(root: repoRoot) }
  }

  public func pendingOperations(repositoryID: GitRepositoryID) -> [GitPendingOperation] {
    pendingOperations().filter { $0.repositoryID == repositoryID }
  }

  private func finishPendingOperation(
    _ operation: GitPendingOperation,
    repositoryID: GitRepositoryID,
    tailToken: UUID
  ) async {
    if operation.repoRoot != nil, let repositoryStore {
      await repositoryStore.clearPendingOperation(operation)
    }
    pendingByID[operation.id] = nil
    executions[operation.id] = nil
    disconnected.remove(operation.id)
    clearRepoTail(repositoryID: repositoryID, token: tailToken)
  }

  private func clearRepoTail(repositoryID: GitRepositoryID, token: UUID) {
    guard repoTails[repositoryID]?.token == token else { return }
    repoTails[repositoryID] = nil
  }
}

private final class OperationCancellationController: @unchecked Sendable {
  private let lock = NSLock()
  private var execution: Task<GitOperationCompletion, any Error>?
  private var cancelled = false

  var isCancelled: Bool {
    lock.lock()
    defer { lock.unlock() }
    return cancelled
  }

  func register(_ execution: Task<GitOperationCompletion, any Error>) {
    lock.lock()
    self.execution = execution
    let shouldCancel = cancelled
    lock.unlock()
    if shouldCancel {
      execution.cancel()
    }
  }

  func cancel() {
    lock.lock()
    cancelled = true
    let execution = execution
    lock.unlock()
    execution?.cancel()
  }
}

private actor OperationStartGate {
  private var isOpen = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func wait() async {
    if isOpen { return }
    await withCheckedContinuation { continuation in
      waiters.append(continuation)
    }
  }

  func open() {
    isOpen = true
    let continuations = waiters
    waiters.removeAll()
    continuations.forEach { $0.resume() }
  }
}
