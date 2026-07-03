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
    guard Self.isLocalNormalizedAbsolutePath(path) else {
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
    guard let path, isLocalNormalizedAbsolutePath(path) else {
      return nil
    }

    return path
  }

  private static func isLocalNormalizedAbsolutePath(_ path: String) -> Bool {
    guard !path.isEmpty, path.first == "/", !path.contains("\0") else {
      return false
    }

    guard !path.contains("://") else {
      return false
    }

    return (path as NSString).standardizingPath == path
  }

  private static func path(_ path: String, isInside root: String) -> Bool {
    path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
  }
}
