import Foundation

public struct RemoteFileLocation: Sendable, Codable, Equatable, Hashable {
  public let sourcePaneContentID: PaneContentID
  public let launchIdentity: SSHPaneLaunchIdentity
  public let rootPath: String
  public let path: String

  public var sourceName: String?

  public var sourceLabel: String { sourceName ?? launchIdentity.displayLabel }

  /// Another file on the same host, through the same pane, connection and root.
  public func sibling(at path: String) -> RemoteFileLocation? {
    try? RemoteFileLocation(
      sourcePaneContentID: sourcePaneContentID, launchIdentity: launchIdentity,
      rootPath: rootPath, path: path, sourceName: sourceName)
  }

  public func reconnecting(
    sourcePaneContentID: PaneContentID, launchIdentity: SSHPaneLaunchIdentity, rootPath: String
  ) -> RemoteFileLocation? {
    let matches: Bool
    switch (self.launchIdentity, launchIdentity) {
    case (.profile(let oldID, _, let oldSnapshot), .profile(let newID, _, let newSnapshot)):
      matches = oldID == newID && oldSnapshot == newSnapshot
    }
    guard matches else { return nil }
    return try? RemoteFileLocation(
      sourcePaneContentID: sourcePaneContentID, launchIdentity: launchIdentity,
      rootPath: rootPath, path: path, sourceName: sourceName)
  }

  public init(
    sourcePaneContentID: PaneContentID, launchIdentity: SSHPaneLaunchIdentity,
    rootPath: String, path: String, sourceName: String? = nil
  ) throws {
    _ = try SSHRemoteFilesRequest(method: .stat, root: rootPath, path: path)
    self.sourcePaneContentID = sourcePaneContentID
    self.launchIdentity = launchIdentity
    self.rootPath = rootPath
    self.path = path
    self.sourceName = sourceName
  }

  /// The same file on the same source, whatever root it was opened under: a terminal that
  /// has since changed directory opens the same file under a different root.
  public func matchesSameFile(_ other: RemoteFileLocation) -> Bool {
    sourcePaneContentID == other.sourcePaneContentID
      && launchIdentity == other.launchIdentity
      && SSHRemoteFilesRequest.pathsEqual(path, other.path)
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.sourcePaneContentID == rhs.sourcePaneContentID
      && lhs.launchIdentity == rhs.launchIdentity
      && SSHRemoteFilesRequest.pathsEqual(lhs.rootPath, rhs.rootPath)
      && SSHRemoteFilesRequest.pathsEqual(lhs.path, rhs.path)
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(sourcePaneContentID)
    hasher.combine(Array(rootPath.utf8))
    hasher.combine(Array(path.utf8))
  }

  private enum CodingKeys: String, CodingKey {
    case sourcePaneContentID, launchIdentity, rootPath, path, sourceName
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      sourcePaneContentID: values.decode(PaneContentID.self, forKey: .sourcePaneContentID),
      launchIdentity: values.decode(SSHPaneLaunchIdentity.self, forKey: .launchIdentity),
      rootPath: values.decode(String.self, forKey: .rootPath),
      path: values.decode(String.self, forKey: .path),
      sourceName: values.decodeIfPresent(String.self, forKey: .sourceName)
    )
  }
}

public enum FilePreviewLocation: Sendable, Codable, Equatable, Hashable {
  case local(LocalFileLocation)
  case remote(RemoteFileLocation)

  public var local: LocalFileLocation? {
    guard case .local(let location) = self else { return nil }
    return location
  }

  public var remote: RemoteFileLocation? {
    guard case .remote(let location) = self else { return nil }
    return location
  }

  public var path: String {
    switch self {
    case .local(let location): location.path
    case .remote(let location): location.path
    }
  }

  public var rootPath: String? {
    switch self {
    case .local(let location): location.rootPath
    case .remote(let location): location.rootPath
    }
  }

  public func matchesSameFile(_ other: FilePreviewLocation) -> Bool {
    switch (self, other) {
    case (.local(let lhs), .local(let rhs)): lhs.matchesSameLocalFile(rhs)
    case (.remote(let lhs), .remote(let rhs)): lhs.matchesSameFile(rhs)
    default: false
    }
  }

  public func matchesSameLocalFile(_ other: LocalFileLocation) -> Bool {
    local?.matchesSameLocalFile(other) == true
  }

  private enum CodingKeys: String, CodingKey { case remote }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    if values.contains(.remote) {
      self = .remote(try values.decode(RemoteFileLocation.self, forKey: .remote))
    } else {
      self = .local(try LocalFileLocation(from: decoder))
    }
  }

  public func encode(to encoder: Encoder) throws {
    switch self {
    case .local(let location): try location.encode(to: encoder)
    case .remote(let location):
      var values = encoder.container(keyedBy: CodingKeys.self)
      try values.encode(location, forKey: .remote)
    }
  }
}
