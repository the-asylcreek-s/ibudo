import Foundation
import IbudoCore
import os

/// An execution context lasts only as long as its workflow. Child reads share its snapshot.
public enum GitHubEnvironmentScope {
  public enum LeasePurpose: String, Sendable {
    case workflow = "github.workflow"
    case ownerRefresh = "github.owner_refresh"
    /// Only reads. Each git command takes the lease by itself, so that waiting for GitHub keeps
    /// nobody else out of the repository.
    case read = "github.read"
  }

  @TaskLocal public static var current: Snapshot?

  @TaskLocal public static var allowedFetchRepositories: [GitHubRepositoryID] = []

  @TaskLocal static var environmentResolver: (any RepositoryEnvironmentResolving)?

  private static let defaultEnvironmentResolverLock =
    OSAllocatedUnfairLock<(any RepositoryEnvironmentResolving)?>(initialState: nil)

  static var defaultEnvironmentResolver: (any RepositoryEnvironmentResolving)? {
    get { defaultEnvironmentResolverLock.withLock { $0 } }
    set { defaultEnvironmentResolverLock.withLock { $0 = newValue } }
  }

  public static func contains(_ repository: GitRepositoryID) -> Bool {
    current?.repositoryID == repository
  }
  public static func contains(_ root: String) -> Bool { contains(GitRepositoryID(root: root)) }

  public static func withRepository<Value>(
    _ repository: GitRepositoryID, backend: GitHubRemoteBackend? = nil, fresh: Bool = false,
    leasePurpose: LeasePurpose = .workflow,
    isolation: isolated (any Actor)? = #isolation, operation: () async throws -> Value
  ) async rethrows -> Value {
    if !fresh, contains(repository) { return try await operation() }
    let scope = Snapshot(
      repositoryID: repository,
      remoteBackend: backend?.repositoryID == repository ? backend : nil,
      isRead: leasePurpose == .read)
    let lease: ServerGitOperationScope?
    if leasePurpose != .read, let server = backend?.server, let binding = backend?.serverBinding,
      ServerGitOperationScope.current == nil
    {
      lease = ServerGitOperationScope(
        service: server, binding: binding, operationID: UUID().uuidString,
        purpose: leasePurpose.rawValue)
    } else {
      lease = nil
    }
    do {
      let value = try await ServerGitOperationScope.$current.withValue(
        lease ?? ServerGitOperationScope.current
      ) {
        try await $current.withValue(scope, operation: operation)
      }
      await scope.end()
      await lease?.end()
      return value
    } catch {
      await scope.end()
      await lease?.end()
      throw error
    }
  }

  public static func withRoot<Value>(
    _ root: String, isolation: isolated (any Actor)? = #isolation,
    operation: () async throws -> Value
  ) async rethrows -> Value {
    try await withRepository(GitRepositoryID(root: root), operation: operation)
  }

  public actor Snapshot {
    public nonisolated let repositoryID: GitRepositoryID
    public nonisolated let remoteBackend: GitHubRemoteBackend?
    nonisolated let isRead: Bool
    public nonisolated var root: String { repositoryID.root }
    private var context: Task<String, Error>?
    private var ended = false
    private var resolution: Task<[String: String], Error>?
    private var credentials: [String: Task<String, Error>] = [:]
    /// Local HTTP sessions shared by this workflow's requests, invalidated in `end()`.
    nonisolated let httpSessions = GitHubHTTPSessionPool()

    init(
      repositoryID: GitRepositoryID, remoteBackend: GitHubRemoteBackend? = nil,
      isRead: Bool = false
    ) {
      self.repositoryID = repositoryID
      self.remoteBackend = remoteBackend
      self.isRead = isRead
    }

    public func remoteContext() async throws -> String {
      try Task.checkCancellation()
      guard !ended, let remoteBackend else {
        throw GitHubHTTPFailure.environmentUnavailable
      }
      let task: Task<String, Error>
      if let context {
        task = context
      } else {
        task = Task {
          var request = GitHubRemoteRequest(method: .begin)
          request.correlationID = UUID().uuidString
          request.timeoutMS = 15_000
          let response = try await remoteBackend.perform(request)
          guard let value = response.result.context, !value.isEmpty, response.result.failure == nil
          else {
            throw response.result.failure.flatMap(GitHubHTTPFailure.init(rawValue:))
              ?? .environmentUnavailable
          }
          return value
        }
        context = task
      }
      return try await withTaskCancellationHandler {
        let value = try await task.value
        try Task.checkCancellation()
        guard !ended else { throw GitHubHTTPFailure.environmentUnavailable }
        return value
      } onCancel: {
        task.cancel()
      }
    }

    func end() async {
      guard !ended else { return }
      ended = true
      httpSessions.close()
      guard let context, let remoteBackend else { return }
      let token = try? await context.value
      guard let token else { return }
      var request = GitHubRemoteRequest(method: .end)
      request.context = token
      request.timeoutMS = 3_000
      // Cleanup must survive the caller's cancellation; it never performs an HTTP mutation.
      _ = await Task.detached { try? await remoteBackend.perform(request) }.value
    }

    public func token(
      host: String, environment: [String: String],
      using resolver: any GitHubCredentialResolving
    ) async throws -> String {
      try Task.checkCancellation()
      guard repositoryID.endpoint == .local, remoteBackend == nil else {
        throw GitHubHTTPFailure.environmentUnavailable
      }
      let task: Task<String, Error>
      if let existing = credentials[host] {
        task = existing
      } else {
        task = Task {
          try await GitHubMergeTiming.read("token") {
            try await resolver.token(host: host, root: root, environment: environment)
          }
        }
        credentials[host] = task
      }
      return try await withTaskCancellationHandler {
        let token = try await task.value
        try Task.checkCancellation()
        return token
      } onCancel: {
        task.cancel()
      }
    }

    public func environment(using resolver: any RepositoryEnvironmentResolving) async throws
      -> [String: String]
    {
      try Task.checkCancellation()
      guard repositoryID.endpoint == .local, remoteBackend == nil else {
        throw GitHubHTTPFailure.environmentUnavailable
      }
      let task: Task<[String: String], Error>
      if let resolution {
        task = resolution
      } else {
        let effectiveResolver =
          GitHubEnvironmentScope.environmentResolver
          ?? GitHubEnvironmentScope.defaultEnvironmentResolver
          ?? resolver
        task = Task {
          try await GitHubMergeTiming.read("environment") {
            try await effectiveResolver.resolve(root: root)
          }
        }
        resolution = task
      }
      return try await withTaskCancellationHandler {
        let value = try await task.value
        try Task.checkCancellation()
        return value
      } onCancel: {
        task.cancel()
      }
    }
  }
}
