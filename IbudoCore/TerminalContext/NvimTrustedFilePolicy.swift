import Foundation

public struct NvimTrustedFilePolicy: Sendable, Equatable {
  public var registeredCWD: String?
  public var acceptedWorkspaceRoots: [String]
  public var currentFilePath: String?
  public var bufferFilePaths: [String]

  public init(
    registeredCWD: String?,
    acceptedWorkspaceRoots: [String] = [],
    currentFilePath: String? = nil,
    bufferFilePaths: [String] = []
  ) {
    self.registeredCWD = Self.trustedContextPath(registeredCWD)
    self.acceptedWorkspaceRoots =
      acceptedWorkspaceRoots
      .prefix(TerminalContextProviderDetailLimits.maxListCount)
      .compactMap(Self.trustedContextPath)
    self.currentFilePath = Self.trustedContextPath(currentFilePath)
    self.bufferFilePaths =
      bufferFilePaths
      .prefix(TerminalContextProviderDetailLimits.maxListCount)
      .compactMap(Self.trustedContextPath)
  }

  public func accepts(_ path: String) -> Bool {
    guard let path = Self.trustedContextPath(path) else {
      return false
    }

    if let currentFilePath, path == currentFilePath {
      return true
    }

    if bufferFilePaths.contains(path) {
      return true
    }

    if let registeredCWD, Self.path(path, isInside: registeredCWD) {
      return true
    }

    return acceptedWorkspaceRoots.contains { Self.path(path, isInside: $0) }
  }

  private static func trustedContextPath(_ path: String?) -> String? {
    guard let path, path.hasPrefix("/"), !path.contains("\0"), !path.contains("://") else {
      return nil
    }

    let normalized = (path as NSString).standardizingPath
    // Foundation may remove the /private prefix from macOS system paths.
    guard path == normalized || path == "/private" + normalized else { return nil }
    return normalized
  }

  private static func path(_ path: String, isInside root: String) -> Bool {
    path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
  }
}
