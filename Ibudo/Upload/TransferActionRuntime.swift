import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore

@MainActor
struct TransferActionRuntime {
  let runtime: RuntimeReference

  var start: AsyncActionHandler {
    { request, context, _, _ in
      guard let runtime = runtime.runtime,
        let paneID = (context.commandDeliveryTargetPane ?? context.selectedOrCurrentPane)?.id,
        request.payload["pane_id"].map({ $0 == .string(paneID.rawValue) }) ?? true,
        case .string(let encodedPaths)? = request.payload["source_paths"],
        let paths = try? JSONDecoder().decode([String].self, from: Data(encodedPaths.utf8)),
        (1...64).contains(paths.count), Set(paths).count == paths.count,
        paths.allSatisfy({ $0.hasPrefix("/") && !$0.utf8.contains(0) }),
        case .string(let destination)? = request.payload["destination"], destination.hasPrefix("/"),
        !destination.utf8.contains(0),
        case .string(let rawPolicy)? = request.payload["collision_policy"],
        let policy = SSHFileUploadCollisionPolicy(rawValue: rawPolicy),
        (policy == .replace) == (request.id == "transfer.start_replace")
      else { return Self.unavailable }
      do {
        guard
          let transferID = try await runtime.resolveUploadPickerCoordinator().startTransfer(
            paths: paths, destination: destination, paneID: paneID,
            policy: policy, originWindowID: context.focusedWindowID
          )
        else { return Self.unavailable }
        return .succeeded(
          ActionDispatchReceipt(
            actionID: request.id, details: ["transfer_id": .string(transferID.uuidString)]))
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        return Self.unavailable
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

  private static var unavailable: ActionDispatchResult {
    .unavailable(
      ActionUnavailable(
        reason: "The file transfer is unavailable.", diagnosticCode: "transfer_unavailable"))
  }
}
