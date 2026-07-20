import Foundation
import IbudoCommands
import IbudoCore
import IbudoStorage
import Testing

@MainActor
struct SSHSecretInsertionActionSwiftPMTests {
  private static let actionIDs = [
    SSHSecretInsertionActionID.loginPassword,
    SSHSecretInsertionActionID.privateKeyPassphrase,
    SSHSecretInsertionActionID.administratorPassword,
  ]

  @Test
  func registersSecretInsertionActions() throws {
    let registry = try ActionRegistry.builtIns()
    let descriptors = registry.allDescriptors()

    #expect(
      descriptors.filter { $0.id == SSHSecretInsertionActionID.loginPassword }.count == 1)
    #expect(
      descriptors.filter { $0.id == SSHSecretInsertionActionID.privateKeyPassphrase }.count == 1)

    Self.assertDescriptor(
      try #require(registry.descriptor(for: SSHSecretInsertionActionID.loginPassword)),
      title: "Insert SSH Login Password"
    )
    Self.assertDescriptor(
      try #require(registry.descriptor(for: SSHSecretInsertionActionID.privateKeyPassphrase)),
      title: "Insert SSH Key Passphrase"
    )
    Self.assertDescriptor(
      try #require(registry.descriptor(for: SSHSecretInsertionActionID.administratorPassword)),
      title: "Insert SSH Administrator Password"
    )
  }

  @Test
  func registersAdministratorInsertionActionWithClosedPurpose() async throws {
    let recorder = PurposeRecorder(availablePurposes: [.administratorPassword])
    let registry = try registry(recorder: recorder)
    let request = ActionRequest(id: SSHSecretInsertionActionID.administratorPassword)
    let descriptor = try #require(registry.descriptor(for: request.id))

    Self.assertDescriptor(descriptor, title: "Insert SSH Administrator Password")
    #expect(descriptor.availability(request, .init()) == .available)

    let dispatcher = ActionDispatcher(registry: registry)
    #expect(dispatcher.requiresAsyncDispatch(request))
    #expect(
      try await dispatcher.dispatchAsync(request, context: .init())
        == .succeeded(ActionDispatchReceipt(actionID: request.id)))
    #expect(!recorder.availabilityPurposes.isEmpty)
    #expect(recorder.availabilityPurposes.allSatisfy { $0 == .administratorPassword })
    #expect(recorder.executedPurposes == [.administratorPassword])
  }

  @Test
  func closesAvailabilityAndExecutionOverIndependentPurposes() async throws {
    let recorder = PurposeRecorder(availablePurposes: [.loginPassword])
    let registry = try registry(recorder: recorder)
    let dispatcher = ActionDispatcher(registry: registry)
    let loginRequest = ActionRequest(id: SSHSecretInsertionActionID.loginPassword)
    let passphraseRequest = ActionRequest(id: SSHSecretInsertionActionID.privateKeyPassphrase)

    #expect(
      try #require(registry.descriptor(for: loginRequest.id)).availability(loginRequest, .init())
        == .available)
    #expect(
      try #require(registry.descriptor(for: passphraseRequest.id)).availability(
        passphraseRequest, .init())
        == .unavailable(PurposeRecorder.unavailable))
    #expect(recorder.availabilityPurposes == [.loginPassword, .privateKeyPassphrase])
    #expect(dispatcher.requiresAsyncDispatch(loginRequest))
    #expect(dispatcher.requiresAsyncDispatch(passphraseRequest))

    #expect(
      try await dispatcher.dispatchAsync(loginRequest, context: .init())
        == .succeeded(ActionDispatchReceipt(actionID: loginRequest.id)))
    recorder.availablePurposes = [.privateKeyPassphrase]
    #expect(
      try await dispatcher.dispatchAsync(passphraseRequest, context: .init())
        == .succeeded(ActionDispatchReceipt(actionID: passphraseRequest.id)))
    #expect(recorder.executedPurposes == [.loginPassword, .privateKeyPassphrase])
  }

  @Test
  func emptyActionsRemainDiscoverableAndRejectAllPayloadFields() throws {
    let registry = try registry(
      recorder: PurposeRecorder(availablePurposes: Set(SSHCredentialPurpose.allCases))
    )
    let rows = ActionRootSearchSource(registry: registry, shortcutLabels: [:]).rows(
      context: RootSearchContext(
        capturedActionContext: .init(), activeContexts: [.sshPane], paletteOpen: true))

    for actionID in Self.actionIDs {
      #expect(rows.filter { $0.actionID == actionID }.count == 1)
      Self.assertInvalid(
        registry.validate(ActionRequest(id: actionID, payload: ["purpose": .string("other")])),
        .unknownPayloadKey(actionID: actionID, key: "purpose")
      )
    }
  }

  @Test
  func actionsAreConfigurableButHaveNoDefaultBindings() throws {
    let registry = try ActionRegistry.builtIns()
    let configured = EffectiveShortcutMap.build(
      keymap: IbudoKeymap(bindings: [
        KeymapBinding(
          context: .sshPane,
          shortcut: Shortcut("cmd-shift-l"),
          value: .action(SSHSecretInsertionActionID.loginPassword, payload: [:])
        ),
        KeymapBinding(
          context: .sshPane,
          shortcut: Shortcut("cmd-shift-k"),
          value: .action(SSHSecretInsertionActionID.privateKeyPassphrase, payload: [:])
        ),
        KeymapBinding(
          context: .sshPane,
          shortcut: Shortcut("cmd-shift-a"),
          value: .action(SSHSecretInsertionActionID.administratorPassword, payload: [:])
        ),
      ]),
      registry: registry
    )

    #expect(configured.diagnostics.isEmpty)
    #expect(configured.conflictDiagnostics.isEmpty)
    #expect(
      configured.map.binding(for: Shortcut("cmd-shift-l"), in: .sshPane)?.actionID
        == SSHSecretInsertionActionID.loginPassword)
    #expect(
      configured.map.binding(for: Shortcut("cmd-shift-k"), in: .sshPane)?.actionID
        == SSHSecretInsertionActionID.privateKeyPassphrase)
    #expect(
      configured.map.binding(for: Shortcut("cmd-shift-a"), in: .sshPane)?.actionID
        == SSHSecretInsertionActionID.administratorPassword)
    for entry in IbudoKeymap.defaults.bindingEntries {
      #expect(!Self.actionIDs.contains(entry.value.actionID ?? ""))
    }
  }

  @Test
  func actionsHaveNoLocalControlRoute() throws {
    let registry = try ActionRegistry.builtIns()

    for actionID in Self.actionIDs {
      #expect(
        LocalControlActionAllowlist.decision(for: actionID, registry: registry)
          == .rejected(.notAllowlisted(canonicalID: actionID)))
    }
  }

  private static func assertDescriptor(_ descriptor: ActionDescriptor, title: String) {
    #expect(descriptor.title == title)
    #expect(descriptor.category == .ssh)
    #expect(descriptor.context == .sshPane)
    #expect(descriptor.payloadSchema == .empty)
    #expect(descriptor.sideEffects == [.mutatesExternalState])
    #expect(!descriptor.requiresConfirmation)
    #expect(descriptor.confirmationPrompt == nil)
    #expect(!descriptor.recordsActivity)
    #expect(descriptor.asyncHandler != nil)
  }

  private static func assertInvalid(
    _ result: ActionRequestValidationResult,
    _ expected: ActionRequestValidationFailure
  ) {
    guard case .invalid(let failure) = result else {
      Issue.record("Expected invalid action request")
      return
    }
    #expect(failure == expected)
  }

  private func registry(recorder: PurposeRecorder) throws -> ActionRegistry {
    try ActionRegistry.builtIns(
      sshActions: SSHActionHandlers(
        secretInsertionActions: SSHSecretInsertionActionHandlers(
          availability: { purpose, _, _ in recorder.availability(for: purpose) },
          execute: { purpose, request, _, _, _ in recorder.execute(purpose, request: request) }
        ),
        openPicker: {},
        createPane: { _ in .succeeded }
      ))
  }
}

