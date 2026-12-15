import Foundation
import IbudoCore

/// What a watch reports when the server no longer sees a repository at the bound root.
public let gitWatchInvalidRepositoryCode = "invalid_repository"

/// What an SSH repository's watch reports when its owner or helper cannot watch: the refresh falls back to polling.
public let gitWatchUnsupportedCode = "ssh_git_watch_unsupported"

/// What it reports when no connection to the repository's host can watch it right now.
public let gitWatchUnavailableCode = "ssh_git_watch_unavailable"

public enum GitRepositoryWatchStartOutcome: Sendable, Equatable {
  case started(at: Date)
  case failed(diagnosticCode: String)
}

public enum GitRepositoryWatchItem: Sendable, Equatable {
  case signal(GitRepositoryWatchSignal)
}

public protocol GitRepositoryWatchSubscription: Sendable {
  var items: AsyncStream<GitRepositoryWatchItem> { get }
  var startOutcome: GitRepositoryWatchStartOutcome { get }
  func stop()
}

/// A watch that never started, for a start that already failed.
public struct FailedGitRepositoryWatchSubscription: GitRepositoryWatchSubscription {
  public let startOutcome: GitRepositoryWatchStartOutcome

  public init(diagnosticCode: String) {
    startOutcome = .failed(diagnosticCode: diagnosticCode)
  }

  public var items: AsyncStream<GitRepositoryWatchItem> { AsyncStream { $0.finish() } }
  public func stop() {}
}

/// A connection to a repository's host that can watch it there. `repositoryID` is the coordinator's.
public protocol GitRepositoryWatchStarting: Sendable {
  func startWatching(
    _ repositoryID: GitRepositoryID, scope: GitRepositoryWatchScope
  ) async -> any GitRepositoryWatchSubscription
}
