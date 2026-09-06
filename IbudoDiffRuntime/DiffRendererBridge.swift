import Foundation
import IbudoCore

public final class DiffRendererBridgeReleaseSignal: @unchecked Sendable {
  private let operation: any DiffRendererTransportOperation
  private let envelope: DiffRendererRequestEnvelope

  fileprivate init(
    operation: any DiffRendererTransportOperation,
    envelope: DiffRendererRequestEnvelope
  ) {
    self.operation = operation
    self.envelope = envelope
  }

  deinit { operation.cancel() }

  public var isComplete: Bool { operation.isComplete }

  public func value() async throws {
    let acknowledgement = try await operation.value()
    guard DiffBridgeValidator.validate(acknowledgement, matching: envelope) == .accepted else {
      throw DiffRendererBridgeError.mismatchedAcknowledgement
    }
  }
}

public actor DiffRendererBridge {
  public private(set) var identity: DiffRendererIdentity
  public private(set) var isReady = false
  public private(set) var progress: DiffRenderProgress?
  public private(set) var restoreHints: DiffRestoreHints?
  public private(set) var selection: DiffSelectionAnchor?
  public private(set) var focusedTarget: DiffFocusedTargetAnchor?
  @_spi(Testing) public var pendingReadinessCount: Int { readinessWaiters.count }
  private let transport: any DiffRendererTransport
  private let intentConsumer: any DiffRendererIntentConsuming
  private let budgets: DiffRendererBridgeBudgets
  private let encoder = JSONEncoder()
  private static let maximumWaiters = 64
  private static let maximumActionTasks = 64
  private static let actionDrainTimeout = Duration.milliseconds(200)
  private var readinessWaiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []
  private var deliveryToken = UUID()
  private var nextSequence = 0
  private var capabilities = DiffRendererCapabilities.disabled
  private var currentFileActionIDs: Set<DiffOpaqueActionID> = []
  private var currentDeliveryEpoch = UUID()
  private var isReleased = false
  private var rendererIdentity: DiffRendererIdentity?
  private var pendingRendererIdentity: DiffRendererIdentity?
  private var rendererWasCancelled = false
  private var supersessionDriverActive = false
  private var supersessionEpoch = UUID()
  private var supersessionWaiters:
    [(id: UUID, identity: DiffRendererIdentity, continuation: CheckedContinuation<Bool, Never>)] =
      []
  private var adoptionWaiters:
    [(id: UUID, identity: DiffRendererIdentity, continuation: CheckedContinuation<Bool, Never>)] =
      []
  private var outboundBusy = false
  private var outboundWaiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []
  private var currentOperation:
    (
      id: UUID, operation: any DiffRendererTransportOperation
    )?
  private var currentProviderOperation:
    (
      id: UUID,
      token: UUID,
      identity: DiffRendererIdentity,
      operation: any DiffDocumentProviderOperation
    )?
  private var actionTasks: [UUID: DiffRendererActionTask] = [:]

  public init(
    identity: DiffRendererIdentity,
    transport: any DiffRendererTransport,
    budgets: DiffRendererBridgeBudgets = .default,
    intentConsumer: any DiffRendererIntentConsuming = DisabledDiffRendererIntentConsumer()
  ) {
    self.identity = identity
    self.transport = transport
    self.budgets = budgets
    self.intentConsumer = intentConsumer
  }

  public func bootstrap() async throws {
    guard !isReleased else { throw DiffRendererBridgeError.superseded }
    let token = deliveryToken
    let expectedIdentity = identity
    pendingRendererIdentity = expectedIdentity
    do {
      try await transport.configure(runtimeConfiguration(for: expectedIdentity))
    } catch {
      if pendingRendererIdentity == expectedIdentity { pendingRendererIdentity = nil }
      throw error
    }
    try await waitUntilReady()
    guard token == deliveryToken, expectedIdentity == identity else {
      throw DiffRendererBridgeError.superseded
    }
  }

  public func receiveReady(
    _ receivedIdentity: DiffRendererIdentity,
    isMainFrame: Bool
  ) -> DiffBridgeValidationOutcome {
    guard !isReleased else { return .rejected(.staleRequest) }
    guard isMainFrame else { return .rejected(.subframeEvent) }
    let expectedIdentity = pendingRendererIdentity ?? identity
    guard receivedIdentity == expectedIdentity else {
      return receivedIdentity.generation == expectedIdentity.generation
        ? .rejected(.malformedIdentity) : .rejected(.staleGeneration)
    }
    rendererIdentity = receivedIdentity
    rendererWasCancelled = false
    if pendingRendererIdentity == receivedIdentity { pendingRendererIdentity = nil }
    resumeAdoptionWaiters(for: receivedIdentity)
    guard receivedIdentity == identity else { return .accepted }
    isReady = true
    let waiters = readinessWaiters
    readinessWaiters.removeAll()
    waiters.forEach { $0.continuation.resume(returning: true) }
    return .accepted
  }

  public func deliver(_ document: DiffDocument) async throws {
    guard !isReleased else { throw DiffRendererBridgeError.superseded }
    guard document.documentID == identity.documentID, document.generation == identity.generation
    else {
      throw DiffRendererBridgeError.invalidDocumentIdentity
    }
    let deliveryEpoch = UUID()
    currentDeliveryEpoch = deliveryEpoch
    currentFileActionIDs = []
    capabilities = .disabled
    let token = deliveryToken
    try await waitUntilReady()
    try ensureCurrentDelivery(deliveryEpoch, token: token, document: document)
    try await acquireOutbound()
    defer { releaseOutbound() }
    try ensureCurrentDelivery(deliveryEpoch, token: token, document: document)
    let document = try contentNormalizer.normalized(document)
    let options = DiffRendererOptions(
      renderPolicy: budgets.renderPolicy,
      capabilities: document.capabilities
    )
    let metadata = DiffRendererDocumentMetadata(
      documentID: document.documentID,
      sourceKey: document.sourceKey,
      generation: document.generation,
      summary: document.summary,
      options: options,
      fallback: nil,
      fileRail: document.fileRail,
      changesPane: document.changesPane
    )
    try await sendDelivery(
      operation: .beginDocument,
      payload: .documentMetadata(metadata),
      epoch: deliveryEpoch,
      token: token,
      document: document
    )
    for batch in try batches(for: document.files, startingSequence: nextSequence) {
      try await sendDelivery(
        operation: .appendItems,
        payload: .items(batch),
        epoch: deliveryEpoch,
        token: token,
        document: document
      )
    }
    try await sendDelivery(
      operation: .completeDocument,
      payload: nil,
      epoch: deliveryEpoch,
      token: token,
      document: document
    )
    capabilities = document.capabilities
    currentFileActionIDs = fileActionIDs(in: document.fileRail)
  }

  public func deliver(using provider: any DiffDocumentProviding) async throws {
    guard !isReleased else { throw DiffRendererBridgeError.superseded }
    let token = deliveryToken
    let requestedIdentity = identity
    let request = DiffDocumentRequest(
      requestID: requestedIdentity.requestID,
      paneID: requestedIdentity.paneID,
      documentID: requestedIdentity.documentID,
      generation: requestedIdentity.generation
    )
    cancelCurrentProviderOperation()
    let operation = provider.beginDocumentRequest(request)
    let id = UUID()
    currentProviderOperation = (id, token, requestedIdentity, operation)
    let result: DiffDocumentResult
    do {
      result = try await operation.value()
    } catch {
      let remainedCurrent = clearCurrentProviderOperation(
        id: id, token: token, identity: requestedIdentity)
      guard remainedCurrent, !isReleased, token == deliveryToken, requestedIdentity == identity
      else {
        throw DiffRendererBridgeError.superseded
      }
      throw error
    }
    let remainedCurrent = clearCurrentProviderOperation(
      id: id, token: token, identity: requestedIdentity)
    guard remainedCurrent, !isReleased, token == deliveryToken, requestedIdentity == identity,
      result.request == request
    else {
      throw DiffRendererBridgeError.superseded
    }
    guard result.failure == nil, let document = result.document else {
      throw DiffRendererBridgeError.unavailableDocument
    }
    try await deliver(document)
  }

  public func supersede(with newIdentity: DiffRendererIdentity) async throws {
    guard !isReleased else { throw DiffRendererBridgeError.superseded }
    if newIdentity == identity, rendererIdentity == newIdentity, isReady { return }
    let requestedIdentity = newIdentity
    let startsDriver = !supersessionDriverActive
    deliveryToken = UUID()
    cancelCurrentProviderOperation()
    if startsDriver {
      supersessionDriverActive = true
      supersessionEpoch = UUID()
      cancelCurrentOperation()
    }
    prepareDesiredIdentity(newIdentity)
    await cancelAndDrainActionTasks()
    guard startsDriver else {
      try await waitForSupersession(of: requestedIdentity)
      return
    }
    let epoch = supersessionEpoch
    let driver = Task { try await driveSupersession(epoch: epoch) }
    do {
      try await driver.value
      finishSupersession(with: identity)
    } catch {
      finishSupersession(with: nil)
      throw error
    }
    guard identity == requestedIdentity, rendererIdentity == requestedIdentity, isReady else {
      throw DiffRendererBridgeError.superseded
    }
  }

  public func updateOptions(_ options: DiffRendererOptions) async throws {
    try await sendCurrent(operation: .updateOptions, payload: .options(options))
    capabilities = options.capabilities
  }

  public func updateChangesPane(_ document: DiffDocument) async throws {
    guard document.documentID == identity.documentID, document.generation == identity.generation,
      let changesPane = document.changesPane
    else { throw DiffRendererBridgeError.invalidDocumentIdentity }
    let token = deliveryToken
    try await waitUntilReady()
    try await acquireOutbound()
    defer { releaseOutbound() }
    let options = DiffRendererOptions(
      renderPolicy: budgets.renderPolicy,
      capabilities: document.capabilities,
      contentState: changesPane.contentState)
    try await send(operation: .updateOptions, payload: .options(options), token: token)
    try await send(
      operation: .updateChangesPane, payload: .changesPane(changesPane), token: token)
    capabilities = document.capabilities
    currentFileActionIDs = fileActionIDs(in: changesPane.fileRail ?? document.fileRail)
  }

  public func replaceFile(_ file: DiffFile, in document: DiffDocument) async throws {
    guard document.documentID == identity.documentID, document.generation == identity.generation,
      document.files.contains(where: { $0.fileID == file.fileID })
    else { throw DiffRendererBridgeError.invalidDocumentIdentity }
    let token = deliveryToken
    try await waitUntilReady()
    try await acquireOutbound()
    defer { releaseOutbound() }
    try await send(operation: .beginFileUpdate, payload: .fileID(file.fileID), token: token)
    let fragments = try DiffRendererFileFragmenter(
      encodedBatchBytes: budgets.encodedBatchBytes
    ).fragments(
      file,
      startingSequence: nextSequence,
      encodedBytes: { [self] files, sequence in
        try encoder.encode(
          envelope(
            operation: .appendFileUpdate,
            sequence: sequence,
            payload: .fileItems(fileID: file.fileID, items: files))
        )
        .count
      },
      fallback: { file })
    for fragment in fragments {
      try await send(
        operation: .appendFileUpdate,
        payload: .fileItems(fileID: file.fileID, items: [fragment]),
        token: token)
    }
    try await send(operation: .completeFileUpdate, payload: .fileID(file.fileID), token: token)
  }

  public func activateFile(_ fileID: String) async throws {
    try await sendCurrent(operation: .activateFile, payload: .fileID(fileID))
  }

  public func restore(_ hints: DiffRestoreHints) async throws {
    try await sendCurrent(operation: .restoreHints, payload: .restoreHints(hints))
    restoreHints = hints
    focusedTarget = hints.focusedTarget
    selection = hints.selection
  }

  public func release() async throws {
    let signal = await beginRelease()
    try await signal.value()
  }

  public func beginRelease() async -> DiffRendererBridgeReleaseSignal {
    guard !isReleased else {
      let envelope = envelope(operation: .release, sequence: nextSequence, payload: nil)
      let operation = DiffRendererTransportOperationTicket()
      operation.succeed(acknowledgement(for: envelope))
      return DiffRendererBridgeReleaseSignal(operation: operation, envelope: envelope)
    }
    let releaseSequence = nextSequence
    nextSequence += 1
    let releaseIdentity = rendererIdentity ?? identity
    let releaseEnvelope = envelope(
      identity: releaseIdentity, operation: .release, sequence: releaseSequence, payload: nil)
    cancelCurrentProviderOperation()
    cancelCurrentOperation()
    finishRelease()
    await cancelAndDrainActionTasks()
    let operation = transport.beginSend(releaseEnvelope)
    return DiffRendererBridgeReleaseSignal(operation: operation, envelope: releaseEnvelope)
  }

  private func finishRelease() {
    isReleased = true
    deliveryToken = UUID()
    isReady = false
    capabilities = .disabled
    currentFileActionIDs = []
    progress = nil
    restoreHints = nil
    selection = nil
    focusedTarget = nil
    pendingRendererIdentity = nil
    supersessionEpoch = UUID()
    supersessionDriverActive = false
    let ready = readinessWaiters
    readinessWaiters.removeAll()
    ready.forEach { $0.continuation.resume(returning: false) }
    let outbound = outboundWaiters
    outboundWaiters.removeAll()
    outbound.forEach { $0.continuation.resume(returning: false) }
    let supersessions = supersessionWaiters
    supersessionWaiters.removeAll()
    supersessions.forEach { $0.continuation.resume(returning: false) }
    let adoptions = adoptionWaiters
    adoptionWaiters.removeAll()
    adoptions.forEach { $0.continuation.resume(returning: false) }
  }

  public func receiveEvent(
    _ event: DiffRendererEventEnvelope,
    isMainFrame: Bool
  ) async -> DiffBridgeValidationOutcome {
    guard !isReleased else { return .rejected(.staleRequest) }
    let validation = DiffBridgeValidator.validate(
      event,
      isMainFrame: isMainFrame,
      current: identity,
      currentFileActionIDs: currentFileActionIDs
    )
    guard validation == .accepted else { return validation }
    switch event.event {
    case .ready:
      return receiveReady(identity, isMainFrame: true)
    case .actionRequested:
      if let intent = event.payload?.intent, permits(intent) {
        scheduleAction(intent, identity: identity, deliveryEpoch: currentDeliveryEpoch)
      }
    case .renderProgress:
      progress = event.payload?.progress
    case .restoreHintsChanged:
      restoreHints = event.payload?.restoreHints
    case .selectionChanged:
      if let change = event.payload?.selectionChange {
        switch change {
        case .set(let value): selection = value
        case .cleared: selection = nil
        }
      }
      restoreHints = DiffRestoreHints(focusedTarget: focusedTarget, selection: selection)
    case .focusedTargetChanged:
      if let change = event.payload?.focusedTargetChange {
        switch change {
        case .set(let value): focusedTarget = value
        case .cleared: focusedTarget = nil
        }
      }
      restoreHints = DiffRestoreHints(focusedTarget: focusedTarget, selection: selection)
    default:
      break
    }
    return .accepted
  }

  public func decodeRendererEvent(
    _ data: Data,
    isMainFrame: Bool
  ) -> DiffRendererEventDecodingOutcome {
    DiffBridgeValidator.decodeRendererEvent(
      data,
      isMainFrame: isMainFrame,
      current: identity,
      currentFileActionIDs: currentFileActionIDs
    )
  }

  private func prepareDesiredIdentity(_ newIdentity: DiffRendererIdentity) {
    identity = newIdentity
    isReady = false
    capabilities = .disabled
    currentFileActionIDs = []
    progress = nil
    restoreHints = nil
    selection = nil
    focusedTarget = nil
    let waiters = readinessWaiters
    readinessWaiters.removeAll()
    waiters.forEach { $0.continuation.resume(returning: false) }
    let supersededWaiters = supersessionWaiters.filter { $0.identity != newIdentity }
    supersessionWaiters.removeAll { $0.identity != newIdentity }
    supersededWaiters.forEach { $0.continuation.resume(returning: false) }
  }

  private func driveSupersession(epoch: UUID) async throws {
    try await acquireOutbound()
    defer { releaseOutbound() }
    while true {
      guard !isReleased, supersessionEpoch == epoch else {
        throw DiffRendererBridgeError.superseded
      }
      if let rendererIdentity, !rendererWasCancelled {
        let cancellation = envelope(
          identity: rendererIdentity,
          operation: .cancelRequest,
          sequence: nextSequence,
          payload: nil
        )
        nextSequence += 1
        let acknowledgement = try await performTransition(cancellation, epoch: epoch)
        guard DiffBridgeValidator.validate(acknowledgement, matching: cancellation) == .accepted
        else { throw DiffRendererBridgeError.mismatchedAcknowledgement }
        rendererWasCancelled = true
      }
      let targetIdentity = identity
      pendingRendererIdentity = targetIdentity
      do {
        try await transport.configure(runtimeConfiguration(for: targetIdentity))
      } catch {
        if pendingRendererIdentity == targetIdentity { pendingRendererIdentity = nil }
        throw error
      }
      guard !isReleased, supersessionEpoch == epoch else {
        throw DiffRendererBridgeError.superseded
      }
      try await waitUntilRendererAdopts(targetIdentity)
      guard !isReleased, supersessionEpoch == epoch else {
        throw DiffRendererBridgeError.superseded
      }
      if identity == targetIdentity { return }
    }
  }

  private func waitForSupersession(of requestedIdentity: DiffRendererIdentity) async throws {
    if rendererIdentity == requestedIdentity, identity == requestedIdentity, isReady { return }
    guard supersessionWaiters.count < Self.maximumWaiters else {
      throw DiffRendererBridgeError.resourceLimitExceeded
    }
    let id = UUID()
    let adopted = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        supersessionWaiters.append((id, requestedIdentity, continuation))
      }
    } onCancel: {
      Task { await self.cancelSupersessionWaiter(id) }
    }
    try Task.checkCancellation()
    guard adopted else { throw DiffRendererBridgeError.superseded }
  }

  private func waitUntilRendererAdopts(_ expectedIdentity: DiffRendererIdentity) async throws {
    if rendererIdentity == expectedIdentity, pendingRendererIdentity == nil { return }
    guard adoptionWaiters.count < Self.maximumWaiters else {
      throw DiffRendererBridgeError.resourceLimitExceeded
    }
    let id = UUID()
    let adopted = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        adoptionWaiters.append((id, expectedIdentity, continuation))
      }
    } onCancel: {
      Task { await self.cancelAdoptionWaiter(id) }
    }
    try Task.checkCancellation()
    guard adopted else { throw DiffRendererBridgeError.superseded }
  }

  private func resumeAdoptionWaiters(for adoptedIdentity: DiffRendererIdentity) {
    let matching = adoptionWaiters.filter { $0.identity == adoptedIdentity }
    adoptionWaiters.removeAll { $0.identity == adoptedIdentity }
    matching.forEach { $0.continuation.resume(returning: true) }
  }

  private func finishSupersession(with adoptedIdentity: DiffRendererIdentity?) {
    supersessionDriverActive = false
    let waiters = supersessionWaiters
    supersessionWaiters.removeAll()
    waiters.forEach {
      $0.continuation.resume(returning: adoptedIdentity == $0.identity)
    }
  }

  private func cancelSupersessionWaiter(_ id: UUID) {
    guard let index = supersessionWaiters.firstIndex(where: { $0.id == id }) else { return }
    supersessionWaiters.remove(at: index).continuation.resume(returning: false)
  }

  private func cancelAdoptionWaiter(_ id: UUID) {
    guard let index = adoptionWaiters.firstIndex(where: { $0.id == id }) else { return }
    adoptionWaiters.remove(at: index).continuation.resume(returning: false)
  }

  private func waitUntilReady() async throws {
    guard !isReady else { return }
    guard readinessWaiters.count < Self.maximumWaiters else {
      throw DiffRendererBridgeError.resourceLimitExceeded
    }
    let id = UUID()
    let becameReady = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        if Task.isCancelled {
          continuation.resume(returning: false)
        } else {
          readinessWaiters.append((id, continuation))
        }
      }
    } onCancel: {
      Task { await self.cancelReadinessWaiter(id) }
    }
    try Task.checkCancellation()
    guard becameReady else { throw DiffRendererBridgeError.superseded }
  }

  private func cancelReadinessWaiter(_ id: UUID) {
    guard let index = readinessWaiters.firstIndex(where: { $0.id == id }) else { return }
    readinessWaiters.remove(at: index).continuation.resume(returning: false)
  }

  private func sendCurrent(
    operation: DiffRendererRequestOperation,
    payload: DiffRendererRequestPayload?
  ) async throws {
    guard !isReleased else { throw DiffRendererBridgeError.superseded }
    let token = deliveryToken
    try await acquireOutbound()
    defer { releaseOutbound() }
    try await send(operation: operation, payload: payload, token: token)
  }

  private func permits(_ intent: DiffRendererIntent) -> Bool {
    switch intent {
    case .navigate: capabilities.navigation
    case .copy: capabilities.copy
    case .selectFile, .changeFileRailFilter: capabilities.navigation
    case .requestFileDiff: true
    case .invokeFileAction: capabilities.fileAction
    case .discardHunk: capabilities.discardHunk
    case .requestCommentChip, .updateCommentChip, .removeCommentChip: capabilities.commentChip
    case .setCommentEditorFocus: true
    case .refreshChangesPane, .selectChangesPaneSourceMode,
      .setChangesPaneFileRailVisibility, .retryChangesPane:
      true
    }
  }

  private func fileActionIDs(in fileRail: DiffFileRailSnapshot?) -> Set<DiffOpaqueActionID> {
    Set(
      fileRail?.rows.flatMap {
        [$0.stageActionID, $0.unstageActionID].compactMap { $0 }
      } ?? []
    )
  }

  private func scheduleAction(
    _ intent: DiffRendererIntent,
    identity: DiffRendererIdentity,
    deliveryEpoch: UUID
  ) {
    actionTasks = actionTasks.filter { !$0.value.completion.isComplete }
    guard actionTasks.count < Self.maximumActionTasks else { return }
    let completion = DiffRendererActionTaskCompletion()
    let intentConsumer = intentConsumer
    let task = Task { [weak self] in
      defer { completion.complete() }
      guard !Task.isCancelled else { return }
      guard await self?.canConsumeAction(for: identity, deliveryEpoch: deliveryEpoch) == true else {
        return
      }
      guard !Task.isCancelled else { return }
      await intentConsumer.consume(intent, identity: identity)
    }
    actionTasks[UUID()] = DiffRendererActionTask(
      identity: identity, task: task, completion: completion)
  }

  private func cancelAndDrainActionTasks() async {
    let tasks = Array(actionTasks.values)
    actionTasks.removeAll()
    tasks.forEach { $0.task.cancel() }
    let deadline = ContinuousClock.now.advanced(by: Self.actionDrainTimeout)
    while tasks.contains(where: { !$0.completion.isComplete }), ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(5))
    }
  }

  private func canConsumeAction(
    for expectedIdentity: DiffRendererIdentity,
    deliveryEpoch: UUID
  ) -> Bool {
    !isReleased && identity == expectedIdentity && currentDeliveryEpoch == deliveryEpoch
  }

  private func ensureCurrentDelivery(
    _ epoch: UUID,
    token: UUID,
    document: DiffDocument
  ) throws {
    try Task.checkCancellation()
    guard !isReleased, token == deliveryToken, epoch == currentDeliveryEpoch,
      document.documentID == identity.documentID, document.generation == identity.generation
    else {
      throw DiffRendererBridgeError.superseded
    }
  }

  private func sendDelivery(
    operation: DiffRendererRequestOperation,
    payload: DiffRendererRequestPayload?,
    epoch: UUID,
    token: UUID,
    document: DiffDocument
  ) async throws {
    try ensureCurrentDelivery(epoch, token: token, document: document)
    try await send(operation: operation, payload: payload, token: token)
    try ensureCurrentDelivery(epoch, token: token, document: document)
  }

  private func send(
    operation: DiffRendererRequestOperation,
    payload: DiffRendererRequestPayload?,
    token: UUID
  ) async throws {
    guard token == deliveryToken else { throw DiffRendererBridgeError.superseded }
    let envelope = envelope(operation: operation, sequence: nextSequence, payload: payload)
    nextSequence += 1
    let acknowledgement = try await perform(envelope, token: token)
    guard DiffBridgeValidator.validate(acknowledgement, matching: envelope) == .accepted else {
      throw DiffRendererBridgeError.mismatchedAcknowledgement
    }
    guard token == deliveryToken else { throw DiffRendererBridgeError.superseded }
  }

  private func acquireOutbound() async throws {
    try Task.checkCancellation()
    guard outboundBusy else {
      outboundBusy = true
      return
    }
    guard outboundWaiters.count < Self.maximumWaiters else {
      throw DiffRendererBridgeError.resourceLimitExceeded
    }
    let id = UUID()
    let acquired = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        if Task.isCancelled {
          continuation.resume(returning: false)
        } else {
          outboundWaiters.append((id, continuation))
        }
      }
    } onCancel: {
      Task { await self.cancelOutboundWaiter(id) }
    }
    if Task.isCancelled {
      if acquired { releaseOutbound() }
      throw CancellationError()
    }
    guard acquired else { throw DiffRendererBridgeError.superseded }
  }

  private func perform(
    _ envelope: DiffRendererRequestEnvelope,
    token: UUID
  ) async throws -> DiffRendererAcknowledgement {
    let operation = transport.beginSend(envelope)
    guard !isReleased, token == deliveryToken else {
      operation.cancel()
      throw DiffRendererBridgeError.superseded
    }
    let id = UUID()
    currentOperation = (id, operation)
    defer {
      if currentOperation?.id == id { currentOperation = nil }
    }
    return try await operation.value()
  }

  private func performTransition(
    _ envelope: DiffRendererRequestEnvelope,
    epoch: UUID
  ) async throws -> DiffRendererAcknowledgement {
    let operation = transport.beginSend(envelope)
    guard !isReleased, supersessionEpoch == epoch else {
      operation.cancel()
      throw DiffRendererBridgeError.superseded
    }
    let id = UUID()
    currentOperation = (id, operation)
    defer {
      if currentOperation?.id == id { currentOperation = nil }
    }
    return try await operation.value()
  }

  private func cancelCurrentOperation() {
    let operation = currentOperation?.operation
    currentOperation = nil
    operation?.cancel()
  }

  private func clearCurrentProviderOperation(
    id: UUID,
    token: UUID,
    identity: DiffRendererIdentity
  ) -> Bool {
    guard currentProviderOperation?.id == id,
      currentProviderOperation?.token == token,
      currentProviderOperation?.identity == identity
    else {
      return false
    }
    currentProviderOperation = nil
    return true
  }

  private func cancelCurrentProviderOperation() {
    let operation = currentProviderOperation?.operation
    currentProviderOperation = nil
    operation?.cancel()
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

  private func cancelOutboundWaiter(_ id: UUID) {
    guard let index = outboundWaiters.firstIndex(where: { $0.id == id }) else { return }
    outboundWaiters.remove(at: index).continuation.resume(returning: false)
  }

  private func releaseOutbound() {
    guard !outboundWaiters.isEmpty else {
      outboundBusy = false
      return
    }
    outboundWaiters.removeFirst().continuation.resume(returning: true)
  }

  private func runtimeConfiguration(
    for identity: DiffRendererIdentity
  ) -> DiffRendererRuntimeConfiguration {
    DiffRendererRuntimeConfiguration(
      identity: identity,
      workerPoolSize: budgets.workerPoolSize,
      highlightCacheEntries: budgets.highlightCacheEntries,
      renderPolicy: budgets.renderPolicy
    )
  }

  private func batches(for files: [DiffFile], startingSequence: Int) throws -> [[DiffFile]] {
    var result: [[DiffFile]] = []
    var current: [DiffFile] = []
    for file in files {
      let safeFragments = try transportSafeFragments(
        file, sequence: startingSequence + result.count
      )
      for fragment in safeFragments {
        let candidate = current + [fragment]
        let encodedBytes = try encoder.encode(
          envelope(
            operation: .appendItems, sequence: startingSequence + result.count,
            payload: .items(candidate))
        ).count
        if candidate.count <= budgets.itemsPerBatch, encodedBytes <= budgets.encodedBatchBytes {
          current = candidate
          continue
        }
        if !current.isEmpty { result.append(current) }
        current = []
        let singleBytes = try encoder.encode(
          envelope(
            operation: .appendItems, sequence: startingSequence + result.count,
            payload: .items([fragment]))
        ).count
        if singleBytes <= budgets.encodedBatchBytes {
          current = [fragment]
        } else {
          result.append([fragment])
        }
      }
    }
    if !current.isEmpty { result.append(current) }
    return result
  }

  private func transportSafeFragments(
    _ file: DiffFile,
    sequence: Int
  ) throws -> [DiffFile] {
    try DiffRendererFileFragmenter(encodedBatchBytes: budgets.encodedBatchBytes).fragments(
      file,
      startingSequence: sequence,
      encodedBytes: encodedAppendBytes,
      fallback: { file }
    )
  }

  private func encodedAppendBytes(_ files: [DiffFile], sequence: Int) throws -> Int {
    try encoder.encode(
      envelope(operation: .appendItems, sequence: sequence, payload: .items(files))
    ).count
  }

  private var contentNormalizer: DiffRendererContentNormalizer {
    DiffRendererContentNormalizer(budgets: budgets)
  }

  private func envelope(
    operation: DiffRendererRequestOperation,
    sequence: Int,
    payload: DiffRendererRequestPayload?
  ) -> DiffRendererRequestEnvelope {
    envelope(identity: identity, operation: operation, sequence: sequence, payload: payload)
  }

  private func envelope(
    identity: DiffRendererIdentity,
    operation: DiffRendererRequestOperation,
    sequence: Int,
    payload: DiffRendererRequestPayload?
  ) -> DiffRendererRequestEnvelope {
    DiffRendererRequestEnvelope(
      protocolVersion: .current,
      requestID: identity.requestID,
      paneID: identity.paneID,
      documentID: identity.documentID,
      generation: identity.generation,
      sequence: sequence,
      operation: operation,
      payload: payload
    )
  }
}

private struct DiffRendererActionTask: Sendable {
  let identity: DiffRendererIdentity
  let task: Task<Void, Never>
  let completion: DiffRendererActionTaskCompletion
}

private final class DiffRendererActionTaskCompletion: @unchecked Sendable {
  private let lock = NSLock()
  private var didComplete = false

  var isComplete: Bool { lock.withLock { didComplete } }
  func complete() { lock.withLock { didComplete = true } }
}
