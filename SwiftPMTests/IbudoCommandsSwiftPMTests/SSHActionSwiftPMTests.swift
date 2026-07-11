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

private final class SSHActionRecorder: @unchecked Sendable {
  private(set) var didOpenPicker = false
  private(set) var createdIntents: [SSHHostIntent] = []
  private(set) var importContexts: [ActionContextSnapshot] = []

  func openPicker() {
    didOpenPicker = true
  }

  func createPane(_ intent: SSHHostIntent) -> SSHPaneCreationResult {
    createdIntents.append(intent)
    return .succeeded
  }

  func importOpenSSHConfig(_ context: ActionContextSnapshot) -> ActionDispatchResult {
    importContexts.append(context)
    return .succeeded(ActionDispatchReceipt(actionID: "ssh.import_openssh_config"))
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
