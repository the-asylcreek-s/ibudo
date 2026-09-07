import Foundation
import IbudoCore

internal enum RemoteToolActionResponse {
  private struct Payload: Decodable {
    let status: String?
    let code: String?
  }

  static func validate(kind: RemoteCapabilityMessageKind, payload: Data) throws {
    guard payload.count <= 1_024,
      let response = try? JSONDecoder().decode(Payload.self, from: payload)
    else { throw RemoteToolBridgeError.rejected }
    if kind == .response, response.status == "ok", response.code == nil { return }
    if kind == .error, let code = response.code,
      let accepted = RemoteToolHelperFailureCode(rawValue: code)
    {
      throw RemoteToolBridgeError.helperRejected(accepted)
    }
    throw RemoteToolBridgeError.rejected
  }
}
