import Foundation
import IbudoCore

/// An execution context lasts only as long as its workflow. Child reads share its snapshot.
public enum GitHubEnvironmentScope {
  @TaskLocal public static var current: Snapshot?

  public static func contains(_ root: String) -> Bool {
    current?.root == GitRepositoryPath.canonicalRoot(root)
  }

  public static func withRoot<Value>(
    _ root: String, isolation: isolated (any Actor)? = #isolation,
    operation: () async throws -> Value
  ) async rethrows -> Value {
    if contains(root) { return try await operation() }
    return try await $current.withValue(Snapshot(root: root), operation: operation)
  }

  public actor Snapshot {
    public nonisolated let root: String
    private var resolution: Task<[String: String], Error>?

    init(root: String) {
      self.root = GitRepositoryPath.canonicalRoot(root)
    }

    public func environment(using resolver: any RepositoryEnvironmentResolving) async throws
      -> [String: String]
    {
      try Task.checkCancellation()
      let task: Task<[String: String], Error>
      if let resolution {
        task = resolution
      } else {
        task = Task { try await resolver.resolve(root: root) }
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
