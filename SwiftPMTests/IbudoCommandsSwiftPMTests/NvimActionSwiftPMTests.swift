import Foundation
import IbudoCommands
import IbudoCore
import Testing

struct NvimActionSwiftPMTests {
  @Test
  func descriptorsRegisterNvimActionsWithBoundedPayloadSchemas() throws {
    let registry = try ActionRegistry.builtIns(nvimActions: Self.handlers())

    let openFile = try #require(registry.descriptor(for: "tool.nvim.open_file"))
    let openInIbudo = try #require(registry.descriptor(for: "tool.nvim.open_file_in_ibudo"))

    #expect(openFile.title == "Open File in nvim")
    #expect(openFile.category == .terminal)
    #expect(openFile.context == .terminalPane)
    #expect(openFile.payloadSchema.fields == [
      "path": ActionPayloadField(.string),
      "mode": ActionPayloadField(.string, required: false),
      "pane_id": ActionPayloadField(.string, required: false),
    ])
    #expect(openFile.sideEffects.contains(.mutatesExternalState))

    #expect(openInIbudo.title == "Open File in Ibudo")
    #expect(openInIbudo.category == .filePreview)
    #expect(openInIbudo.context == .terminalPane)
    #expect(openInIbudo.payloadSchema.fields == [
      "path": ActionPayloadField(.string),
      "source_label": ActionPayloadField(.string, required: false),
    ])
    #expect(openInIbudo.sideEffects.contains(.mutatesSession))
  }

  @Test
  func openFileDefaultsModeAndDispatchesInjectedRuntime() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)

    let result = handlers.openFile(
      ActionRequest(id: "tool.nvim.open_file", payload: ["path": .string("/repo/file.swift")]),
      ActionContextSnapshot()
    )

    #expect(result == .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file")))
    #expect(recorder.openFileRequests == [
      NvimOpenFileRequest(path: "/repo/file.swift", mode: .currentWindow, paneID: nil)
    ])
  }

  @Test
  func openFileAcceptsModeAndPaneID() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)

    let result = handlers.openFile(
      ActionRequest(
        id: "tool.nvim.open_file",
        payload: [
          "path": .string("/repo/file.swift"),
          "mode": .string("vertical_split"),
          "pane_id": .string("pane-1"),
        ]
      ),
      ActionContextSnapshot()
    )

    #expect(result == .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file")))
    #expect(recorder.openFileRequests == [
      NvimOpenFileRequest(path: "/repo/file.swift", mode: .verticalSplit, paneID: "pane-1")
    ])
  }

  @Test
  func openFileNormalizesLocalFileLocationBeforeDispatch() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)

    let result = handlers.openFile(
      ActionRequest(
        id: "tool.nvim.open_file",
        payload: ["path": .string("/repo/src/../file.swift")]
      ),
      ActionContextSnapshot()
    )

    #expect(result == .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file")))
    #expect(recorder.openFileRequests == [
      NvimOpenFileRequest(path: "/repo/file.swift", mode: .currentWindow, paneID: nil)
    ])
  }

  @Test
  func openFileRejectsNonStringPaneIDBeforeDispatch() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)

    let result = handlers.openFile(
      ActionRequest(
        id: "tool.nvim.open_file",
        payload: [
          "path": .string("/repo/file.swift"),
          "pane_id": .bool(true),
        ]
      ),
      ActionContextSnapshot()
    )

    Self.expectNvimFailure(result, code: "invalid_nvim_pane_id")
    #expect(recorder.openFileRequests.isEmpty)
  }

  @Test
  func openFileAvailabilityReceivesActionContextForRuntimeSelection() {
    let recorder = Recorder()
    let handlers = NvimActionHandlers(
      availability: { _, context in
        recorder.availabilityPaneIDs.append(context.commandDeliveryTargetPane?.id)
        return .available
      },
      openFile: { _ in .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file")) },
      openFileInIbudo: {
        _ in .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file_in_ibudo"))
      }
    )
    let descriptor = NvimActionHandlers.descriptors(actions: handlers)
      .first { $0.id == "tool.nvim.open_file" }!
    let context = ActionContextSnapshot(
      deliveryTargetPane: PaneActionContext(id: "pane-1", index: 0, kind: .terminal, title: "Terminal")
    )

    let availability = descriptor.availability(
      ActionRequest(id: "tool.nvim.open_file", payload: ["path": .string("/repo/file.swift")]),
      context
    )

    #expect(availability == .available)
    #expect(recorder.availabilityPaneIDs == ["pane-1"])
  }

  @Test
  func injectedHandlersReceiveActionContext() {
    let recorder = Recorder()
    let handlers = NvimActionHandlers(
      openFile: recorder.openFileWithContext,
      openFileInIbudo: recorder.openFileInIbudoWithContext
    )
    let context = ActionContextSnapshot(
      deliveryTargetPane: PaneActionContext(id: "pane-1", index: 0, kind: .terminal, title: "Terminal")
    )

    _ = handlers.openFile(
      ActionRequest(id: "tool.nvim.open_file", payload: ["path": .string("/repo/file.swift")]),
      context
    )
    _ = handlers.openFileInIbudo(
      ActionRequest(id: "tool.nvim.open_file_in_ibudo", payload: ["path": .string("/repo/file.swift")]),
      context
    )

    #expect(recorder.openFileContexts.map(\.commandDeliveryTargetPane?.id.rawValue) == ["pane-1"])
    #expect(recorder.openInIbudoContexts.map(\.commandDeliveryTargetPane?.id.rawValue) == ["pane-1"])
  }

  @Test
  func openFileRejectsInvalidModesAndPathsBeforeDispatch() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)

    let invalidMode = handlers.openFile(
      ActionRequest(
        id: "tool.nvim.open_file",
        payload: ["path": .string("/repo/file.swift"), "mode": .string("tab")]
      ),
      ActionContextSnapshot()
    )
    let invalidPath = handlers.openFile(
      ActionRequest(
        id: "tool.nvim.open_file",
        payload: ["path": .string("../file.swift")]
      ),
      ActionContextSnapshot()
    )

    Self.expectNvimFailure(invalidMode, code: "invalid_nvim_open_mode")
    Self.expectNvimFailure(invalidPath, code: "invalid_nvim_path")
    #expect(recorder.openFileRequests.isEmpty)
  }

  @Test
  func openInIbudoAcceptsDiagnosticSourceLabelWithoutBypassingPathValidation() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)

    let success = handlers.openFileInIbudo(
      ActionRequest(
        id: "tool.nvim.open_file_in_ibudo",
        payload: [
          "path": .string("/repo/README.md"),
          "source_label": .string("path_under_cursor"),
        ]
      ),
      ActionContextSnapshot()
    )
    let invalidPath = handlers.openFileInIbudo(
      ActionRequest(
        id: "tool.nvim.open_file_in_ibudo",
        payload: [
          "path": .string("ssh://host/repo/README.md"),
          "source_label": .string("explicit_path"),
        ]
      ),
      ActionContextSnapshot()
    )

    #expect(success == .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file_in_ibudo")))
    Self.expectNvimFailure(invalidPath, code: "invalid_nvim_path")
    #expect(recorder.openInIbudoRequests == [
      NvimOpenInIbudoRequest(path: "/repo/README.md", sourceLabel: "path_under_cursor")
    ])
  }

  @Test
  func unavailableRuntimeMapsToStableNvimDiagnosticCodes() {
    let dispatcher = ActionDispatcher(registry: try! ActionRegistry.builtIns())

    let openFile = dispatcher.dispatch(
      ActionRequest(id: "tool.nvim.open_file", payload: ["path": .string("/repo/file.swift")]),
      context: ActionContextSnapshot()
    )
    let openInIbudo = dispatcher.dispatch(
      ActionRequest(id: "tool.nvim.open_file_in_ibudo", payload: ["path": .string("/repo/file.swift")]),
      context: ActionContextSnapshot()
    )

    #expect(
      openFile == .unavailable(
        ActionUnavailable(
          reason: "Nvim runtime is not available.",
          diagnosticCode: NvimTerminalContextDiagnosticCode.instanceMissing.rawValue
        )))
    #expect(
      openInIbudo == .unavailable(
        ActionUnavailable(
          reason: "Nvim runtime is not available.",
          diagnosticCode: NvimTerminalContextDiagnosticCode.instanceMissing.rawValue
        )))
  }

  @Test
  func localControlResponsesMapNvimDiagnosticFailuresToStableCodes() {
    let invalidPath = LocalControlResponse.localControlDispatchResponse(
      requestID: "req_invalid_path",
      result: .failed(
        Self.failure(
          actionID: "tool.nvim.open_file_in_ibudo",
          diagnosticCode: NvimTerminalContextDiagnosticCode.pathOutsideTrustedContext.rawValue
        ))
    )
    let staleInstance = LocalControlResponse.localControlDispatchResponse(
      requestID: "req_stale",
      result: .failed(
        Self.failure(
          actionID: "tool.nvim.open_file",
          diagnosticCode: NvimTerminalContextDiagnosticCode.instanceStale.rawValue
        ))
    )
    let rpcUnavailable = LocalControlResponse.localControlDispatchResponse(
      requestID: "req_rpc_unavailable",
      result: .failed(
        Self.failure(
          actionID: "tool.nvim.open_file",
          diagnosticCode: NvimTerminalContextDiagnosticCode.rpcUnavailable.rawValue
        ))
    )
    let rpcRejected = LocalControlResponse.localControlDispatchResponse(
      requestID: "req_rpc_rejected",
      result: .failed(
        Self.failure(
          actionID: "tool.nvim.open_file",
          diagnosticCode: NvimTerminalContextDiagnosticCode.rpcRejected.rawValue,
          message: "nvim refused to edit readonly buffer"
        ))
    )
    let rpcTimeout = LocalControlResponse.localControlDispatchResponse(
      requestID: "req_rpc_timeout",
      result: .failed(
        Self.failure(
          actionID: "tool.nvim.open_file",
          diagnosticCode: "nvim_rpc_timeout"
        ))
    )
    let invalidPaneID = LocalControlResponse.localControlDispatchResponse(
      requestID: "req_invalid_pane_id",
      result: .failed(
        Self.failure(
          actionID: "tool.nvim.open_file",
          diagnosticCode: "invalid_nvim_pane_id"
        ))
    )

    #expect(invalidPath.error?.code == .invalidPayload)
    #expect(staleInstance.error?.code == .actionUnavailable)
    #expect(rpcUnavailable.error?.code == .actionUnavailable)
    #expect(rpcRejected.error?.code == .actionUnavailable)
    #expect(rpcRejected.error?.detail == "nvim refused to edit readonly buffer")
    #expect(rpcTimeout.error?.code == .timeout)
    #expect(invalidPaneID.error?.code == .invalidPayload)
  }

  private static func handlers(recorder: Recorder = Recorder()) -> NvimActionHandlers {
    NvimActionHandlers(
      openFile: recorder.openFile,
      openFileInIbudo: recorder.openFileInIbudo
    )
  }

  private static func expectNvimFailure(_ result: ActionDispatchResult, code: String) {
    guard case .failed(let failure) = result else {
      Issue.record("Expected failure, got \(result)")
      return
    }
    #expect(failure.diagnostic.domain == .terminal)
    #expect(failure.diagnostic.diagnosticCode == code)
  }

  private static func failure(
    actionID: ActionID,
    diagnosticCode: String,
    message: String? = nil
  ) -> ActionDispatchFailure {
    ActionDispatchFailure(
      message: message ?? diagnosticCode,
      diagnostic: ActionDispatchDiagnostic(
        actionID: actionID,
        domain: .terminal,
        severity: .error,
        recovery: .needsUserAction,
        message: message ?? diagnosticCode,
        diagnosticCode: diagnosticCode
      )
    )
  }
}

