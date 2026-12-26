import Foundation
import IbudoCore
import os

/// The names GitHub answered with for the repositories it was asked about.
///
/// A remote can keep the name its repository had before a rename or a move. Git and GraphQL still
/// accept that name, and GraphQL answers with the one the repository has now. REST redirects it.
enum GitHubRepositoryNames {
  private static let names =
    OSAllocatedUnfairLock<[GitHubRepositoryID: GitHubRepositoryID]>(initialState: [:])

  static func record(_ asked: GitHubRepositoryID, answer: GitHubRepositoryID) {
    names.withLock { $0[asked] = answer }
  }

  static func isKnown(_ repository: GitHubRepositoryID) -> Bool {
    names.withLock { $0[repository] != nil }
  }

  /// The repository under the name GitHub last answered with.
  static func current(_ repository: GitHubRepositoryID) -> GitHubRepositoryID {
    names.withLock { $0[repository] ?? repository }
  }

  /// Where to fetch a repository from: its remote, or its own address when the remote has an HTTPS
  /// one from before a rename, because Ibudo's fetches over HTTPS follow no redirect.
  static func fetchSource(
    _ repository: GitHubRepositoryID, remote: String,
    runGit: ([String]) async -> GitCommandResult
  ) async -> String {
    let wasRenamed = names.withLock { names in
      names.contains { $0.value == repository && $0.key != repository }
    }
    guard wasRenamed else { return remote }
    let read = await runGit(["remote", "get-url", "--", remote])
    let url = String(decoding: read.stdout, as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard read.succeeded, url.hasPrefix("https://"),
      let named = try? GitHubPublishedHeadResolver.repositoryID(url),
      named != repository, current(named) == repository
    else { return remote }
    return address(repository)
  }

  static func address(_ repository: GitHubRepositoryID) -> String {
    "https://\(repository.host)/\(repository.nameWithOwner).git"
  }
}
