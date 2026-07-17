import Foundation
import IbudoCommands
import IbudoCore
import Testing

@MainActor
struct SSHActionSwiftPMTests {
  @Test func importOpenSSHConfigIsPayloadFreeWorkspaceActionRoutedThroughActiveTab() throws {
    let recorder = SSHActionRecorder()
    let activeContext = ActionContextSnapshot(
      workspace: WorkspaceActionContext(id: "workspace-1", index: 0, name: "Workspace"),
      workspaceTab: WorkspaceTabContext(id: "tab-2", index: 1, title: "Production")
    )
    let registry = try ActionRegistry.builtIns(
      sshActions: SSHActionHandlers(
        importOpenSSHConfigAvailability: { _, context in
          context.workspaceTab?.id == "tab-2"
            ? .available
            : .unavailable(
              ActionUnavailable(reason: "No active workspace tab.", diagnosticCode: "missing_tab"))
        },
        importOpenSSHConfig: recorder.importOpenSSHConfig,
        openPicker: recorder.openPicker,
        createPane: recorder.createPane
      )
    )
    let descriptor = try #require(registry.descriptor(for: "ssh.import_openssh_config"))
    let dispatcher = ActionDispatcher(registry: registry)
    let request = ActionRequest(id: descriptor.id)

    #expect(descriptor.context == .workspace)
    #expect(descriptor.payloadSchema == .empty)
    #expect(dispatcher.canDispatch(request, context: activeContext))
    #expect(
      dispatcher.dispatch(request, context: activeContext)
        == .succeeded(ActionDispatchReceipt(actionID: "ssh.import_openssh_config")))
    #expect(recorder.importContexts == [activeContext])
    #expect(!recorder.didOpenPicker)
    #expect(recorder.createdIntents.isEmpty)
  }

  @Test func descriptorsSplitModalOpeningFromDirectPaneCreation() throws {
    let registry = try ActionRegistry.builtIns(
      sshActions: SSHActionHandlers(
        openPicker: {},
        createPane: { _ in .succeeded }
      )
    )
    let newPane = try #require(registry.descriptor(for: "ssh.new_pane"))
    let openModal = try #require(registry.descriptor(for: "ssh.open_new_pane_modal"))
    let source = ActionRootSearchSource(registry: registry, shortcutLabels: [:])

    let rows = source.rows(context: RootSearchContext.empty)

    #expect(newPane.title == "New SSH Pane")
    #expect(newPane.category == .ssh)
    #expect(newPane.context == .workspaceTab)
    #expect(Set(newPane.payloadSchema.fields.keys) == ["host", "user", "port"])
    #expect(newPane.payloadSchema.fields["host"]?.isRequired == true)
    #expect(newPane.payloadSchema.fields["user"]?.isRequired == false)
    #expect(newPane.payloadSchema.fields["port"]?.isRequired == false)

    #expect(openModal.title == "Open New SSH Pane Modal")
    #expect(openModal.category == .ssh)
    #expect(openModal.context == .workspaceTab)
    #expect(openModal.payloadSchema == .empty)
    #expect(openModal.sideEffects.isEmpty)
    #expect(!rows.contains { $0.actionID == "ssh.new_pane" })
    #expect(rows.contains { $0.actionID == "ssh.open_new_pane_modal" })
    Self.assertValid(registry.validate(ActionRequest(id: "ssh.open_new_pane_modal")))
  }

  @Test func connectProfileDescriptorRequiresOnlyProfileIDAndStaysOutOfGenericSearch() throws {
    let registry = try ActionRegistry.builtIns(
      sshActions: SSHActionHandlers(
        resolveProfileIdentity: { _ in nil },
        openPicker: {},
        createPane: { _ in .succeeded },
        createPaneIdentity: { _, _ in .succeeded }
      )
    )
    let descriptor = try #require(registry.descriptor(for: "ssh.connect_profile"))
    let rows = ActionRootSearchSource(registry: registry, shortcutLabels: [:])
      .rows(context: .empty)

    #expect(descriptor.title == "Connect SSH Profile")
    #expect(descriptor.category == .ssh)
    #expect(descriptor.context == .workspaceTab)
    #expect(Set(descriptor.payloadSchema.fields.keys) == ["profile_id"])
    #expect(descriptor.payloadSchema.fields["profile_id"]?.isRequired == true)
    #expect(!rows.contains { $0.actionID == "ssh.connect_profile" })
    #expect(rows.contains { $0.actionID == "ssh.open_new_pane_modal" })
  }

  @Test func connectProfileReResolvesCurrentProfileAndCreatesImmutableIdentity() async throws {
    let profileID = UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!
    let current = try Self.profile(id: profileID, revision: 9, address: "edited.example.com")
    let recorder = SSHActionRecorder()
    recorder.profileIdentity = try SSHPaneLaunchIdentity(profile: current)
    let handlers = SSHActionHandlers(
      resolveProfileIdentity: recorder.resolveProfileIdentity,
      openPicker: {},
      createPane: { _ in .succeeded },
      createPaneIdentity: recorder.createPane
    )

    let request = ActionRequest(
      id: "ssh.connect_profile",
      payload: ["profile_id": .string(profileID.uuidString)]
    )
    let preparation = try await handlers.prepareConnectProfile(request)
    let result = handlers.connectPreparedProfile(
      preparation,
      request,
      ActionContextSnapshot()
    )

    #expect(result == .succeeded(ActionDispatchReceipt(actionID: "ssh.connect_profile")))
    #expect(recorder.resolvedIDs == [profileID])
    #expect(recorder.createdIdentities == [try SSHPaneLaunchIdentity(profile: current)])
  }

  @Test @MainActor
  func connectProfileExecutesThroughRegisteredAsyncDispatcher() async throws {
    let profileID = UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!
    let current = try Self.profile(id: profileID, revision: 9, address: "edited.example.com")
    let recorder = SSHActionRecorder()
    recorder.profileIdentity = try SSHPaneLaunchIdentity(profile: current)
    let handlers = SSHActionHandlers(
      resolveProfileIdentity: recorder.resolveProfileIdentity,
      openPicker: {},
      createPane: { _ in .succeeded },
      createPaneIdentity: recorder.createPane
    )
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(sshActions: handlers)
    )
    let request = ActionRequest(
      id: "ssh.connect_profile",
      payload: ["profile_id": .string(profileID.uuidString)]
    )

    let result = try await dispatcher.dispatchAsync(
      request,
      context: ActionContextSnapshot()
    )

    #expect(result == .succeeded(ActionDispatchReceipt(actionID: "ssh.connect_profile")))
    #expect(recorder.resolvedIDs == [profileID])
    #expect(recorder.createdIdentities == [try SSHPaneLaunchIdentity(profile: current)])
  }

  @Test func connectProfileRejectsUnavailableMalformedAndFailedLookupsWithoutPane() async throws {
    let profileID = UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!
    var created = false
    let unavailableHandlers = SSHActionHandlers(
      resolveProfileIdentity: { _ in nil },
      openPicker: {},
      createPane: { _ in .succeeded },
      createPaneIdentity: { _, _ in created = true; return .succeeded }
    )
    let request = ActionRequest(
      id: "ssh.connect_profile",
      payload: ["profile_id": .string(profileID.uuidString)]
    )
    let unavailablePreparation = try await unavailableHandlers.prepareConnectProfile(request)
    guard case .unavailable(let unavailable) = unavailableHandlers.connectPreparedProfile(
      unavailablePreparation,
      request,
      ActionContextSnapshot()
    ) else {
      Issue.record("Expected unavailable profile")
      return
    }
    #expect(unavailable.diagnosticCode == "ssh_profile_unavailable")
    #expect(!created)

    let failedHandlers = SSHActionHandlers(
      resolveProfileIdentity: { _ in throw CancellationError() },
      openPicker: {},
      createPane: { _ in .succeeded }
    )
    let failedPreparation = try await failedHandlers.prepareConnectProfile(request)
    guard case .failed(let lookupFailure) = failedHandlers.connectPreparedProfile(
      failedPreparation,
      request,
      ActionContextSnapshot()
    ) else {
      Issue.record("Expected lookup failure")
      return
    }
    #expect(lookupFailure.diagnostic.diagnosticCode == "ssh_profile_lookup_failed")

    let handlers = SSHActionHandlers(
      resolveProfileIdentity: {
        _ in Issue.record("Malformed payload must not resolve"); return nil
      },
      openPicker: {},
      createPane: { _ in .succeeded },
      createPaneIdentity: { _, _ in Issue.record("Malformed payload must not create"); return .succeeded }
    )
    let invalidPayloads: [[String: ActionPayload]] = [
      [:],
      ["profile_id": .string("not-a-uuid")],
    ]
    for payload in invalidPayloads {
      guard case .failed(let failure) = handlers.connectProfile(
        ActionRequest(id: "ssh.connect_profile", payload: payload),
        ActionContextSnapshot()
      ) else {
        Issue.record("Expected payload failure")
        continue
      }
      #expect(failure.diagnostic.diagnosticCode == "ssh_invalid_profile_id")
    }
  }

  @Test func overlappingSameProfilePreparationsStayCoupledToTheirInvocation() async throws {
    let profileID = UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!
    let revisionA = try Self.profile(id: profileID, revision: 1, address: "a.example.com")
    let revisionB = try Self.profile(id: profileID, revision: 2, address: "b.example.com")
    let resolver = ControlledSSHIdentityResolver(
      identities: [
        try SSHPaneLaunchIdentity(profile: revisionA),
        try SSHPaneLaunchIdentity(profile: revisionB),
      ]
    )
    let recorder = SSHActionRecorder()
    let handlers = SSHActionHandlers(
      resolveProfileIdentity: resolver.resolve,
      openPicker: {},
      createPane: { _ in .succeeded },
      createPaneIdentity: recorder.createPane
    )
    let request = ActionRequest(
      id: "ssh.connect_profile",
      payload: ["profile_id": .string(profileID.uuidString)]
    )

    let preparationA = Task { try await handlers.prepareConnectProfile(request) }
    await resolver.waitForCallCount(1)
    let preparationB = Task { try await handlers.prepareConnectProfile(request) }
    await resolver.waitForCallCount(2)

    resolver.releaseCall(at: 1)
    let preparedB = try await preparationB.value
    let resultB = handlers.connectPreparedProfile(
      preparedB,
      request,
      ActionContextSnapshot()
    )

    resolver.releaseCall(at: 0)
    let preparedA = try await preparationA.value
    let resultA = handlers.connectPreparedProfile(
      preparedA,
      request,
      ActionContextSnapshot()
    )
    let repeatedResult = handlers.connectPreparedProfile(
      preparedA,
      request,
      ActionContextSnapshot()
    )

    #expect(resultA == .succeeded(ActionDispatchReceipt(actionID: "ssh.connect_profile")))
    #expect(resultB == .succeeded(ActionDispatchReceipt(actionID: "ssh.connect_profile")))
    #expect(recorder.createdIdentities == [
      try SSHPaneLaunchIdentity(profile: revisionB),
      try SSHPaneLaunchIdentity(profile: revisionA),
    ])
    guard case .unavailable(let unavailable) = repeatedResult else {
      Issue.record("Expected consumed preparation to be unavailable")
      return
    }
    #expect(unavailable.diagnosticCode == "ssh_profile_unavailable")
  }

  @Test func missingHostFailsWithoutOpeningPickerOrCreatingPane() {
    let recorder = SSHActionRecorder()
    let handlers = SSHActionHandlers(
      openPicker: recorder.openPicker,
      createPane: recorder.createPane
    )

    let result = handlers.newPane(ActionRequest(id: "ssh.new_pane"), ActionContextSnapshot())

    guard case .failed(let failure) = result else {
      Issue.record("Expected failure, got \(result)")
      return
    }
    #expect(failure.diagnostic.domain == .ssh)
    #expect(failure.diagnostic.diagnosticCode == "ssh_invalid_host")
    #expect(!recorder.didOpenPicker)
    #expect(recorder.createdIntents.isEmpty)
  }

  @Test func openNewPaneModalOpensPickerWithoutCreatingPane() {
    let recorder = SSHActionRecorder()
    let handlers = SSHActionHandlers(
      openPicker: recorder.openPicker,
      createPane: recorder.createPane
    )

    let result = handlers.openNewPaneModal(
      ActionRequest(id: "ssh.open_new_pane_modal"),
      ActionContextSnapshot()
    )

    #expect(result == .succeeded(ActionDispatchReceipt(actionID: "ssh.open_new_pane_modal")))
    #expect(recorder.didOpenPicker)
    #expect(recorder.createdIntents.isEmpty)
  }

  @Test func validPayloadCreatesPaneWithoutOpeningPicker() {
    let recorder = SSHActionRecorder()
    let handlers = SSHActionHandlers(
      openPicker: recorder.openPicker,
      createPane: recorder.createPane
    )

    let result = handlers.newPane(
      ActionRequest(
        id: "ssh.new_pane",
        payload: [
          "host": .string("prod"),
          "user": .string("deploy"),
          "port": .number(2222),
        ]),
      ActionContextSnapshot()
    )

    #expect(result == .succeeded(ActionDispatchReceipt(actionID: "ssh.new_pane")))
    #expect(!recorder.didOpenPicker)
    #expect(recorder.createdIntents == [
      SSHHostIntent(
        rawHost: "prod",
        requestedUser: "deploy",
        requestedPort: 2222
      )
    ])
  }

  @Test func invalidHostFailsBeforeCreatingPane() {
    let recorder = SSHActionRecorder()
    let handlers = SSHActionHandlers(
      openPicker: recorder.openPicker,
      createPane: recorder.createPane
    )

    let result = handlers.newPane(
      ActionRequest(id: "ssh.new_pane", payload: ["host": .string("-oProxyCommand=bad")]),
      ActionContextSnapshot()
    )

    guard case .failed(let failure) = result else {
      Issue.record("Expected failure, got \(result)")
      return
    }
    #expect(!recorder.didOpenPicker)
    #expect(recorder.createdIntents.isEmpty)
    #expect(failure.diagnostic.domain == .ssh)
    #expect(failure.diagnostic.diagnosticCode == "ssh_invalid_host")
  }

  @Test func hostWithBoundaryWhitespaceFailsBeforeCreatingPane() {
    let recorder = SSHActionRecorder()
    let handlers = SSHActionHandlers(
      openPicker: recorder.openPicker,
      createPane: recorder.createPane
    )

    let result = handlers.newPane(
      ActionRequest(id: "ssh.new_pane", payload: ["host": .string(" prod ")]),
      ActionContextSnapshot()
    )

    guard case .failed(let failure) = result else {
      Issue.record("Expected failure, got \(result)")
      return
    }
    #expect(!recorder.didOpenPicker)
    #expect(recorder.createdIntents.isEmpty)
    #expect(failure.diagnostic.domain == .ssh)
    #expect(failure.diagnostic.diagnosticCode == "ssh_invalid_host")
  }

  @Test func invalidPortFailsBeforeCreatingPane() {
    let recorder = SSHActionRecorder()
    let handlers = SSHActionHandlers(
      openPicker: {},
      createPane: recorder.createPane
    )

    let result = handlers.newPane(
      ActionRequest(
        id: "ssh.new_pane",
        payload: ["host": .string("prod"), "port": .number(70_000)]
      ),
      ActionContextSnapshot()
    )

    guard case .failed(let failure) = result else {
      Issue.record("Expected failure, got \(result)")
      return
    }
    #expect(recorder.createdIntents.isEmpty)
    #expect(failure.diagnostic.domain == .ssh)
    #expect(failure.diagnostic.diagnosticCode == "ssh_invalid_port")
  }

  @Test func hugePortFailsBeforeCreatingPane() {
    let recorder = SSHActionRecorder()
    let handlers = SSHActionHandlers(
      openPicker: {},
      createPane: recorder.createPane
    )

    let result = handlers.newPane(
      ActionRequest(
        id: "ssh.new_pane",
        payload: ["host": .string("prod"), "port": .number(Double.greatestFiniteMagnitude)]
      ),
      ActionContextSnapshot()
    )

    guard case .failed(let failure) = result else {
      Issue.record("Expected failure, got \(result)")
      return
    }
    #expect(recorder.createdIntents.isEmpty)
    #expect(failure.diagnostic.domain == .ssh)
    #expect(failure.diagnostic.diagnosticCode == "ssh_invalid_port")
  }
}

