import Foundation
import IbudoCore
import Testing

@testable import IbudoServices

@Suite("SSHSecretInsertionCoordinatorSwiftPMTests")
struct SSHSecretInsertionCoordinatorSwiftPMTests {
  @Test(arguments: [
    (SSHSecretInsertionDeliveryResult.failedBeforeDelivery, false),
    (.failedMayBePartial, true),
  ])
  @MainActor
  func deliveryFailureResultPreservesOnlyBoundedPartialDetail(
    deliveryResult: SSHSecretInsertionDeliveryResult,
    expectedMayBePartial: Bool
  ) async {
    let coordinator = SSHSecretInsertionCoordinator(
      retrieve: { _ in .success(Data("secret".utf8)) }, scheduler: .immediate)

    let result = await coordinator.insertResult(target: makeTarget()) { _, _ in
      deliveryResult
    }

    #expect(result.outcome == .deliveryFailed)
    #expect(result.deliveryMayBePartial == expectedMayBePartial)
  }

  @Test @MainActor
  func retrievesExactCredentialOnceAndDeliversOriginalBytes() async {
    let target = makeTarget()
    let bytes = Data(" pässword ".utf8)
    let retrieved = LockedBox<[SSHCredentialID]>([])
    var delivered: [Data] = []
    let coordinator = SSHSecretInsertionCoordinator(
      retrieve: { id in
        retrieved.withValue { $0.append(id) }
        return .success(bytes)
      },
      scheduler: .immediate)

    let outcome = await coordinator.insert(target: target) { receivedTarget, data in
      #expect(receivedTarget == target)
      delivered.append(data)
      return .delivered
    }

    #expect(outcome == .inserted)
    #expect(retrieved.value == [target.credentialID])
    #expect(delivered == [bytes])
  }

  @Test @MainActor
  func liveSchedulerRetrievesOffMainThread() async {
    let coordinator = SSHSecretInsertionCoordinator(
      retrieve: { _ in
        #expect(!Thread.isMainThread)
        return .success(Data("secret".utf8))
      })

    let outcome = await coordinator.insert(target: makeTarget()) { _, _ in .delivered }

    #expect(outcome == .inserted)
  }

  @Test(arguments: [
    (SSHCredentialKeychainError.cancelled, SSHSecretInsertionOutcome.cancelled),
    (.authenticationDenied, .authenticationDenied),
    (.itemMissing, .credentialMissing),
    (.lockedOrUnavailable, .unavailable),
    (.failed, .unavailable),
    (.duplicateItem, .unavailable),
  ])
  @MainActor
  func mapsKeychainErrors(
    error: SSHCredentialKeychainError,
    expected: SSHSecretInsertionOutcome
  ) async {
    var deliveryCount = 0
    let coordinator = SSHSecretInsertionCoordinator(
      retrieve: { _ in .failure(error) }, scheduler: .immediate)

    let outcome = await coordinator.insert(target: makeTarget()) { _, _ in
      deliveryCount += 1
      return .delivered
    }

    #expect(outcome == expected)
    #expect(deliveryCount == 0)
  }

  @Test(arguments: invalidSecrets)
  @MainActor
  func invalidSecretDataNeverReachesDelivery(data: Data) async {
    var deliveryCount = 0
    let coordinator = SSHSecretInsertionCoordinator(
      retrieve: { _ in .success(data) }, scheduler: .immediate)

    let outcome = await coordinator.insert(target: makeTarget()) { _, _ in
      deliveryCount += 1
      return .delivered
    }

    #expect(outcome == .unavailable)
    #expect(deliveryCount == 0)
  }

  @Test @MainActor
  func cancellationBeforeSchedulingSkipsRetrievalAndDelivery() async {
    let retrievalCount = LockedBox(0)
    var deliveryCount = 0
    let coordinator = SSHSecretInsertionCoordinator(
      retrieve: { _ in
        retrievalCount.withValue { $0 += 1 }
        return .success(Data("secret".utf8))
      }, scheduler: .immediate)
    let task = Task {
      await coordinator.insert(target: makeTarget()) { _, _ in
        deliveryCount += 1
        return .delivered
      }
    }
    task.cancel()

    #expect(await task.value == .cancelled)
    #expect(retrievalCount.value == 0)
    #expect(deliveryCount == 0)
  }

  @Test @MainActor
  func cancellationAfterBlockingCallDiscardsData() async {
    let gate = BlockingRetrievalGate()
    let coordinator = SSHSecretInsertionCoordinator(
      retrieve: { _ in gate.retrieve() })
    var deliveryCount = 0
    let task = Task {
      await coordinator.insert(target: makeTarget()) { _, _ in
        deliveryCount += 1
        return .delivered
      }
    }
    await gate.waitUntilStarted()
    task.cancel()
    gate.finish(.success(Data("secret".utf8)))

    #expect(await task.value == .cancelled)
    #expect(deliveryCount == 0)
  }

