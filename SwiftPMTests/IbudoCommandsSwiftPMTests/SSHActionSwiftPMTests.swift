import Foundation
import IbudoCommands
import IbudoCore
import Testing

@MainActor
struct SSHActionSwiftPMTests {
  @Test func copyFilesWithoutRuntimeIsUnavailableAndAbsentFromPalette() throws {
    let registry = try ActionRegistry.builtIns()
    let request = ActionRequest(id: "ssh.upload_files")
    let descriptor = try #require(registry.descriptor(for: request.id))
    #expect(descriptor.availability(request, .init()) == .unavailable(
      ActionUnavailable(reason: "SSH runtime is not available.", diagnosticCode: "missing_ssh_runtime")))
    #expect(!ActionDispatcher(registry: registry).canDispatch(request, context: .init()))
    #expect(!ActionRootSearchSource(registry: registry, shortcutLabels: [:])
      .rows(context: .empty).contains { $0.actionID == request.id })
  }

  @Test(arguments: [false, true])
  func copyFilesPaletteAndDispatchUseSessionAvailability(hasSession: Bool) throws {
    let registry = try ActionRegistry.builtIns(
      sshActions: SSHActionHandlers(
        uploadFilesAvailability: { _, _ in
          hasSession ? .available : .unavailable(
            ActionUnavailable(reason: "Connect to a managed SSH session to copy files.",
                              diagnosticCode: "ssh_upload_requires_managed_session"))
        },
        uploadFiles: { request, _, _ in
          #expect(hasSession)
          return .succeeded(ActionDispatchReceipt(actionID: request.id))
        }
      ))
    let request = ActionRequest(id: "ssh.upload_files")
    let descriptor = try #require(registry.descriptor(for: request.id))
    #expect(descriptor.context == .workspace)
    let localPane = PaneActionContext(id: "local-pane", index: 0, kind: .terminal, title: "Local")
    let context = ActionContextSnapshot(
      workspace: WorkspaceActionContext(id: "workspace", index: 0, name: "Workspace"),
      keyboardOwnerPane: localPane, selectedPane: localPane, deliveryTargetPane: localPane)
    let searchContext = RootSearchContext(
      capturedActionContext: context, activeContexts: [.workspace], paletteOpen: true)
    let dispatcher = ActionDispatcher(registry: registry)
    #expect(dispatcher.canDispatch(request, context: context) == hasSession)
    #expect(ActionRootSearchSource(registry: registry, shortcutLabels: [:])
      .rows(context: searchContext).contains { $0.actionID == request.id } == hasSession)
    let result = dispatcher.dispatch(request, context: context)
    if hasSession {
      #expect(result == .succeeded(ActionDispatchReceipt(actionID: request.id)))
    } else {
      guard case .unavailable(let unavailable) = result else {
        Issue.record("Copy files must reject dispatch without a managed session")
        return
      }
      #expect(unavailable.diagnosticCode == "ssh_upload_requires_managed_session")
    }
  }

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
        importOpenSSHConfig: recorder.importOpenSSHConfig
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
  }

  @Test func retiredManualActionsAreUnavailable() throws {
    let registry = try ActionRegistry.builtIns()
    let rows = ActionRootSearchSource(registry: registry, shortcutLabels: [:]).rows(context: .empty)
    for actionID in ["ssh.new_pane", "ssh.open_new_pane_modal", "ssh.view_remote_cwd_setup_guide"]
      as [ActionID]
    {
      #expect(registry.descriptor(for: actionID) == nil)
      #expect(!rows.contains { $0.actionID == actionID })
      #expect(
        !ActionDispatcher(registry: registry).canDispatch(
          ActionRequest(id: actionID), context: .init()))
    }
  }

  @Test func connectProfileDescriptorRequiresOnlyProfileIDAndStaysOutOfGenericSearch() throws {
    let registry = try ActionRegistry.builtIns(
      sshActions: SSHActionHandlers(
        resolveProfileIdentity: { _ in nil },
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
  }

  @Test func connectProfileReResolvesCurrentProfileAndCreatesImmutableIdentity() async throws {
    let profileID = UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!
    let current = try Self.profile(id: profileID, revision: 9, address: "edited.example.com")
    let recorder = SSHActionRecorder()
    recorder.profileIdentity = try SSHPaneLaunchIdentity(profile: current)
    let handlers = SSHActionHandlers(
      resolveProfileIdentity: recorder.resolveProfileIdentity,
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
      createPaneIdentity: { _, _ in
        created = true
        return .succeeded
      }
    )
    let request = ActionRequest(
      id: "ssh.connect_profile",
      payload: ["profile_id": .string(profileID.uuidString)]
    )
    let unavailablePreparation = try await unavailableHandlers.prepareConnectProfile(request)
    guard
      case .unavailable(let unavailable) = unavailableHandlers.connectPreparedProfile(
        unavailablePreparation,
        request,
        ActionContextSnapshot()
      )
    else {
      Issue.record("Expected unavailable profile")
      return
    }
    #expect(unavailable.diagnosticCode == "ssh_profile_unavailable")
    #expect(!created)

    let failedHandlers = SSHActionHandlers(
      resolveProfileIdentity: { _ in throw CancellationError() }

    )
    let failedPreparation = try await failedHandlers.prepareConnectProfile(request)
    guard
      case .failed(let lookupFailure) = failedHandlers.connectPreparedProfile(
        failedPreparation,
        request,
        ActionContextSnapshot()
      )
    else {
      Issue.record("Expected lookup failure")
      return
    }
    #expect(lookupFailure.diagnostic.diagnosticCode == "ssh_profile_lookup_failed")

    let handlers = SSHActionHandlers(
      resolveProfileIdentity: {
        _ in
        Issue.record("Malformed payload must not resolve")
        return nil
      },
      createPaneIdentity: { _, _ in
        Issue.record("Malformed payload must not create")
        return .succeeded
      }
    )
    let invalidPayloads: [[String: ActionPayload]] = [
      [:],
      ["profile_id": .string("not-a-uuid")],
    ]
    for payload in invalidPayloads {
      guard
        case .failed(let failure) = handlers.connectProfile(
          ActionRequest(id: "ssh.connect_profile", payload: payload),
          ActionContextSnapshot()
        )
      else {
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
    #expect(
      recorder.createdIdentities == [
        try SSHPaneLaunchIdentity(profile: revisionB),
        try SSHPaneLaunchIdentity(profile: revisionA),
      ])
    guard case .unavailable(let unavailable) = repeatedResult else {
      Issue.record("Expected consumed preparation to be unavailable")
      return
    }
    #expect(unavailable.diagnosticCode == "ssh_profile_unavailable")
  }

}

extension SSHActionSwiftPMTests {
  fileprivate static func profile(id: UUID, revision: UInt64, address: String) throws -> SSHProfile
  {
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
  private(set) var importContexts: [ActionContextSnapshot] = []
  private var storedResolvedIDs: [UUID] = []
  private var storedProfileIdentity: SSHPaneLaunchIdentity?
  private(set) var createdIdentities: [SSHPaneLaunchIdentity] = []

  var resolvedIDs: [UUID] { lock.withLock { storedResolvedIDs } }
  var profileIdentity: SSHPaneLaunchIdentity? {
    get { lock.withLock { storedProfileIdentity } }
    set { lock.withLock { storedProfileIdentity = newValue } }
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

extension SSHActionSwiftPMTests {
  fileprivate static func assertValid(_ result: ActionRequestValidationResult) {
    switch result {
    case .valid:
      break
    case .invalid(let failure):
      Issue.record("Expected valid action request, got \(failure)")
    }
  }
}
