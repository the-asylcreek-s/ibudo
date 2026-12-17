import Foundation

public struct DatabaseRecovery {
  public init() {}

  public func canRecover(_ error: Error) -> Bool {
    let description = String(describing: error)

    return description.localizedCaseInsensitiveContains("file is not a database")
      || description.localizedCaseInsensitiveContains("database disk image is malformed")
      || description.localizedCaseInsensitiveContains("SQLite error 26")
  }
}
