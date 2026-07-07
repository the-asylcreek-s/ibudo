import Foundation
import IbudoCommands
import IbudoCore
import Testing

@MainActor
struct FilePreviewActionSwiftPMTests {
  @Test
  func descriptorsRegisterPreviewAndFileTreeActions() throws {
    let registry = try ActionRegistry.builtIns(filePreviewActions: Self.handlers())

    let choose = try #require(registry.descriptor(for: "file_preview.choose_local_file"))
    let open = try #require(registry.descriptor(for: "file_preview.open"))
    let treeOpen = try #require(registry.descriptor(for: "file_tree.open_preview"))
    let refresh = try #require(registry.descriptor(for: "file_preview.refresh"))

    #expect(choose.title == "Open Local File Preview")
    #expect(choose.category == .filePreview)
    #expect(choose.context == .workspaceTab)
    #expect(choose.payloadSchema == .empty)
    #expect(choose.sideEffects.isEmpty)

    #expect(open.category == .filePreview)
    #expect(open.context == .workspaceTab)
    #expect(open.payloadSchema.fields["path"]?.isRequired == true)
    #expect(open.payloadSchema.fields["root_path"]?.isRequired == false)
    #expect(open.sideEffects.contains(.mutatesSession))

    #expect(treeOpen.category == .fileTree)
    #expect(treeOpen.context == .fileTreePanel)
    #expect(treeOpen.payloadSchema.fields["path"]?.isRequired == true)
    #expect(treeOpen.payloadSchema.fields["root_path"]?.isRequired == false)
    #expect(treeOpen.sideEffects.contains(.mutatesSession))

    #expect(refresh.category == .filePreview)
    #expect(refresh.context == .filePreviewPane)
    #expect(refresh.payloadSchema.fields["pane_id"]?.isRequired == false)
  }

