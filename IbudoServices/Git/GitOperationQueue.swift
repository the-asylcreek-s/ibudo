import Foundation
import IbudoCore

public enum GitCommandStartedDisposition: Sendable, Codable, Equatable {
  case succeeded
  case failed(GitContractError)
}

public struct GitOperationCompletion: Sendable, Codable, Equatable {
  public let refreshDomains: Set<GitOperationRefreshDomain>
  public let commandStartedDisposition: GitCommandStartedDisposition?

  public init(
    refreshDomains: Set<GitOperationRefreshDomain> = [],
    commandStartedDisposition: GitCommandStartedDisposition? = nil
  ) {
    self.refreshDomains = refreshDomains
    self.commandStartedDisposition = commandStartedDisposition
  }
}

public struct GitOperationRequest: Sendable, Codable, Equatable {
  public let operationID: GitOperationID
  public let family: GitOperationFamily
  public let repoRoot: String
  public let requestID: GitRequestID?
  public let retrySuitability: GitRetrySuitability

  public init(
    operationID: GitOperationID,
    family: GitOperationFamily,
    repoRoot: String,
    requestID: GitRequestID? = nil,
    retrySuitability: GitRetrySuitability = .notRetryable
  ) {
    self.operationID = operationID
    self.family = family
    self.repoRoot = GitRepositoryPath.canonicalRoot(repoRoot)
    self.requestID = requestID
    self.retrySuitability = retrySuitability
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

  private struct RepoTail {
    let token: UUID
    let task: Task<Void, Never>
  }

  private var pendingByID: [GitOperationID: GitPendingOperation] = [:]
  private var repoTails: [String: RepoTail] = [:]
  private let repositoryStore: GitRepositoryStore?
  private let clock: Clock
  private let beforeStartGateOpen: @Sendable () async -> Void

  public init(
    repositoryStore: GitRepositoryStore? = nil,
    clock: @escaping Clock = { Date() },
    beforeStartGateOpen: @escaping @Sendable () async -> Void = {}
  ) {
    self.repositoryStore = repositoryStore
    self.clock = clock
    self.beforeStartGateOpen = beforeStartGateOpen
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
    if cancellation.isCancelled {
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
      startedAt: clock(),
      retrySuitability: request.retrySuitability
    )
    pendingByID[pending.id] = pending
    let previousTail = repoTails[request.repoRoot]?.task
    let context = GitOperationContext(request: request, pendingOperation: pending)
    let startGate = OperationStartGate()
    let execution = Task {
      await startGate.wait()
      await previousTail?.value
      try Task.checkCancellation()
      return try await operation(context)
    }
    cancellation.register(execution)
    let tailToken = UUID()
    let tailTask = Task {
      _ = try? await execution.value
    }
    repoTails[request.repoRoot] = RepoTail(token: tailToken, task: tailTask)

    if let repositoryStore {
      await repositoryStore.recordPendingOperation(pending)
    }
    await beforeStartGateOpen()
    await startGate.open()

    do {
      let completion = try await execution.value
      await finishPendingOperation(pending, repoRoot: request.repoRoot, tailToken: tailToken)
      return completion
    } catch let error as GitContractError {
      await finishPendingOperation(pending, repoRoot: request.repoRoot, tailToken: tailToken)
      throw error
    } catch {
      await finishPendingOperation(pending, repoRoot: request.repoRoot, tailToken: tailToken)
      throw GitErrorClassifier.operationFailure(error, request: request)
    }
  }

  public func pendingOperations(repoRoot: String? = nil) -> [GitPendingOperation] {
    let operations = pendingByID.values.sorted {
      ($0.startedAt ?? .distantPast, $0.id.rawValue) < (
        $1.startedAt ?? .distantPast, $1.id.rawValue
      )
    }
    guard let repoRoot else { return operations }
    let normalizedRoot = GitRepositoryPath.canonicalRoot(repoRoot)
    return operations.filter { $0.repoRoot == normalizedRoot }
  }

  private func finishPendingOperation(
    _ operation: GitPendingOperation,
    repoRoot: String,
    tailToken: UUID
  ) async {
    if operation.repoRoot != nil, let repositoryStore {
      await repositoryStore.clearPendingOperation(operation)
    }
    pendingByID[operation.id] = nil
    clearRepoTail(repoRoot: repoRoot, token: tailToken)
  }

  private func clearRepoTail(repoRoot: String, token: UUID) {
    guard repoTails[repoRoot]?.token == token else { return }
    repoTails[repoRoot] = nil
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
