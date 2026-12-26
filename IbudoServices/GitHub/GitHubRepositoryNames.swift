import IbudoCore
import os

/// The names GitHub answered with for the repositories it was asked about.
///
/// A remote can keep the name its repository had before a rename or a move. Git and GraphQL still
/// accept that name, and GraphQL answers with the one the repository has now. REST redirects it.
public enum GitHubRepositoryNames {
  private static let names =
    OSAllocatedUnfairLock<[GitHubRepositoryID: GitHubRepositoryID]>(initialState: [:])

  static func record(_ asked: GitHubRepositoryID, answer: GitHubRepositoryID) {
    names.withLock { $0[asked] = answer }
  }

  static func isKnown(_ repository: GitHubRepositoryID) -> Bool {
    names.withLock { $0[repository] != nil }
  }

  /// The repository under the name GitHub last answered with.
  public static func current(_ repository: GitHubRepositoryID) -> GitHubRepositoryID {
    names.withLock { $0[repository] ?? repository }
  }

  static func hasFormerName(_ repository: GitHubRepositoryID) -> Bool {
    names.withLock { $0.contains { $0.value == repository && $0.key != repository } }
  }
}