  @Test @MainActor
  func cancellationImmediatelyBeforeDeliverySkipsDelivery() async {
    let taskBox = LockedBox<Task<SSHSecretInsertionOutcome, Never>?>(nil)
    var deliveryCount = 0
    var checkpoints: [SSHSecretInsertionCheckpoint] = []
    let coordinator = SSHSecretInsertionCoordinator(
      retrieve: { _ in .success(Data("secret".utf8)) },
      scheduler: .immediate,
      checkpoint: { checkpoint in
        checkpoints.append(checkpoint)
        if checkpoint == .beforeDeliveryCancellationCheck {
          taskBox.value?.cancel()
        }
      })
    let task = Task {
      await coordinator.insert(target: makeTarget()) { _, _ in
        deliveryCount += 1
        return .delivered
      }
    }
    taskBox.withValue { $0 = task }

    #expect(await task.value == .cancelled)
    #expect(
      checkpoints == [
        .postRetrievalCancellationPassed, .secretValidated, .beforeDeliveryCancellationCheck,
      ])
    #expect(deliveryCount == 0)
  }

  @Test(arguments: [
    (SSHSecretInsertionDeliveryResult.delivered, SSHSecretInsertionOutcome.inserted),
    (.unavailable, .unavailable),
    (.targetChanged, .targetChanged),
    (.failedBeforeDelivery, .deliveryFailed),
    (.failedMayBePartial, .deliveryFailed),
  ])
  @MainActor
  func mapsDeliveryResults(
    delivery: SSHSecretInsertionDeliveryResult,
    expected: SSHSecretInsertionOutcome
  ) async {
    let coordinator = SSHSecretInsertionCoordinator(
      retrieve: { _ in .success(Data("secret".utf8)) }, scheduler: .immediate)
    #expect(
      await coordinator.insert(target: makeTarget()) { _, _ in delivery } == expected)
  }

  @Test @MainActor
  func samePaneGenerationRejectsImmediatelyAndClearsSlotAfterCompletion() async {
    let target = makeTarget()
    let gate = BlockingRetrievalGate()
    let coordinator = SSHSecretInsertionCoordinator(retrieve: { _ in gate.retrieve() })
    let first = Task {
      await coordinator.insert(target: target) { _, _ in .delivered }
    }
    await gate.waitUntilStarted()
    #expect(
      coordinator.isInFlight(
        paneContentID: target.paneContentID,
        processGeneration: target.processGeneration))

    let second = await coordinator.insert(target: target) { _, _ in .delivered }
    #expect(second == .unavailable)
    #expect(gate.retrievalCount == 1)
    gate.finish(.success(Data("secret".utf8)))
    #expect(await first.value == .inserted)
    #expect(
      !coordinator.isInFlight(
        paneContentID: target.paneContentID,
        processGeneration: target.processGeneration))

    let third = await coordinator.insert(target: target) { _, _ in .delivered }
    #expect(third == .inserted)
    #expect(gate.retrievalCount == 2)
  }

  @Test @MainActor
  func differentGenerationsProceedIndependently() async {
    let firstTarget = makeTarget()
    let secondTarget = SSHSecretInsertionTarget(
      paneContentID: firstTarget.paneContentID,
      profileID: firstTarget.profileID,
      processGeneration: SSHProcessGeneration(),
      purpose: firstTarget.purpose,
      credentialID: firstTarget.credentialID)
    let gate = BlockingRetrievalGate()
    let coordinator = SSHSecretInsertionCoordinator(retrieve: { _ in gate.retrieve() })
    let first = Task { await coordinator.insert(target: firstTarget) { _, _ in .delivered } }
    let second = Task { await coordinator.insert(target: secondTarget) { _, _ in .delivered } }
    await gate.waitUntilStarted(count: 2)
    #expect(gate.retrievalCount == 2)
    gate.finish(.success(Data("secret".utf8)))
    #expect(await first.value == .inserted)
    #expect(await second.value == .inserted)
  }

  @Test @MainActor
  func diagnosticsContainOnlyAllowlistedBoundedValues() async {
    let records = LockedBox<[[String: String]]>([])
    var times = [Date(timeIntervalSince1970: 0), Date(timeIntervalSince1970: 2)]
    let coordinator = SSHSecretInsertionCoordinator(
      retrieve: { _ in .success(Data("secret".utf8)) },
      scheduler: .immediate,
      clock: { times.removeFirst() },
      diagnostics: { record in records.withValue { $0.append(record) } })

    let outcome = await coordinator.insert(target: makeTarget()) { _, _ in .failedMayBePartial }

    #expect(outcome == .deliveryFailed)
    #expect(
      records.value == [
        [
          "operation_family": "ssh_secret_insertion",
          "outcome": "delivery_failed",
          "duration_bucket": "one_second_or_more",
          "delivery_may_be_partial": "true",
        ]
      ])
  }

  @Test(arguments: [
    (0.05, "under_100_milliseconds"),
    (0.5, "under_one_second"),
    (2.0, "one_second_or_more"),
  ])
  @MainActor
  func diagnosticsUseBoundedDurationBuckets(
    duration: TimeInterval,
    expected: String
  ) async {
    let record = LockedBox<[String: String]>([:])
    var times = [Date(timeIntervalSince1970: 0), Date(timeIntervalSince1970: duration)]
    let coordinator = SSHSecretInsertionCoordinator(
      retrieve: { _ in .success(Data("secret".utf8)) },
      scheduler: .immediate,
      clock: { times.removeFirst() },
      diagnostics: { newRecord in record.withValue { $0 = newRecord } })

    _ = await coordinator.insert(target: makeTarget()) { _, _ in .failedBeforeDelivery }

    #expect(record.value["duration_bucket"] == expected)
    #expect(record.value["delivery_may_be_partial"] == "false")
  }

  @Test @MainActor
  func diagnosticsOmitPartialFlagForNonDeliveryFailureAndSinkCannotChangeResult() async {
    let record = LockedBox<[String: String]>([:])
    let coordinator = SSHSecretInsertionCoordinator(
      retrieve: { _ in .failure(.itemMissing) },
      scheduler: .immediate,
      diagnostics: { newRecord in
        record.withValue { $0 = newRecord }
      })

    let outcome = await coordinator.insert(target: makeTarget()) { _, _ in .delivered }

    #expect(outcome == .credentialMissing)
    #expect(Set(record.value.keys) == ["operation_family", "outcome", "duration_bucket"])
    #expect(
      SSHSecretInsertionDurationBucket(rawValue: record.value["duration_bucket"] ?? "") != nil)
  }

  @Test @MainActor
  func diagnosticSinkFailureDoesNotChangeOutcome() async {
    struct SinkFailure: Error {}
    let coordinator = SSHSecretInsertionCoordinator(
      retrieve: { _ in .success(Data("secret".utf8)) },
      scheduler: .immediate,
      diagnostics: { _ in throw SinkFailure() })

    let outcome = await coordinator.insert(target: makeTarget()) { _, _ in .delivered }

    #expect(outcome == .inserted)
  }

  @Test(arguments: ClaimedSlotExit.allCases)
  @MainActor
  fileprivate func claimedSlotExitsReleaseOperationStateAndAllowReuse(
    exit: ClaimedSlotExit
  ) async {
    let weakDataOwner = WeakBox<NSMutableData>()
    let weakRetrievalOperation = WeakBox<RetrievalOperationBox>()
    weak var weakDeliveryProbe: LifetimeProbe?
    let retrievalCount = LockedBox(0)
    let taskBox = LockedBox<Task<SSHSecretInsertionOutcome, Never>?>(nil)
    let scheduler = SSHSecretRetrievalScheduler { operation in
      let box = RetrievalOperationBox(operation)
      weakRetrievalOperation.value = box
      return box.run()
    }
    let coordinator = SSHSecretInsertionCoordinator(
      retrieve: { _ in
        let attempt = retrievalCount.withValue { count in
          count += 1
          return count
        }
        if attempt == 1, let error = exit.retrievalError {
          return .failure(error)
        }
        let bytes =
          attempt == 1 && exit == .malformedData
          ? Data([0xFF]) : Data("secret".utf8)
        let owner = NSMutableData(data: bytes)
        weakDataOwner.value = owner
        return .success(Data(referencing: owner))
      },
      scheduler: scheduler,
      checkpoint: { checkpoint in
        if exit == .cancellation, checkpoint == .beforeDeliveryCancellationCheck {
          taskBox.value?.cancel()
        }
      })
    let target = makeTarget()

    do {
      let probe = LifetimeProbe()
      weakDeliveryProbe = probe
      let operation = {
        await coordinator.insert(target: target) { [probe] _, _ in
          _ = probe
          return exit.deliveryResult
        }
      }
      if exit == .cancellation {
        let task = Task { await operation() }
        taskBox.withValue { $0 = task }
        #expect(await task.value == exit.expectedOutcome)
      } else {
        #expect(await operation() == exit.expectedOutcome)
      }
    }

    #expect(weakDataOwner.value == nil)
    #expect(weakRetrievalOperation.value == nil)
    #expect(weakDeliveryProbe == nil)
    #expect(
      !coordinator.isInFlight(
        paneContentID: target.paneContentID,
        processGeneration: target.processGeneration))

    let retry = await coordinator.insert(target: target) { _, _ in .delivered }
    #expect(retry == .inserted)
    #expect(retrievalCount.value == 2)
  }

  @Test @MainActor
  func targetHasOnlyContractualFieldsAndNoRevision() {
    let labels = Set(Mirror(reflecting: makeTarget()).children.compactMap(\.label))

    #expect(
      labels == [
        "paneContentID", "profileID", "processGeneration", "purpose", "credentialID",
      ])
  }

  private static let invalidSecrets = [
    Data(), Data([0xFF]), Data(repeating: 0x61, count: 4_097),
    Data("nul\0value".utf8), Data("carriage\rreturn".utf8), Data("line\nfeed".utf8),
  ]

  private func makeTarget() -> SSHSecretInsertionTarget {
    SSHSecretInsertionTarget(
      paneContentID: "pane",
      profileID: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
      processGeneration: SSHProcessGeneration(),
      purpose: .loginPassword,
      credentialID: SSHCredentialID(
        UUID(uuidString: "22222222-2222-2222-2222-222222222222")!))
  }
}

