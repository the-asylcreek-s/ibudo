import IbudoCommands
import IbudoCore
import Observation

@MainActor
@Observable
public final class SSHPickerIntentState {
  public var isPresented = false

  public init() {}

  public func open() {
    isPresented = true
  }

  public func clear() {
    isPresented = false
  }
}

public struct SSHPickerState: Equatable, Sendable {
  public var host: String
  public var user: String
  public var port: String
  public var failureMessage: String?

  public init(
    host: String = "",
    user: String = "",
    port: String = "",
    failureMessage: String? = nil
  ) {
    self.host = host
    self.user = user
    self.port = port
    self.failureMessage = failureMessage
  }

  public mutating func submit(
    dispatch: (ActionRequest) -> ActionDispatchResult,
    close: () -> Void
  ) {
    switch actionRequest() {
    case .success(let request):
      switch dispatch(request) {
      case .succeeded:
        failureMessage = nil
        close()
      case .failed(let failure):
        failureMessage = failure.message
      case .unavailable(let unavailable):
        failureMessage = unavailable.reason
      case .requiresConfirmation:
        failureMessage = "SSH action requires confirmation."
      }
    case .failure(let failure):
      failureMessage = failure.message
    }
  }

  public func actionRequest() -> Result<ActionRequest, SSHPickerValidationFailure> {
    let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedHost.isEmpty, trimmedHost == host, !trimmedHost.hasPrefix("-") else {
      return .failure(SSHPickerValidationFailure(message: "SSH host is invalid."))
    }

    var payload: [String: ActionPayload] = ["host": .string(trimmedHost)]
    let trimmedUser = user.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedUser.isEmpty {
      payload["user"] = .string(trimmedUser)
    }

    let trimmedPort = port.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedPort.isEmpty {
      guard let portValue = Int(trimmedPort), (1...65_535).contains(portValue) else {
        return .failure(SSHPickerValidationFailure(message: "SSH port is invalid."))
      }
      payload["port"] = .number(Double(portValue))
    }

    return .success(ActionRequest(id: "ssh.new_pane", payload: payload))
  }
}

public struct SSHPickerValidationFailure: Error, Equatable, Sendable {
  public var message: String

  public init(message: String) {
    self.message = message
  }
}
