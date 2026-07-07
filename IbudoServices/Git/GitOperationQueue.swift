import Foundation
import IbudoCore

public enum GitOperationRefreshDomain: String, Sendable, Codable, CaseIterable {
  case branch
  case status
  case history
  case stash
  case cache
}

public struct GitOperationCompletion: Sendable, Codable, Equatable {
  public let refreshDomains: Set<GitOperationRefreshDomain>

  public init(refreshDomains: Set<GitOperationRefreshDomain> = []) {
    self.refreshDomains = refreshDomains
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
  public typealias Operation = @Sendable (GitOperationContext) async throws -> GitOperationCompletion

  private struct RepoTail {
    let token: UUID
    let task: Task<Void, Never>
  }

  private var pendingByID: [GitOperationID: GitPendingOperation] = [:]
  private var repoTails: [String: RepoTail] = [:]
  private let repositoryStore: GitRepositoryStore?
  private let clock: Clock

  public init(repositoryStore: GitRepositoryStore? = nil, clock: @escaping Clock = { Date() }) {
    self.repositoryStore = repositoryStore
    self.clock = clock
  }

  public func enqueue(
    _ request: GitOperationRequest,
    operation: @escaping Operation
  ) async throws -> GitOperationCompletion {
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
      return try await operation(context)
    }
    let tailToken = UUID()
    let tailTask = Task {
      _ = try? await execution.value
    }
    repoTails[request.repoRoot] = RepoTail(token: tailToken, task: tailTask)

    if let repositoryStore {
      await repositoryStore.recordPendingOperation(pending)
    }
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
      ($0.startedAt ?? .distantPast, $0.id.rawValue) < ($1.startedAt ?? .distantPast, $1.id.rawValue)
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