private final class Recorder: @unchecked Sendable {
  private(set) var openFileRequests: [NvimOpenFileRequest] = []
  private(set) var openInIbudoRequests: [NvimOpenInIbudoRequest] = []
  private(set) var openFileContexts: [ActionContextSnapshot] = []
  private(set) var openInIbudoContexts: [ActionContextSnapshot] = []
  var availabilityPaneIDs: [PaneContentID?] = []

  func openFile(_ request: NvimOpenFileRequest) -> ActionDispatchResult {
    openFileRequests.append(request)
    return .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file"))
  }

  func openFileWithContext(
    _ request: NvimOpenFileRequest,
    _ context: ActionContextSnapshot
  ) -> ActionDispatchResult {
    openFileRequests.append(request)
    openFileContexts.append(context)
    return .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file"))
  }

  func openFileInIbudo(_ request: NvimOpenInIbudoRequest) -> ActionDispatchResult {
    openInIbudoRequests.append(request)
    return .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file_in_ibudo"))
  }

  func openFileInIbudoWithContext(
    _ request: NvimOpenInIbudoRequest,
    _ context: ActionContextSnapshot
  ) -> ActionDispatchResult {
    openInIbudoRequests.append(request)
    openInIbudoContexts.append(context)
    return .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file_in_ibudo"))
  }
}
