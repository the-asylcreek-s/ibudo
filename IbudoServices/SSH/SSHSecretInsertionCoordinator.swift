import Foundation
import IbudoCore

public struct SSHSecretInsertionTarget: Sendable, Equatable, Hashable {
  public let paneContentID: PaneContentID
  public let profileID: UUID
  public let processGeneration: SSHProcessGeneration
  public let purpose: SSHCredentialPurpose
  public let credentialID: SSHCredentialID

  public init(
    paneContentID: PaneContentID,
    profileID: UUID,
    processGeneration: SSHProcessGeneration,
    purpose: SSHCredentialPurpose,
    credentialID: SSHCredentialID
  ) {
    self.paneContentID = paneContentID
    self.profileID = profileID
    self.processGeneration = processGeneration
    self.purpose = purpose
    self.credentialID = credentialID
  }
}

public enum SSHSecretInsertionOutcome: String, Sendable, Equatable, CaseIterable {
  case inserted
  case unavailable
  case cancelled
  case authenticationDenied = "authentication_denied"
  case credentialMissing = "credential_missing"
  case deliveryFailed = "delivery_failed"
}

public struct SSHSecretInsertionResult: Sendable, Equatable {
  public let outcome: SSHSecretInsertionOutcome
  public let deliveryMayBePartial: Bool

  public init(
    outcome: SSHSecretInsertionOutcome,
    deliveryMayBePartial: Bool = false
  ) {
    self.outcome = outcome
    self.deliveryMayBePartial = outcome == .deliveryFailed && deliveryMayBePartial
  }
}

public enum SSHSecretInsertionDeliveryResult: Sendable, Equatable {
  case delivered
  case unavailable
  case failedBeforeDelivery
  case failedMayBePartial
}

enum SSHSecretInsertionCheckpoint: Sendable, Equatable {
  case postRetrievalCancellationPassed
  case secretValidated
  case beforeDeliveryCancellationCheck
}

public struct SSHSecretRetrievalScheduler: Sendable {
  public var run:
    @Sendable (
      @escaping @Sendable () -> Result<Data, SSHCredentialKeychainError>
    ) async -> Result<Data, SSHCredentialKeychainError>

  public init(
    run:
      @escaping @Sendable (
        @escaping @Sendable () -> Result<Data, SSHCredentialKeychainError>
      ) async -> Result<Data, SSHCredentialKeychainError>
  ) {
    self.run = run
  }

  public static let immediate = Self(run: { operation in operation() })

  public static let live = Self(run: { operation in
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(returning: operation())
      }
    }
  })
}

@MainActor
public final class SSHSecretInsertionCoordinator {
  public typealias Retrieval =
    @Sendable (
      SSHCredentialID
    ) -> Result<Data, SSHCredentialKeychainError>
  public typealias Delivery =
    @MainActor (
      SSHSecretInsertionTarget,
      Data
    ) async -> SSHSecretInsertionDeliveryResult

  private struct Slot: Hashable {
    let paneContentID: PaneContentID
    let processGeneration: SSHProcessGeneration
  }

  private let retrieve: Retrieval
  private let scheduler: SSHSecretRetrievalScheduler
  private let clock: @MainActor @Sendable () -> Date
  private let diagnostics: SSHSecretInsertionDiagnostics
  private let checkpoint: @MainActor @Sendable (SSHSecretInsertionCheckpoint) -> Void
  private var inFlight: Set<Slot> = []

  public convenience init(
    retrieve: @escaping Retrieval,
    scheduler: SSHSecretRetrievalScheduler = .live,
    clock: @escaping @MainActor @Sendable () -> Date = { Date() },
    diagnostics: @escaping SSHSecretInsertionDiagnostics.Sink = { _ in }
  ) {
    self.init(
      retrieve: retrieve,
      scheduler: scheduler,
      clock: clock,
      diagnostics: diagnostics,
      checkpoint: { _ in })
  }

