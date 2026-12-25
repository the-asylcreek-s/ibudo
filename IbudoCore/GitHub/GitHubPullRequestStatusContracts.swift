import Foundation

public enum GitHubReviewOutcome: String, Codable, Sendable {
  case approved
  case changesRequested = "changes_requested"
  case dismissed
}

/// A reviewer's latest review that approved, asked for changes, or was dismissed.
public struct GitHubReview: Codable, Equatable, Sendable {
  public static let maximumBodyLength = 500

  /// `nil` for a deleted account.
  public let author: GitHubAuthor?
  public let outcome: GitHubReviewOutcome
  /// Only the status detail reports the time and the body.
  public let submittedAt: Date?
  public let body: String?

  public init(
    author: GitHubAuthor?, outcome: GitHubReviewOutcome, submittedAt: Date? = nil,
    body: String? = nil
  ) {
    self.author = author
    self.outcome = outcome
    self.submittedAt = submittedAt
    self.body = body.flatMap { $0.isEmpty ? nil : String($0.prefix(Self.maximumBodyLength)) }
  }
}

/// A check that needs attention; passed and skipped checks are only counted.
public struct GitHubCheck: Codable, Equatable, Hashable, Sendable {
  /// Declared in the order checks are listed.
  public enum Outcome: String, Codable, CaseIterable, Sendable {
    case failed
    case cancelled
    case running
  }

  public let name: String
  public let outcome: Outcome
  public let startedAt: Date?
  public let url: URL?

  /// A link that is not http or https is dropped.
  public init(name: String, outcome: Outcome, startedAt: Date? = nil, url: URL? = nil) {
    self.name = name
    self.outcome = outcome
    self.startedAt = startedAt
    self.url = url.flatMap { try? GitHubMetadataValidator.webURL($0, field: "checkURL") }
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      name: container.decode(String.self, forKey: .name),
      outcome: container.decode(Outcome.self, forKey: .outcome),
      startedAt: container.decodeIfPresent(Date.self, forKey: .startedAt),
      url: container.decodeIfPresent(URL.self, forKey: .url))
  }
}

public enum GitHubRequestedReviewer: Equatable, Sendable {
  case user(GitHubAuthor)
  case team(String)
  /// GitHub did not name who was asked, for example to a fine-grained token.
  case unnamed
}

public struct GitHubPullRequestStatusDetail: Equatable, Sendable {
  public let checks: GitHubCheckSummary
  public let reviews: [GitHubReview]
  public let requestedReviewers: [GitHubRequestedReviewer]
  public let commentCount: Int

  public init(
    checks: GitHubCheckSummary, reviews: [GitHubReview],
    requestedReviewers: [GitHubRequestedReviewer], commentCount: Int
  ) {
    self.checks = checks
    self.reviews = reviews
    self.requestedReviewers = requestedReviewers
    self.commentCount = commentCount
  }
}