private final class PurposeRecorder: @unchecked Sendable {
  static let unavailable = ActionUnavailable(
    reason: "Purpose unavailable.", diagnosticCode: "purpose_unavailable")

  private let lock = NSLock()
  private var storedAvailablePurposes: Set<SSHCredentialPurpose>
  private var storedAvailabilityPurposes: [SSHCredentialPurpose] = []
  private var storedExecutedPurposes: [SSHCredentialPurpose] = []

  init(availablePurposes: Set<SSHCredentialPurpose>) {
    storedAvailablePurposes = availablePurposes
  }

  var availablePurposes: Set<SSHCredentialPurpose> {
    get { lock.withLock { storedAvailablePurposes } }
    set { lock.withLock { storedAvailablePurposes = newValue } }
  }

  var availabilityPurposes: [SSHCredentialPurpose] {
    lock.withLock { storedAvailabilityPurposes }
  }

  var executedPurposes: [SSHCredentialPurpose] {
    lock.withLock { storedExecutedPurposes }
  }

  func availability(for purpose: SSHCredentialPurpose) -> ActionAvailability {
    lock.withLock {
      storedAvailabilityPurposes.append(purpose)
      return storedAvailablePurposes.contains(purpose) ? .available : .unavailable(Self.unavailable)
    }
  }

  func execute(
    _ purpose: SSHCredentialPurpose,
    request: ActionRequest
  ) -> ActionDispatchResult {
    lock.withLock { storedExecutedPurposes.append(purpose) }
    return .succeeded(ActionDispatchReceipt(actionID: request.id))
  }
}