private final class BlockingRetrievalGate: @unchecked Sendable {
  private let condition = NSCondition()
  private var result: Result<Data, SSHCredentialKeychainError>?
  private(set) var retrievalCount = 0

  func retrieve() -> Result<Data, SSHCredentialKeychainError> {
    condition.lock()
    retrievalCount += 1
    condition.broadcast()
    while result == nil { condition.wait() }
    let resolved = result!
    condition.unlock()
    return resolved
  }

  func waitUntilStarted(count: Int = 1) async {
    await withCheckedContinuation { continuation in
      DispatchQueue.global().async {
        self.condition.lock()
        while self.retrievalCount < count { self.condition.wait() }
        self.condition.unlock()
        continuation.resume()
      }
    }
  }

  func finish(_ result: Result<Data, SSHCredentialKeychainError>) {
    condition.lock()
    self.result = result
    condition.broadcast()
    condition.unlock()
  }
}

private final class LockedBox<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: Value

  init(_ value: Value) {
    storage = value
  }

  var value: Value {
    lock.withLock { storage }
  }

  func withValue<Result>(_ body: (inout Value) -> Result) -> Result {
    lock.withLock { body(&storage) }
  }
}

private final class LifetimeProbe {}

private enum ClaimedSlotExit: CaseIterable, Sendable {
  case cancellation
  case malformedData
  case retrievalFailure
  case authenticationDenied
  case credentialMissing
  case targetChanged
  case deliveryFailedBefore
  case deliveryFailedMayBePartial
  case success