  @Test
  func chooseLocalFileUsesInjectedChooserOnly() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)

    let result = handlers.chooseLocalFile(
      ActionRequest(id: "file_preview.choose_local_file"),
      ActionContextSnapshot()
    )

    #expect(result == .succeeded(ActionDispatchReceipt(actionID: "file_preview.choose_local_file")))
    #expect(recorder.didChooseLocalFile)
    #expect(recorder.createdLocations.isEmpty)
  }

  @Test
  func chooseLocalFileCanReturnInjectedUnavailableResult() {
    let unavailable = ActionUnavailable(
      reason: "Directories cannot be selected for direct preview.",
      diagnosticCode: "file_preview_directory_unavailable"
    )
    let handlers = Self.handlers(openChooser: { _ in .unavailable(unavailable) })

    let result = handlers.chooseLocalFile(
      ActionRequest(id: "file_preview.choose_local_file"),
      ActionContextSnapshot()
    )

    #expect(result == .unavailable(unavailable))
  }

  @Test
  func chooseLocalFileFailsOffMainThreadBeforeCallingChooser() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)
    let semaphore = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var offMainResult: ActionDispatchResult?

    Thread {
      offMainResult = handlers.chooseLocalFile(
        ActionRequest(id: "file_preview.choose_local_file"),
        ActionContextSnapshot()
      )
      semaphore.signal()
    }.start()

    semaphore.wait()

    guard case .failed(let failure) = offMainResult else {
      Issue.record("Expected failure, got \(String(describing: offMainResult))")
      return
    }
    #expect(failure.diagnostic.domain == .fileTree)
    #expect(failure.diagnostic.diagnosticCode == "file_preview_off_main_thread")
    #expect(!recorder.didChooseLocalFile)
  }

  @Test
  func openCreatesPreviewFromValidatedLocalFilePayload() throws {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)

    let result = handlers.open(
      ActionRequest(
        id: "file_preview.open",
        payload: ["path": .string("Sources/App.swift"), "root_path": .string("/repo")]
      ),
      ActionContextSnapshot()
    )

    let expectedLocation = try LocalFileLocation(path: "/repo/Sources/App.swift", rootPath: "/repo")

    #expect(result == .succeeded(ActionDispatchReceipt(actionID: "file_preview.open")))
    #expect(recorder.createdLocations == [expectedLocation])
  }

  @Test
  func fileTreeOpenPreviewUsesSameValidatedLocalFilePayload() throws {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)

    let result = handlers.open(
      ActionRequest(
        id: "file_tree.open_preview",
        payload: ["path": .string("/repo/README.md")]
      ),
      ActionContextSnapshot()
    )

    let expectedLocation = try LocalFileLocation(path: "/repo/README.md")

    #expect(result == .succeeded(ActionDispatchReceipt(actionID: "file_tree.open_preview")))
    #expect(recorder.createdLocations == [expectedLocation])
  }

  @Test
  func openRejectsRemoteAndRelativePayloadsBeforeCreatingPreview() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)

    let remote = handlers.open(
      ActionRequest(id: "file_preview.open", payload: ["path": .string("ssh://host/file")]),
      ActionContextSnapshot()
    )
    let relative = handlers.open(
      ActionRequest(id: "file_preview.open", payload: ["path": .string("README.md")]),
      ActionContextSnapshot()
    )

    Self.expectFileTreeFailure(remote, code: "invalid_file_preview_location")
    Self.expectFileTreeFailure(relative, code: "invalid_file_preview_location")
    #expect(recorder.createdLocations.isEmpty)
  }

  @Test
  func dispatcherReportsSchemaInvalidFilePreviewPayloadsInFileTreeDomain() throws {
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(filePreviewActions: Self.handlers())
    )

    let result = dispatcher.dispatch(
      ActionRequest(id: "file_preview.open"),
      context: ActionContextSnapshot()
    )

    guard case .failed(let failure) = result else {
      Issue.record("Expected failure, got \(result)")
      return
    }
    #expect(failure.diagnostic.domain == .fileTree)
    #expect(failure.diagnostic.diagnosticCode == "invalid_payload")
  }

  @Test
  func injectedDirectoryUnavailableDoesNotCreateSuccessfulPreview() {
    let unavailable = ActionUnavailable(
      reason: "Directories cannot be opened directly as file previews.",
      diagnosticCode: "file_preview_directory_unavailable"
    )
    let handlers = Self.handlers(createOrFocus: { _, _ in .unavailable(unavailable) })

    let result = handlers.open(
      ActionRequest(id: "file_preview.open", payload: ["path": .string("/repo")]),
      ActionContextSnapshot()
    )

    #expect(result == .unavailable(unavailable))
  }

  @Test
  func previewPaneActionsUseFocusedFilePreviewPaneByDefault() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)
    let context = ActionContextSnapshot(
      selectedPane: PaneActionContext(id: "preview-1", index: 0, kind: .filePreview, title: "README.md"),
      deliveryTargetPane: PaneActionContext(id: "preview-1", index: 0, kind: .filePreview, title: "README.md")
    )

    let result = handlers.refresh(ActionRequest(id: "file_preview.refresh"), context)

    #expect(result == .succeeded(ActionDispatchReceipt(actionID: "file_preview.refresh")))
    #expect(recorder.targetedActions == [
      TargetedAction(actionID: "file_preview.refresh", paneID: "preview-1")
    ])
  }

  @Test
  func previewPaneActionsUseExplicitPaneIDWhenProvided() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)

    let result = handlers.copyPath(
      ActionRequest(id: "file_preview.copy_path", payload: ["pane_id": .string("preview-2")]),
      ActionContextSnapshot()
    )

    #expect(result == .succeeded(ActionDispatchReceipt(actionID: "file_preview.copy_path")))
    #expect(recorder.targetedActions == [
      TargetedAction(actionID: "file_preview.copy_path", paneID: "preview-2")
    ])
  }

  @Test
  func revealInFinderUsesInjectedTargetedAction() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)

    let result = handlers.revealInFinder(
      ActionRequest(id: "file_preview.reveal_in_finder", payload: ["pane_id": .string("preview-2")]),
      ActionContextSnapshot()
    )

    #expect(result == .succeeded(ActionDispatchReceipt(actionID: "file_preview.reveal_in_finder")))
    #expect(recorder.targetedActions == [
      TargetedAction(actionID: "file_preview.reveal_in_finder", paneID: "preview-2")
    ])
  }

  @Test
  func openExternallyUsesInjectedTargetedAction() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)

    let result = handlers.openExternally(
      ActionRequest(id: "file_preview.open_externally", payload: ["pane_id": .string("preview-2")]),
      ActionContextSnapshot()
    )

    #expect(result == .succeeded(ActionDispatchReceipt(actionID: "file_preview.open_externally")))
    #expect(recorder.targetedActions == [
      TargetedAction(actionID: "file_preview.open_externally", paneID: "preview-2")
    ])
  }

  @Test
  func previewPaneActionsAreUnavailableWithoutFocusedFilePreviewOrExplicitPaneID() {
    let handlers = Self.handlers()

    let result = handlers.copySelection(
      ActionRequest(id: "file_preview.copy_selection"),
      ActionContextSnapshot(
        deliveryTargetPane: PaneActionContext(id: "terminal-1", index: 0, kind: .terminal, title: "Terminal")
      )
    )

    #expect(
      result == .unavailable(
        ActionUnavailable(
          reason: "No file preview pane is targeted.",
          diagnosticCode: "missing_file_preview_pane"
        )))
  }

  @Test
  func copySelectionUnavailableComesFromInjectedRuntimeState() {
    let unavailable = ActionUnavailable(
      reason: "No selected text is available.",
      diagnosticCode: "missing_file_preview_selection"
    )
    let handlers = Self.handlers(copySelection: { _ in .unavailable(unavailable) })
    let context = ActionContextSnapshot(
      selectedPane: PaneActionContext(id: "preview-1", index: 0, kind: .filePreview, title: "README.md"),
      deliveryTargetPane: PaneActionContext(id: "preview-1", index: 0, kind: .filePreview, title: "README.md")
    )

    let result = handlers.copySelection(ActionRequest(id: "file_preview.copy_selection"), context)

    #expect(result == .unavailable(unavailable))
  }

  @Test
  func copySelectionAvailabilityReflectsInjectedSelectionState() throws {
    let recorder = Recorder()
    let unavailable = ActionUnavailable(
      reason: "No selected text is available.",
      diagnosticCode: "missing_file_preview_selection"
    )
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        filePreviewActions: Self.handlers(
          recorder: recorder,
          copySelectionAvailability: { _ in .unavailable(unavailable) }
        ))
    )
    let context = ActionContextSnapshot(
      selectedPane: PaneActionContext(id: "preview-1", index: 0, kind: .filePreview, title: "README.md"),
      deliveryTargetPane: PaneActionContext(id: "preview-1", index: 0, kind: .filePreview, title: "README.md")
    )

    let availability = dispatcher.availability(
      ActionRequest(id: "file_preview.copy_selection"),
      context: context
    )
    let result = dispatcher.dispatch(
      ActionRequest(id: "file_preview.copy_selection"),
      context: context
    )

    #expect(availability == .unavailable(unavailable))
    #expect(result == .unavailable(unavailable))
    #expect(recorder.targetedActions.isEmpty)
  }

  private static func handlers(
    recorder: Recorder = Recorder(),
    openChooser: (@MainActor @Sendable (ActionContextSnapshot) -> FilePreviewActionResult)? = nil,
    createOrFocus: (
      @MainActor @Sendable (LocalFileLocation, ActionContextSnapshot) -> FilePreviewActionResult
    )? = nil,
    copySelectionAvailability: (
      @MainActor @Sendable (FilePreviewPaneActionTarget) -> ActionAvailability
    )? =
      nil,
    copySelection: (
      @MainActor @Sendable (FilePreviewPaneActionTarget) -> FilePreviewActionResult
    )? = nil
  ) -> FilePreviewActionHandlers {
    FilePreviewActionHandlers(
      openChooser: openChooser ?? recorder.openChooser,
      createOrFocusPreview: createOrFocus ?? recorder.createOrFocus,
      refresh: recorder.targetedAction,
      copyPath: recorder.targetedAction,
      copySelectionAvailability: copySelectionAvailability ?? { _ in .available },
      copySelection: copySelection ?? recorder.targetedAction,
      revealInFinder: recorder.targetedAction,
      openExternally: recorder.targetedAction
    )
  }

  private static func expectFileTreeFailure(_ result: ActionDispatchResult, code: String) {
    guard case .failed(let failure) = result else {
      Issue.record("Expected failure, got \(result)")
      return
    }
    #expect(failure.diagnostic.domain == .fileTree)
    #expect(failure.diagnostic.diagnosticCode == code)
  }
}

private struct TargetedAction: Equatable {
  let actionID: ActionID
  let paneID: String
}

private final class Recorder: @unchecked Sendable {
  private(set) var didChooseLocalFile = false
  private(set) var createdLocations: [LocalFileLocation] = []
  private(set) var targetedActions: [TargetedAction] = []

  func openChooser(context _: ActionContextSnapshot) -> FilePreviewActionResult {
    didChooseLocalFile = true
    return .succeeded
  }

  func createOrFocus(
    _ location: LocalFileLocation,
    context _: ActionContextSnapshot
  ) -> FilePreviewActionResult {
    createdLocations.append(location)
    return .succeeded
  }

  func targetedAction(_ target: FilePreviewPaneActionTarget) -> FilePreviewActionResult {
    targetedActions.append(TargetedAction(actionID: target.actionID, paneID: target.paneID))
    return .succeeded
  }
}
