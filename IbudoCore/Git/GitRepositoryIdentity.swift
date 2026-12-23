import Foundation

public enum GitRepositoryEndpoint: Sendable, Codable, Equatable, Hashable {
  case local
  case ssh(SSHPaneLaunchIdentity)

  public func hash(into hasher: inout Hasher) {
    switch self {
    case .local:
      hasher.combine(0)
    case .ssh(let identity):
      hasher.combine(1)
      switch identity {
      case .profile(let profileID, let revision, _):
        hasher.combine(profileID)
        hasher.combine(revision)
      }
    }
  }
}

public enum GitRepositoryPath {
  public static func canonicalRoot(_ repoRoot: String) -> String {
    URL(fileURLWithPath: repoRoot).resolvingSymlinksInPath().standardizedFileURL.path
  }

  public static func normalizedRoot(_ root: String, endpoint: GitRepositoryEndpoint) -> String {
    switch endpoint {
    case .local: canonicalRoot(root)
    case .ssh: lexicalRoot(root)
    }
  }

  /// The fewest trailing components of `path` that no other path in `paths` also ends with.
  public static func distinctName(_ path: String, among paths: [String]) -> String {
    let components = path.split(separator: "/")
    guard !components.isEmpty else { return path }
    let others = paths.map { $0.split(separator: "/") }.filter { $0 != components }
    let length =
      (1...components.count).first { length in
        !others.contains { $0.suffix(length) == components.suffix(length) }
      } ?? components.count
    return components.suffix(length).joined(separator: "/")
  }

  public static func lexicalRoot(_ root: String) -> String {
    var components: [Substring] = []
    for component in root.split(separator: "/") {
      switch component {
      case ".": continue
      case "..":
        if !components.isEmpty, components.last != ".." {
          components.removeLast()
        } else if !root.hasPrefix("/") {
          components.append(component)
        }
      default: components.append(component)
      }
    }
    return (root.hasPrefix("/") ? "/" : "") + components.joined(separator: "/")
  }
}

public struct GitRepositoryID: Sendable, Codable, Equatable, Hashable {
  public let endpoint: GitRepositoryEndpoint
  public let root: String

  /// The owning server has already resolved symlinks. Do not inspect the viewer filesystem.
  public init(serverCanonicalRoot: String) {
    self.endpoint = .local
    self.root = GitRepositoryPath.lexicalRoot(serverCanonicalRoot)
  }

  public init(root: String) {
    self.init(root: root, endpoint: .local)
  }

  public init(root: String, endpoint: GitRepositoryEndpoint) {
    self.endpoint = endpoint
    self.root = GitRepositoryPath.normalizedRoot(root, endpoint: endpoint)
  }

  private enum CodingKeys: String, CodingKey { case root, endpoint }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    // Encoded identities already carry a resolved root. Restore it without host I/O.
    self.endpoint =
      try values.decodeIfPresent(GitRepositoryEndpoint.self, forKey: .endpoint) ?? .local
    self.root = GitRepositoryPath.lexicalRoot(try values.decode(String.self, forKey: .root))
  }
}

/// A repository identity for consumers shared by multiple server installations.
public struct GitRepositoryKey: Sendable, Hashable {
  public let installationID: String
  public let repositoryID: GitRepositoryID

  public init(installationID: String, repositoryID: GitRepositoryID) {
    self.installationID = installationID
    self.repositoryID = repositoryID
  }
}

public struct GitRemoteExecutionReceipt: Sendable, Equatable {
  public let endpoint: GitRepositoryEndpoint
  public let terminalTarget: TerminalContextTarget
  public let repositoryRoot: String?

  public func hasSameConnection(as other: Self) -> Bool {
    endpoint == other.endpoint && terminalTarget.paneContentID == other.terminalTarget.paneContentID
      && terminalTarget.remoteConnectionGeneration
        == other.terminalTarget.remoteConnectionGeneration
      && terminalTarget.remoteCapabilitySessionID == other.terminalTarget.remoteCapabilitySessionID
  }

  public init?(
    endpoint: GitRepositoryEndpoint, terminalTarget: TerminalContextTarget,
    repositoryRoot: String? = nil
  ) {
    guard case .ssh = endpoint, terminalTarget.locality == .remote,
      terminalTarget.remoteConnectionGeneration != nil,
      terminalTarget.remoteCapabilitySessionID != nil
    else { return nil }
    self.endpoint = endpoint
    self.terminalTarget = terminalTarget
    self.repositoryRoot = repositoryRoot.map(GitRepositoryPath.lexicalRoot)
  }
}