private extension SSHActionSwiftPMTests {
  static func profile(id: UUID, revision: UInt64, address: String) throws -> SSHProfile {
    try SSHProfile(
      id: id,
      profileRevision: revision,
      displayName: "Production",
      address: address,
      username: "deploy",
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 2)
    )
  }
}

private final class SSHActionRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private(set) var didOpenPicker = false
  private(set) var createdIntents: [SSHHostIntent] = []
  private(set) var importContexts: [ActionContextSnapshot] = []
  private var storedResolvedIDs: [UUID] = []
  private var storedProfileIdentity: SSHPaneLaunchIdentity?
  private(set) var createdIdentities: [SSHPaneLaunchIdentity] = []

  var resolvedIDs: [UUID] { lock.withLock { storedResolvedIDs } }
  var profileIdentity: SSHPaneLaunchIdentity? {
    get { lock.withLock { storedProfileIdentity } }
    set { lock.withLock { storedProfileIdentity = newValue } }
  }

  func openPicker() {
    didOpenPicker = true
  }

  func createPane(_ intent: SSHHostIntent) -> SSHPaneCreationResult {
    createdIntents.append(intent)
    return .succeeded
  }

  func createPane(
    _ identity: SSHPaneLaunchIdentity,
    _ context: ActionContextSnapshot
  ) -> SSHPaneCreationResult {
    createdIdentities.append(identity)
    return .succeeded
  }

  func resolveProfileIdentity(_ id: UUID) -> SSHPaneLaunchIdentity? {
    lock.withLock {
      storedResolvedIDs.append(id)
      return storedProfileIdentity
    }
  }

  func importOpenSSHConfig(_ context: ActionContextSnapshot) -> ActionDispatchResult {
    importContexts.append(context)
    return .succeeded(ActionDispatchReceipt(actionID: "ssh.import_openssh_config"))
  }
}

