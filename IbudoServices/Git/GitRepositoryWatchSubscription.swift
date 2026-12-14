import Foundation
import IbudoCore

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
