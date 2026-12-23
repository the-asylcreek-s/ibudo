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

  @Test func connectProfileDescriptorTakesAProfileIDAndAnOptionalRevision() throws {
    let registry = try ActionRegistry.builtIns(sshActions: SSHActionHandlers())
    let descriptor = try #require(registry.descriptor(for: "ssh.connect_profile"))
    let rows = ActionRootSearchSource(registry: registry, shortcutLabels: [:])
      .rows(context: .empty)

    #expect(Set(descriptor.payloadSchema.fields.keys) == ["profile_id", "expected_revision", "cwd"])
    #expect(descriptor.payloadSchema.fields["cwd"]?.isRequired == false)
    #expect(descriptor.payloadSchema.fields["profile_id"]?.isRequired == true)
    #expect(descriptor.payloadSchema.fields["expected_revision"]?.isRequired == false)
    #expect(!rows.contains { $0.actionID == "ssh.connect_profile" })
  }

  @Test @MainActor
  func connectProfileDispatchesTheIDAndTheRevisionTheUserSaw() async throws {
    let profileID = UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!
    let recorder = SSHConnectRecorder()
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        sshActions: SSHActionHandlers(connectProfileAsync: recorder.connect)))
    let receipt = ActionDispatchReceipt(actionID: "ssh.connect_profile", details: ["pane_id": .string("p1")])
    recorder.result = .succeeded(receipt)

    for revision in [nil, "7"] as [String?] {
      var payload: [String: ActionPayload] = ["profile_id": .string(profileID.uuidString)]
      if let revision { payload["expected_revision"] = .string(revision) }
      let result = try await dispatcher.dispatchAsync(
        ActionRequest(id: "ssh.connect_profile", payload: payload), context: ActionContextSnapshot())
      #expect(result == .succeeded(receipt))
    }

    _ = try await dispatcher.dispatchAsync(
      ActionRequest(
        id: "ssh.connect_profile",
        payload: ["profile_id": .string(profileID.uuidString), "cwd": .string("/work/app")]),
      context: ActionContextSnapshot())

    #expect(
      recorder.calls == [
        Call(profileID: profileID, revision: nil), Call(profileID: profileID, revision: 7),
        Call(profileID: profileID, revision: nil, cwd: "/work/app"),
      ])
  }

  @Test @MainActor
  func connectProfileRefusesMalformedPayloadsBeforeAskingTheServer() async throws {
    let recorder = SSHConnectRecorder()
    let handlers = SSHActionHandlers(connectProfileAsync: recorder.connect)
    let id = UUID().uuidString
    let payloads: [([String: ActionPayload], String)] = [
      ([:], "ssh_invalid_profile_id"),
      (["profile_id": .string("not-a-uuid")], "ssh_invalid_profile_id"),
      (["profile_id": .string(id), "expected_revision": .string("0")], "ssh_invalid_revision"),
      (["profile_id": .string(id), "expected_revision": .string("-1")], "ssh_invalid_revision"),
      (["profile_id": .string(id), "expected_revision": .string("07")], "ssh_invalid_revision"),
      (["profile_id": .string(id), "expected_revision": .number(7)], "ssh_invalid_revision"),
    ]
    for (payload, code) in payloads {
      let result = try await handlers.connectProfileAsync(
        ActionRequest(id: "ssh.connect_profile", payload: payload), ActionContextSnapshot(),
        .none, { _ in .succeeded(ActionDispatchReceipt(actionID: "unused")) })
      guard case .failed(let failure) = result else {
        Issue.record("Expected a failure for \(payload)")
        continue
      }
      #expect(failure.diagnostic.diagnosticCode == code)
    }
    #expect(recorder.calls.isEmpty)
  }

  @Test func connectProfileSyncHandlerStaysUnavailable() throws {
    let handlers = SSHActionHandlers()
    let request = ActionRequest(
      id: "ssh.connect_profile", payload: ["profile_id": .string(UUID().uuidString)])
    guard case .unavailable(let unavailable) = handlers.connectProfile(request, ActionContextSnapshot())
    else {
      Issue.record("Expected unavailable")
      return
    }
    #expect(unavailable.diagnosticCode == "ssh_profile_unavailable")
  }
}

private struct Call: Equatable {
  let profileID: UUID
  let revision: UInt64?
  var cwd: String?
}

private final class SSHConnectRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: [Call] = []
  private var storedResult: ActionDispatchResult = .succeeded(ActionDispatchReceipt(actionID: "ssh.connect_profile"))

  var calls: [Call] { lock.withLock { stored } }
  var result: ActionDispatchResult {
    get { lock.withLock { storedResult } }
    set { lock.withLock { storedResult = newValue } }
  }

  func connect(
    _ profileID: UUID, _ revision: UInt64?, _ cwd: String?, _ context: ActionContextSnapshot
  ) async -> ActionDispatchResult {
    lock.withLock { stored.append(Call(profileID: profileID, revision: revision, cwd: cwd)) }
    return result
  }
}

private final class SSHActionRecorder: @unchecked Sendable {
  private(set) var importContexts: [ActionContextSnapshot] = []

  func importOpenSSHConfig(_ context: ActionContextSnapshot) -> ActionDispatchResult {
    importContexts.append(context)
    return .succeeded(ActionDispatchReceipt(actionID: "ssh.import_openssh_config"))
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