private final class ControlledSSHIdentityResolver: @unchecked Sendable {
  private let condition = NSCondition()
  private let identities: [SSHPaneLaunchIdentity]
  private var releasedCalls: Set<Int> = []
  private var calls = 0

  init(identities: [SSHPaneLaunchIdentity]) {
    self.identities = identities
  }

  func resolve(_ profileID: UUID) throws -> SSHPaneLaunchIdentity? {
    condition.lock()
    let index = calls
    calls += 1
    condition.broadcast()
    while !releasedCalls.contains(index) {
      condition.wait()
    }
    condition.unlock()
    return identities[index]
  }

  func waitForCallCount(_ expectedCount: Int) async {
    while !hasReachedCallCount(expectedCount) {
      await Task.yield()
    }
  }

  private func hasReachedCallCount(_ expectedCount: Int) -> Bool {
    condition.lock()
    defer { condition.unlock() }
    return calls >= expectedCount
  }

  func releaseCall(at index: Int) {
    condition.lock()
    releasedCalls.insert(index)
    condition.broadcast()
    condition.unlock()
  }
}

private extension SSHActionSwiftPMTests {
  static func assertValid(_ result: ActionRequestValidationResult) {
    switch result {
    case .valid:
      break
    case .invalid(let failure):
      Issue.record("Expected valid action request, got \(failure)")
    }
  }
}
