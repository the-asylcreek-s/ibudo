import Foundation
import IbudoCore
import IbudoDiffRuntime

actor RecordingIntentConsumer: DiffRendererIntentConsuming {
  private(set) var intents: [DiffRendererIntent] = []

  func consume(_ intent: DiffRendererIntent, identity: DiffRendererIdentity) async {
    intents.append(intent)
  }
}

actor SuspendingIntentConsumer: DiffRendererIntentConsuming {
  private(set) var executedIdentities: [DiffRendererIdentity] = []
  private(set) var cancelledIdentities: [DiffRendererIdentity] = []
  private var started = false
  private var startedWaiter: CheckedContinuation<Void, Never>?

  func consume(_ intent: DiffRendererIntent, identity: DiffRendererIdentity) async {
    started = true
    startedWaiter?.resume()
    startedWaiter = nil
    do {
      try await Task.sleep(for: .seconds(60))
    } catch {
      cancelledIdentities.append(identity)
      return
    }
    executedIdentities.append(identity)
  }

  func waitUntilStarted() async {
    if started { return }
    await withCheckedContinuation { startedWaiter = $0 }
  }
}

actor NonCooperativeIntentConsumer: DiffRendererIntentConsuming {
  private var started = false
  private var startedWaiter: CheckedContinuation<Void, Never>?
  private var consumptionWaiter: CheckedContinuation<Void, Never>?

  func consume(_: DiffRendererIntent, identity _: DiffRendererIdentity) async {
    started = true
    startedWaiter?.resume()
    startedWaiter = nil
    await withCheckedContinuation { consumptionWaiter = $0 }
  }

  func waitUntilStarted() async {
    if started { return }
    await withCheckedContinuation { startedWaiter = $0 }
  }

  func finish() {
    consumptionWaiter?.resume()
    consumptionWaiter = nil
  }
}

final class RecordingDiffRendererTransport: DiffRendererTransport, @unchecked Sendable {
  private let lock = NSLock()
  private var recordedEnvelopes: [DiffRendererRequestEnvelope] = []
  private var recordedConfigurations: [DiffRendererRuntimeConfiguration] = []
  private let acknowledgementMutation:
    @Sendable (DiffRendererAcknowledgement) -> DiffRendererAcknowledgement

  var envelopes: [DiffRendererRequestEnvelope] {
    lock.withLock { recordedEnvelopes }
  }

  var configurations: [DiffRendererRuntimeConfiguration] {
    lock.withLock { recordedConfigurations }
  }

  init(
    acknowledgementMutation:
      @escaping @Sendable (DiffRendererAcknowledgement) -> DiffRendererAcknowledgement = { $0 }
  ) {
    self.acknowledgementMutation = acknowledgementMutation
  }

  func configure(_ configuration: DiffRendererRuntimeConfiguration) async throws {
    lock.withLock { recordedConfigurations.append(configuration) }
  }

  func waitForConfigurationCount(_ count: Int) async {
    while configurations.count < count { await Task.yield() }
  }

  func beginSend(
    _ envelope: DiffRendererRequestEnvelope
  ) -> any DiffRendererTransportOperation {
    lock.withLock { recordedEnvelopes.append(envelope) }
    let operation = DiffRendererTransportOperationTicket()
    operation.succeed(acknowledgementMutation(acknowledgement(for: envelope)))
    return operation
  }
}

final class SuspendingDiffRendererTransport: DiffRendererTransport, @unchecked Sendable {
  private let lock = NSLock()
  private var recordedEnvelopes: [DiffRendererRequestEnvelope] = []
  private var recordedConfigurations: [DiffRendererRuntimeConfiguration] = []
  private var pending: [Int: DiffRendererTransportOperationTicket] = [:]
  private var recordedMaximumPendingAcknowledgements = 0

  var envelopes: [DiffRendererRequestEnvelope] {
    lock.withLock { recordedEnvelopes }
  }

  var configurations: [DiffRendererRuntimeConfiguration] {
    lock.withLock { recordedConfigurations }
  }

  var maximumPendingAcknowledgements: Int {
    lock.withLock { recordedMaximumPendingAcknowledgements }
  }

  func configure(_ configuration: DiffRendererRuntimeConfiguration) async throws {
    lock.withLock { recordedConfigurations.append(configuration) }
  }

  func beginSend(
    _ envelope: DiffRendererRequestEnvelope
  ) -> any DiffRendererTransportOperation {
    let operation = DiffRendererTransportOperationTicket()
    lock.withLock {
      recordedEnvelopes.append(envelope)
      pending[envelope.sequence] = operation
      recordedMaximumPendingAcknowledgements = max(
        recordedMaximumPendingAcknowledgements, pending.count)
    }
    return operation
  }

  func waitForEnvelopeCount(_ count: Int) async {
    while envelopes.count < count { await Task.yield() }
  }

  func waitForConfigurationCount(_ count: Int) async {
    while configurations.count < count { await Task.yield() }
  }

  func acknowledgeNext() {
    let pendingAcknowledgement = lock.withLock { () -> PendingAcknowledgement? in
      guard let sequence = pending.keys.min(),
        let operation = pending.removeValue(forKey: sequence),
        let envelope = recordedEnvelopes.first(where: { $0.sequence == sequence })
      else { return nil }
      return PendingAcknowledgement(operation: operation, envelope: envelope)
    }
    pendingAcknowledgement?.succeed()
  }

  func acknowledge(sequence: Int) {
    let pendingAcknowledgement = lock.withLock { () -> PendingAcknowledgement? in
      guard let operation = pending.removeValue(forKey: sequence),
        let envelope = recordedEnvelopes.first(where: { $0.sequence == sequence })
      else { return nil }
      return PendingAcknowledgement(operation: operation, envelope: envelope)
    }
    pendingAcknowledgement?.succeed()
  }

  private struct PendingAcknowledgement {
    let operation: DiffRendererTransportOperationTicket
    let envelope: DiffRendererRequestEnvelope

    func succeed() {
      operation.succeed(acknowledgement(for: envelope))
    }
  }
}

actor OutboundResourceLimitSignal {
  private var wasObserved = false
  private var waiter: CheckedContinuation<Void, Never>?

  func observe() {
    wasObserved = true
    waiter?.resume()
    waiter = nil
  }

  func wait() async {
    if wasObserved { return }
    await withCheckedContinuation { continuation in
      if wasObserved {
        continuation.resume()
      } else {
        waiter = continuation
      }
    }
  }
}

private func acknowledgement(
  for envelope: DiffRendererRequestEnvelope
) -> DiffRendererAcknowledgement {
  DiffRendererAcknowledgement(
    protocolVersion: envelope.protocolVersion,
    requestID: envelope.requestID,
    paneID: envelope.paneID,
    documentID: envelope.documentID,
    generation: envelope.generation,
    sequence: envelope.sequence
  )
}