  init(
    retrieve: @escaping Retrieval,
    scheduler: SSHSecretRetrievalScheduler,
    clock: @escaping @MainActor @Sendable () -> Date = { Date() },
    diagnostics: @escaping SSHSecretInsertionDiagnostics.Sink = { _ in },
    checkpoint: @escaping @MainActor @Sendable (SSHSecretInsertionCheckpoint) -> Void
  ) {
    self.retrieve = retrieve
    self.scheduler = scheduler
    self.clock = clock
    self.diagnostics = SSHSecretInsertionDiagnostics(sink: diagnostics)
    self.checkpoint = checkpoint
  }

  public func isInFlight(
    paneContentID: PaneContentID,
    processGeneration: SSHProcessGeneration
  ) -> Bool {
    inFlight.contains(
      Slot(paneContentID: paneContentID, processGeneration: processGeneration))
  }

  public func insert(
    target: SSHSecretInsertionTarget,
    deliver: @escaping Delivery
  ) async -> SSHSecretInsertionOutcome {
    await insertResult(target: target, deliver: deliver).outcome
  }

  public func insertResult(
    target: SSHSecretInsertionTarget,
    authorizeBeforeRetrieval: @MainActor () async -> Bool = { true },
    deliver: @escaping Delivery
  ) async -> SSHSecretInsertionResult {
    let startedAt = clock()
    let slot = Slot(
      paneContentID: target.paneContentID,
      processGeneration: target.processGeneration)
    guard inFlight.insert(slot).inserted else {
      return finish(.unavailable, startedAt: startedAt)
    }
    defer { inFlight.remove(slot) }

    guard !Task.isCancelled else {
      return finish(.cancelled, startedAt: startedAt)
    }
    guard await authorizeBeforeRetrieval(), !Task.isCancelled else {
      return finish(Task.isCancelled ? .cancelled : .unavailable, startedAt: startedAt)
    }
    let retrieval = await scheduler.run { [retrieve, credentialID = target.credentialID] in
      retrieve(credentialID)
    }
    guard !Task.isCancelled else {
      return finish(.cancelled, startedAt: startedAt)
    }
    checkpoint(.postRetrievalCancellationPassed)
    let data: Data
    switch retrieval {
    case .success(let retrievedData):
      guard Self.isValidSecret(retrievedData) else {
        return finish(.unavailable, startedAt: startedAt)
      }
      data = retrievedData
      checkpoint(.secretValidated)
    case .failure(let error):
      return finish(Self.outcome(for: error), startedAt: startedAt)
    }
    checkpoint(.beforeDeliveryCancellationCheck)
    guard !Task.isCancelled else {
      return finish(.cancelled, startedAt: startedAt)
    }

    switch await deliver(target, data) {
    case .delivered:
      return finish(.inserted, startedAt: startedAt)
    case .unavailable:
      return finish(.unavailable, startedAt: startedAt)
    case .failedBeforeDelivery:
      return finish(.deliveryFailed, startedAt: startedAt)
    case .failedMayBePartial:
      return finish(.deliveryFailed, startedAt: startedAt, deliveryMayBePartial: true)
    }
  }

  private static func isValidSecret(_ data: Data) -> Bool {
    guard let value = String(data: data, encoding: .utf8) else { return false }
    return (try? SSHCredentialSecret(validating: value)) != nil
  }

  private static func outcome(
    for error: SSHCredentialKeychainError
  ) -> SSHSecretInsertionOutcome {
    switch error {
    case .cancelled:
      .cancelled
    case .authenticationDenied:
      .authenticationDenied
    case .itemMissing:
      .credentialMissing
    case .lockedOrUnavailable, .duplicateItem, .failed:
      .unavailable
    }
  }

  private func finish(
    _ outcome: SSHSecretInsertionOutcome,
    startedAt: Date,
    deliveryMayBePartial: Bool = false
  ) -> SSHSecretInsertionResult {
    diagnostics.record(
      outcome: outcome,
      startedAt: startedAt,
      finishedAt: clock(),
      deliveryMayBePartial: deliveryMayBePartial)
    return SSHSecretInsertionResult(
      outcome: outcome,
      deliveryMayBePartial: deliveryMayBePartial)
  }
}
