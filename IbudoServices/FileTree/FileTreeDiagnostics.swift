import Foundation
import IbudoCore

public enum LocalFileTreeResultState: String, Sendable, Codable, Equatable {
  case loaded
  case unavailable
  case failed
}

public struct LocalFileTreeDiagnostics: Sendable, Codable, Equatable {
  public static let maxPathLength = 256

  public var requestID: String
  public var workspaceID: String
  public var workspaceTabID: String
  public var sourcePaneContentID: String
  public var contextGeneration: Int
  public var rootPath: String
  public var directoryPath: String
  public var returnedRowCount: Int
  public var totalEntryCount: Int
  public var rowLimit: Int
  public var isLimited: Bool
  public var resultState: LocalFileTreeResultState
  public var executedOnMainThread: Bool

  public init(
    request: LocalFileTreeListRequest,
    returnedRowCount: Int,
    totalEntryCount: Int,
    rowLimit: Int,
    isLimited: Bool,
    resultState: LocalFileTreeResultState,
    executedOnMainThread: Bool
  ) {
    self.requestID = request.requestID.rawValue
    self.workspaceID = request.workspaceID.rawValue
    self.workspaceTabID = request.workspaceTabID.rawValue
    self.sourcePaneContentID = request.sourcePaneContentID.rawValue
    self.contextGeneration = request.contextGeneration.rawValue
    self.rootPath = Self.displayPath(request.rootPath)
    self.directoryPath = Self.displayPath(request.directoryPath)
    self.returnedRowCount = max(0, returnedRowCount)
    self.totalEntryCount = max(0, totalEntryCount)
    self.rowLimit = max(0, rowLimit)
    self.isLimited = isLimited
    self.resultState = resultState
    self.executedOnMainThread = executedOnMainThread
  }

  public static func displayPath(_ path: String) -> String {
    let home = FileManager.default.homeDirectoryForCurrentUser.path

    if path == home {
      return "~"
    }
    if path.hasPrefix(home + "/") {
      return sanitizePath("~/" + path.dropFirst(home.count + 1))
    }
    return sanitizePath(path)
  }

  private static func sanitizePath(_ path: String) -> String {
    SensitiveDataRedaction()
      .sanitizeNotificationText(redactURLCredentials(path), maxLength: maxPathLength)
  }

  private static func redactURLCredentials(_ path: String) -> String {
    var redacted = path
    if let regex = urlCredentialsRegex {
      let range = NSRange(redacted.startIndex..., in: redacted)
      redacted = regex.stringByReplacingMatches(
        in: redacted,
        options: [],
        range: range,
        withTemplate: "$1[redacted]@"
      )
    }
    if let regex = scpLikeCredentialsRegex {
      let range = NSRange(redacted.startIndex..., in: redacted)
      redacted = regex.stringByReplacingMatches(
        in: redacted,
        options: [],
        range: range,
        withTemplate: "$1[redacted]@"
      )
    }
    return redacted
  }

  private static let urlCredentialsRegex: NSRegularExpression? = {
    try? NSRegularExpression(pattern: #"([A-Za-z][A-Za-z0-9+.-]*://)[^/@\s]+@"#, options: [])
  }()

  private static let scpLikeCredentialsRegex: NSRegularExpression? = {
    try? NSRegularExpression(pattern: #"(^|\s)[^/\s@:]+:[^@\s]+@"#, options: [])
  }()
}
