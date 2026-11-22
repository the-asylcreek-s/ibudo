import Foundation
import IbudoCommands
import IbudoCore

@MainActor
final class LocalControlActionExecutions {
  var confirmations = LocalControlConfirmations()
  private var operations = LocalControlOperations()

  func challenge(
    for action: LocalControlNormalizedAction,
    prompt: ActionConfirmationPrompt,
    confirmation: ActionDispatchConfirmation
  ) -> LocalControlResponse {
    let token = confirmations.issue(binding: action.binding, confirmation: confirmation)
    return .success(
      requestID: action.requestID,
      data: [
        "status": .string("confirmation_required"),
        "confirmation_token": .string(token.uuidString),
        "expires_in_seconds": .number(Double(LocalControlConfirmations.ttlSeconds)),
        "prompt": .object([
          "title": .string(prompt.title),
          "message": .string(prompt.message),
          "destructive": .bool(prompt.destructive),
        ]),
      ],
      target: action.target.canonicalTargetHandles
    )
  }

  func response(
    for action: LocalControlNormalizedAction,
    result: ActionDispatchResult,
    createdHandles: [String: String] = [:]
  ) -> LocalControlResponse {
    if case .requiresConfirmation(let prompt) = result {
      return challenge(for: action, prompt: prompt, confirmation: .confirmed(prompt.id))
    }
    return .localControlDispatchResponse(
      requestID: action.requestID,
      result: result,
      canonicalTargetHandles: action.target.canonicalTargetHandles,
      createdHandles: createdHandles
    )
  }

  func start(
    _ action: LocalControlNormalizedAction,
    execute: @escaping @MainActor () async -> LocalControlResponse
  ) -> LocalControlResponse {
    guard let id = operations.start() else {
      return .failure(
        requestID: action.requestID, code: .controlUnavailable,
        diagnosticCode: "operation_capacity_reached")
    }
    Task {
      let result = await execute()
      let status: LocalControlOperations.Status
      if let error = result.error {
        status = .failed(error)
      } else if let data = result.data, data["status"] == .string("confirmation_required") {
        status = .failed(LocalControlErrorDetail(code: .confirmationRequired), continuation: data)
      } else {
        status = .succeeded(result.data ?? [:])
      }
      operations.finish(id, status: status)
    }
    return .success(
      requestID: action.requestID,
      data: [
        "operation_id": .string(id.uuidString),
        "status": .string("pending"),
      ],
      target: action.target.canonicalTargetHandles
    )
  }

  func status(requestID: String?, operationID: UUID) -> LocalControlResponse {
    guard let status = operations.status(operationID) else {
      return .failure(requestID: requestID, code: .operationNotFound)
    }
    var data: [String: LocalControlJSONValue] = ["operation_id": .string(operationID.uuidString)]
    switch status {
    case .pending: data["status"] = .string("pending")
    case .succeeded(let result):
      data["status"] = .string("succeeded")
      data["result"] = .object(result)
    case .failed(let error, let continuation):
      data["status"] = .string("failed")
      var detail: [String: LocalControlJSONValue] = [
        "code": .string(error.code.rawValue),
        "message": .string(error.message),
      ]
      detail["diagnostic_code"] = error.diagnosticCode.map(LocalControlJSONValue.string)
      detail["detail"] = error.detail.map(LocalControlJSONValue.string)
      data["error"] = .object(detail)
      if !continuation.isEmpty {
        data["confirmation"] = .object(continuation)
      }
    }
    return .success(requestID: requestID, data: data)
  }
}
