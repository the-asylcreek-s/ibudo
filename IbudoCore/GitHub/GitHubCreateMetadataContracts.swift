public struct GitHubCreateMetadataOption: Identifiable, Equatable, Hashable, Sendable {
  public let value: String
  public let displayName: String

  public var id: String { value }

  public init(value: String, displayName: String) {
    self.value = value
    self.displayName = displayName
  }
}

public enum GitHubCreateMetadataField: String, Equatable, Sendable {
  case reviewer
  case assignee
  case label
}

public struct GitHubCreatePullRequestMetadata: Equatable, Sendable {
  public let reviewerHandles: [String]
  public let assigneeLogins: [String]
  public let labelNames: [String]

  public init(
    reviewerHandles: [String] = [], assigneeLogins: [String] = [],
    labelNames: [String] = []
  ) {
    self.reviewerHandles = reviewerHandles
    self.assigneeLogins = assigneeLogins
    self.labelNames = labelNames
  }

  public static let empty = GitHubCreatePullRequestMetadata()
}
