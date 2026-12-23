import Foundation
import IbudoCore

public struct GitRepositoryDiscoveryContext: Sendable, Equatable, Hashable {
  public let endpoint: GitRepositoryEndpoint
  public let path: String

  public init(serverPath: String) {
    self.endpoint = .local
    self.path = GitRepositoryPath.lexicalRoot(serverPath)
  }

  public init(path: String, endpoint: GitRepositoryEndpoint = .local) {
    self.endpoint = endpoint
    self.path = GitRepositoryPath.normalizedRoot(path, endpoint: endpoint)
  }
}

public struct GitRepositoryDiscoverySelection: Sendable, Equatable {
  public let context: GitRepositoryDiscoveryContext
  public let repositoryID: GitRepositoryID

  public init(context: GitRepositoryDiscoveryContext, repositoryID: GitRepositoryID) {
    self.context = context
    self.repositoryID = repositoryID
  }
}

public struct GitRepositoryDiscoveryResult: Sendable, Equatable {
  public let context: GitRepositoryDiscoveryContext
  public let repositories: [GitRepositoryID]
  public let selectedRepositoryID: GitRepositoryID?
  public let error: GitContractError?

  public init(
    context: GitRepositoryDiscoveryContext,
    repositories: [GitRepositoryID],
    selection: GitRepositoryDiscoverySelection? = nil,
    error: GitContractError? = nil
  ) {
    self.context = context
    self.repositories = Array(Set(repositories.filter { $0.endpoint == context.endpoint }))
      .sorted {
        let left = $0.root.split(separator: "/").last.map(String.init) ?? $0.root
        let right = $1.root.split(separator: "/").last.map(String.init) ?? $1.root
        if left.lowercased() != right.lowercased() { return left.lowercased() < right.lowercased() }
        return $0.root < $1.root
      }
    if let selection, selection.context == context,
      self.repositories.contains(selection.repositoryID)
    {
      selectedRepositoryID = selection.repositoryID
    } else {
      selectedRepositoryID = self.repositories.first
    }
    self.error = error
  }
}

public protocol GitRepositoryDiscoveryBackend: Sendable {
  func verifiedRepositories(
    in context: GitRepositoryDiscoveryContext, requestID: GitRequestID
  ) async throws -> [GitRepositoryID]?
  func resolve(
    path: String, endpoint: GitRepositoryEndpoint, requestID: GitRequestID
  ) async -> GitRepositoryResolution
  func directChildDirectories(in context: GitRepositoryDiscoveryContext) async throws -> [String]
}

extension GitRepositoryDiscoveryBackend {
  public func verifiedRepositories(
    in context: GitRepositoryDiscoveryContext, requestID: GitRequestID
  ) async throws -> [GitRepositoryID]? { nil }
}

public struct GitRepositoryDiscoveryService: Sendable {
  private let backend: any GitRepositoryDiscoveryBackend

  public init(backend: any GitRepositoryDiscoveryBackend = GitLocalRepositoryDiscoveryBackend()) {
    self.backend = backend
  }

  public func discover(
    in context: GitRepositoryDiscoveryContext,
    selection: GitRepositoryDiscoverySelection? = nil,
    requestID: GitRequestID
  ) async throws -> GitRepositoryDiscoveryResult {
    try Task.checkCancellation()
    if let repositories = try await backend.verifiedRepositories(in: context, requestID: requestID)
    {
      return GitRepositoryDiscoveryResult(
        context: context, repositories: repositories, selection: selection)
    }
    let enclosing = await backend.resolve(
      path: context.path, endpoint: context.endpoint, requestID: requestID)
    if let repositoryID = enclosing.repositoryID, repositoryID.endpoint == context.endpoint {
      return GitRepositoryDiscoveryResult(context: context, repositories: [repositoryID])
    }
    guard enclosing.error?.code == .notARepository else {
      return GitRepositoryDiscoveryResult(
        context: context, repositories: [], error: enclosing.error)
    }
    let children = try await backend.directChildDirectories(in: context)
    let folder = GitRepositoryPath.normalizedRoot(context.path, endpoint: context.endpoint)
    var repositories: [GitRepositoryID] = []
    for child in children {
      try Task.checkCancellation()
      let lexicalChild = GitRepositoryPath.lexicalRoot(child)
      let parent = "/" + lexicalChild.split(separator: "/").dropLast().joined(separator: "/")
      guard GitRepositoryPath.normalizedRoot(parent, endpoint: context.endpoint) == folder
      else { continue }
      let resolution = await backend.resolve(
        path: child, endpoint: context.endpoint, requestID: requestID)
      guard let repositoryID = resolution.repositoryID,
        repositoryID.endpoint == context.endpoint,
        repositoryID.root == GitRepositoryPath.normalizedRoot(child, endpoint: context.endpoint)
      else { continue }
      repositories.append(repositoryID)
    }
    return GitRepositoryDiscoveryResult(
      context: context, repositories: repositories, selection: selection,
      error: repositories.isEmpty ? enclosing.error : nil)
  }
}

public struct GitLocalRepositoryDiscoveryBackend: GitRepositoryDiscoveryBackend {
  private let resolver: GitRepositoryResolver

  public init(resolver: GitRepositoryResolver = GitRepositoryResolver()) {
    self.resolver = resolver
  }

  public func resolve(
    path: String, endpoint: GitRepositoryEndpoint, requestID: GitRequestID
  ) async -> GitRepositoryResolution {
    guard endpoint == .local else {
      return .unavailable(error: GitErrorClassifier.remoteGitUnavailable(originalPath: path))
    }
    return await resolver.resolve(path: path, requestID: requestID)
  }

  public func directChildDirectories(in context: GitRepositoryDiscoveryContext) async throws
    -> [String]
  {
    guard context.endpoint == .local else { return [] }
    // A repository's top level always has a .git entry (a directory, or a file for worktrees and
    // submodules); skipping the rest keeps a large non-repository folder from spawning git per child.
    return try FileManager.default.contentsOfDirectory(
      at: URL(fileURLWithPath: context.path).resolvingSymlinksInPath(),
      includingPropertiesForKeys: [.isDirectoryKey]
    ).filter { try $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true }
      .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent(".git").path) }
      .map(\.path)
  }
}