  var expectedOutcome: SSHSecretInsertionOutcome {
    switch self {
    case .cancellation:
      .cancelled
    case .malformedData, .retrievalFailure:
      .unavailable
    case .authenticationDenied:
      .authenticationDenied
    case .credentialMissing:
      .credentialMissing
    case .targetChanged:
      .targetChanged
    case .deliveryFailedBefore, .deliveryFailedMayBePartial:
      .deliveryFailed
    case .success:
      .inserted
    }
  }

  var deliveryResult: SSHSecretInsertionDeliveryResult {
    switch self {
    case .targetChanged:
      .targetChanged
    case .deliveryFailedBefore:
      .failedBeforeDelivery
    case .deliveryFailedMayBePartial:
      .failedMayBePartial
    default:
      .delivered
    }
  }

  var retrievalError: SSHCredentialKeychainError? {
    switch self {
    case .retrievalFailure:
      .failed
    case .authenticationDenied:
      .authenticationDenied
    case .credentialMissing:
      .itemMissing
    default:
      nil
    }
  }
}

private final class RetrievalOperationBox: @unchecked Sendable {
  private let operation: @Sendable () -> Result<Data, SSHCredentialKeychainError>

  init(_ operation: @escaping @Sendable () -> Result<Data, SSHCredentialKeychainError>) {
    self.operation = operation
  }

  func run() -> Result<Data, SSHCredentialKeychainError> {
    operation()
  }
}

private final class WeakBox<Value: AnyObject>: @unchecked Sendable {
  private let lock = NSLock()
  private weak var storage: Value?

  var value: Value? {
    get { lock.withLock { storage } }
    set { lock.withLock { storage = newValue } }
  }
}
