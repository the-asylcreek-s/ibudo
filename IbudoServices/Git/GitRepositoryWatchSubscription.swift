import Foundation
import IbudoCore

/// What a watch reports when the server no longer sees a repository at the bound root.
public let gitWatchInvalidRepositoryCode = "invalid_repository"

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
