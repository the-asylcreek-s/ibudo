import AppKit
import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore

@MainActor
struct TransferActionRuntime {
  let runtime: RuntimeReference

  var start: AsyncActionHandler {
    { request, context, confirmation, _ in
      let tool = LocalControlTransferApproval.sourceTool
      if confirmation == LocalControlTransferApproval.dispatchConfirmation, tool == nil {
        throw LocalControlRequestError(code: .approvalMismatch)
      }
      guard let runtime = runtime.runtime,
        let pane = context.commandDeliveryTargetPane ?? context.selectedOrCurrentPane,
        request.payload["pane_id"].map({ $0 == .string(pane.id.rawValue) }) ?? true
      else { return Self.unavailable }
      guard case .string(let encodedPaths)? = request.payload["source_paths"],
        let paths = try? JSONDecoder().decode([String].self, from: Data(encodedPaths.utf8)),
        (1...64).contains(paths.count), Set(paths).count == paths.count,
        paths.allSatisfy({ $0.hasPrefix("/") && !$0.utf8.contains(0) }),
        case .string(let destination)? = request.payload["destination"], destination.hasPrefix("/"),
        !destination.utf8.contains(0),
        case .string(let rawPolicy)? = request.payload["collision_policy"],
        let policy = SSHFileUploadCollisionPolicy(rawValue: rawPolicy),
        (policy == .replace) == (request.id == "transfer.start_replace")
      else { return Self.invalidRequest }
      do {
        guard
          let transferID = try await startTransfer(
            runtime: runtime, paths: paths, destination: destination, pane: pane,
            policy: policy, originWindowID: context.focusedWindowID, tool: tool)
        else { return Self.unavailable }
        return .succeeded(
          ActionDispatchReceipt(
            actionID: request.id, details: ["transfer_id": .string(transferID.uuidString)]))
      } catch let error as LocalControlRequestError {
        throw error
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        return Self.unavailable
      }
    }
  }

  private func startTransfer(
    runtime: IbudoRuntime, paths: [String], destination: String, pane: PaneActionContext,
    policy: SSHFileUploadCollisionPolicy, originWindowID: String?, tool: String?
  ) async throws -> UUID? {
    let paneID = pane.id
    let coordinator = runtime.resolveUploadPickerCoordinator()
    guard let tool else {
      return try await coordinator.startTransfer(
        paths: paths, destination: destination, paneID: paneID,
        policy: policy, originWindowID: originWindowID)
    }
    let registry = runtime.terminalRuntimeRegistry
    guard let session = try? registry.captureUploadSession(paneID) else { return nil }
    guard let parent = registry.uploadApprovalWindow(for: paneID),
      LocalControlTransferApproval.canPresent(in: parent)
    else {
      throw LocalControlTransferApproval.unavailable
    }
    let approval = LocalControlTransferApproval { request, deadline in
      try await LocalControlTransferApproval.present(request, deadline: deadline, parent: parent)
    }
    return try await LocalControlTransferApproval.startApprovedTransfer(
      sessionIsValid: { (try? registry.validateUploadSession(session)) != nil }
    ) {
      try await coordinator.startTransfer(
        paths: paths, destination: destination, paneID: paneID,
        policy: policy, originWindowID: String(parent.windowNumber), capturedSession: session
      ) { files in
        try await approval.authorize(
          .init(
            tool: tool, paths: files.map(\.path), profileLabel: session.option.label,
            sshAddress: session.approvalAddress, paneTitle: pane.title,
            destination: destination, policy: policy),
          matches: {
            registry.uploadApprovalWindow(for: paneID) === parent
              && (try? registry.validateUploadSession(session)) != nil
          })
      }
    }
  }

  var cancel: AsyncActionHandler {
    { request, _, _, _ in
      guard let transfer = transfer(request) else { return Self.unavailable }
      transfer.cancel()
      return .succeeded(ActionDispatchReceipt(actionID: request.id))
    }
  }

  var status: AsyncActionHandler {
    { request, _, _, _ in
      guard let transfer = transfer(request) else { return Self.unavailable }
      return .succeeded(
        ActionDispatchReceipt(
          actionID: request.id,
          details: [
            "transfer_id": .string(transfer.batchID.uuidString),
            "state": .string(Self.batchState(transfer)),
            "completed_count": .number(Double(transfer.completedCount)),
            "file_count": .number(Double(transfer.batchCount)),
            "transferred_bytes": .number(Double(transfer.transferred)),
          ]))
    }
  }

  static func batchState(_ transfer: UploadPickerModel) -> String {
    if transfer.results.contains(where: { $0.error == .unconfirmed }) { return "unconfirmed" }
    if transfer.cancelling { return "cancelling" }
    if transfer.running { return "running" }
    if transfer.results.contains(where: { $0.error == .cancelled }) { return "cancelled" }
    if transfer.results.contains(where: { $0.error != nil }) { return "failed" }
    return "completed"
  }

  private func transfer(_ request: ActionRequest) -> UploadPickerModel? {
    guard case .string(let value)? = request.payload["transfer_id"],
      let id = UUID(uuidString: value)
    else { return nil }
    return runtime.runtime?.uploadPickerCoordinator?.transfer(id: id)
  }

  private static var invalidRequest: ActionDispatchResult {
    .unavailable(
      ActionUnavailable(
        reason: "The file transfer request is invalid. It needs 1 to 64 different absolute "
          + "source paths, an absolute destination and a collision policy that fits the action.",
        diagnosticCode: "transfer_invalid_request"))
  }

  private static var unavailable: ActionDispatchResult {
    .unavailable(
      ActionUnavailable(
        reason: "The file transfer is unavailable.", diagnosticCode: "transfer_unavailable"))
  }
}
