import Foundation
import IbudoCore

extension ServerServiceClient {
  /// A direct read whose reply outgrew one response. The caller retries it through its exchange.
  static func isTooLarge(_ error: Error) -> Bool {
    switch error {
    case ServerServiceError.tooLarge: true
    case ServerServiceError.remote(let code, _): code == "too_large"
    default: false
    }
  }
}
