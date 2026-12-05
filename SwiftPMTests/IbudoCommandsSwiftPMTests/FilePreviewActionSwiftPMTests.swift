import Foundation
import IbudoCommands
import IbudoCore
import Testing

@MainActor
struct FilePreviewActionSwiftPMTests {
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
    #expect(recorder.createdLines == [nil])
  }

  @Test
  func openPassesTheLineToThePreview() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)

    let result = handlers.open(
      ActionRequest(
        id: "file_preview.open", payload: ["path": .string("/repo/a.swift"), "line": .number(42)]),
      ActionContextSnapshot()
    )

    #expect(result == .succeeded(ActionDispatchReceipt(actionID: "file_preview.open")))
    #expect(recorder.createdLines == [42])
  }

  @Test(arguments: [
    ActionPayload.number(0), .number(-3), .number(1.5), .number(.infinity), .string("42"), .null,
  ])
  func openRejectsAnInvalidLine(line: ActionPayload) {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)

    let result = handlers.open(
      ActionRequest(
        id: "file_preview.open", payload: ["path": .string("/repo/a.swift"), "line": line]),
      ActionContextSnapshot()
    )

    guard case .failed(let failure) = result else {
      Issue.record("Expected a failure, got \(result)")
      return
    }
    #expect(failure.diagnostic.diagnosticCode == "invalid_file_preview_location")
    #expect(recorder.createdLocations.isEmpty)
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
    let handlers = Self.handlers(createOrFocus: { _, _, _ in .unavailable(unavailable) })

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
  func openRemoteSiblingPassesPaneAndPathAndContextToTheRuntime() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)
    let context = ActionContextSnapshot(
      selectedPane: PaneActionContext(id: "other", index: 0, kind: .filePreview, title: "x"))

    let result = handlers.openRemoteSibling(
      ActionRequest(
        id: "file_preview.open_remote_sibling",
        payload: ["pane_id": .string("preview-2"), "path": .string("/srv/docs/a.md")]),
      context)

    #expect(
      result == .succeeded(ActionDispatchReceipt(actionID: "file_preview.open_remote_sibling")))
    #expect(recorder.siblings == [OpenedSibling(paneID: "preview-2", path: "/srv/docs/a.md")])
    #expect(recorder.siblingContextPaneIDs == ["other"])
  }

  @Test(arguments: [
    ["pane_id": ActionPayload.string("preview-2")],
    ["pane_id": ActionPayload.string("preview-2"), "path": ActionPayload.string("")],
    ["pane_id": ActionPayload.string("preview-2"), "path": ActionPayload.bool(true)],
  ])
  func openRemoteSiblingRejectsMissingOrInvalidPath(payload: [String: ActionPayload]) {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)

    let result = handlers.openRemoteSibling(
      ActionRequest(id: "file_preview.open_remote_sibling", payload: payload),
      ActionContextSnapshot())

    Self.expectFileTreeFailure(result, code: "invalid_file_preview_location")
    #expect(recorder.siblings.isEmpty)
  }

  @Test
  func openRemoteSiblingIsUnavailableWithoutAPreviewPane() {
    let handlers = Self.handlers()

    let request = ActionRequest(
      id: "file_preview.open_remote_sibling", payload: ["path": .string("/srv/a.md")])
    let result = handlers.openRemoteSibling(request, ActionContextSnapshot())

    #expect(
      result
        == .unavailable(
          ActionUnavailable(
            reason: "No file preview pane is targeted.", diagnosticCode: "missing_file_preview_pane"
          )))
    #expect(
      handlers.openRemoteSiblingAvailability(request, ActionContextSnapshot())
        == .unavailable(
          ActionUnavailable(
            reason: "No file preview pane is targeted.", diagnosticCode: "missing_file_preview_pane"
          )))
  }

  @Test
  func openRemoteSiblingIsRegisteredWithAPaneAndPathPayload() throws {
    let registry = try ActionRegistry.builtIns(filePreviewActions: Self.handlers())

    let descriptor = try #require(registry.descriptor(for: "file_preview.open_remote_sibling"))

    #expect(descriptor.category == .filePreview)
    #expect(descriptor.context == .filePreviewPane)
    #expect(
      descriptor.payloadSchema.fields == [
        "pane_id": ActionPayloadField(.string),
        "path": ActionPayloadField(.string),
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

  @Test
  func downloadRoutesToItsTargetAndHonoursAvailability() {
    let recorder = Recorder()
    let handlers = FilePreviewActionHandlers(
      openChooser: recorder.openChooser,
      createOrFocusPreview: { recorder.createOrFocus($0, line: $1, context: $2) },
      refresh: recorder.targetedAction,
      copyPath: recorder.targetedAction,
      copySelection: recorder.targetedAction,
      revealInFinder: recorder.targetedAction,
      openExternally: recorder.targetedAction,
      downloadAvailability: { $0.paneID == "remote" ? .available : .unavailable(ActionUnavailable(reason: "local", diagnosticCode: "local")) },
      download: recorder.targetedAction)
    let remote = ActionRequest(id: "file_preview.download", payload: ["pane_id": .string("remote")])
    let local = ActionRequest(id: "file_preview.download", payload: ["pane_id": .string("local")])

    #expect(handlers.downloadAvailability(remote, ActionContextSnapshot()) == .available)
    #expect(handlers.downloadAvailability(local, ActionContextSnapshot()) != .available)
    #expect(handlers.download(remote, ActionContextSnapshot()) == .succeeded(ActionDispatchReceipt(actionID: "file_preview.download")))
    #expect(recorder.targetedActions == [TargetedAction(actionID: "file_preview.download", paneID: "remote")])
    #expect(FilePreviewActionHandlers.unavailable.downloadAvailability(remote, ActionContextSnapshot()) != .available)
  }

  private static func handlers(
    recorder: Recorder = Recorder(),
    openChooser: (@MainActor @Sendable (ActionContextSnapshot) -> FilePreviewActionResult)? = nil,
    createOrFocus: (
      @MainActor @Sendable (LocalFileLocation, Int?, ActionContextSnapshot) -> FilePreviewActionResult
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
      createOrFocusPreview: createOrFocus ?? { recorder.createOrFocus($0, line: $1, context: $2) },
      refresh: recorder.targetedAction,
      copyPath: recorder.targetedAction,
      copySelectionAvailability: copySelectionAvailability ?? { _ in .available },
      copySelection: copySelection ?? recorder.targetedAction,
      revealInFinder: recorder.targetedAction,
      openExternally: recorder.targetedAction,
      openRemoteSibling: recorder.openSibling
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

private struct OpenedSibling: Equatable {
  let paneID: String
  let path: String
}

private final class Recorder: @unchecked Sendable {
  private(set) var didChooseLocalFile = false
  private(set) var createdLocations: [LocalFileLocation] = []
  private(set) var createdLines: [Int?] = []
  private(set) var targetedActions: [TargetedAction] = []
  private(set) var siblings: [OpenedSibling] = []
  private(set) var siblingContextPaneIDs: [String?] = []

  func openSibling(
    _ target: FilePreviewPaneActionTarget, path: String, context: ActionContextSnapshot
  ) -> FilePreviewActionResult {
    siblings.append(OpenedSibling(paneID: target.paneID, path: path))
    siblingContextPaneIDs.append(context.selectedPane?.id.rawValue)
    return .succeeded
  }

  func openChooser(context _: ActionContextSnapshot) -> FilePreviewActionResult {
    didChooseLocalFile = true
    return .succeeded
  }

  func createOrFocus(
    _ location: LocalFileLocation,
    line: Int?,
    context _: ActionContextSnapshot
  ) -> FilePreviewActionResult {
    createdLocations.append(location)
    createdLines.append(line)
    return .succeeded
  }

  func targetedAction(_ target: FilePreviewPaneActionTarget) -> FilePreviewActionResult {
    targetedActions.append(TargetedAction(actionID: target.actionID, paneID: target.paneID))
    return .succeeded
  }
}
