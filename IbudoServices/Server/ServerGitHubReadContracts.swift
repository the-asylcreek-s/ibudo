import Foundation
import IbudoCore

public enum ServerGitHubRead: Sendable {
  public enum Selection: String, Sendable { case repository, currentBranch }

  case repository
  case list(filter: GitHubPullRequestFilter, selection: Selection)
  case current
  case detail(number: Int)
  case checks(number: Int, cursor: String?)
  case head(fullRef: String, remote: String?)
  case createMetadata(field: GitHubCreateMetadataField, query: String?)
  case mergeAuthority(number: Int)

  var method: String {
    switch self {
    case .repository: "repository"
    case .list: "list"
    case .current: "current"
    case .detail: "detail"
    case .checks: "checks"
    case .head: "head"
    case .createMetadata: "createMetadata"
    case .mergeAuthority: "mergeAuthority"
    }
  }
}

public struct ServerGitHubReadResult<Value: Decodable & Sendable>: Decodable, Sendable {
  public struct Repository: Decodable, Sendable {
    public let host: String
    public let nameWithOwner: String
  }

  public struct Rule: Decodable, Sendable {
    public struct Parameters: Decodable, Sendable {
      public let allowedMergeMethods: [String]?
      public let mergeMethod: String?

      private enum CodingKeys: String, CodingKey {
        case allowedMergeMethods = "allowed_merge_methods"
        case mergeMethod = "merge_method"
      }
    }

    public let type: String
    public let parameters: Parameters?
  }

  public let rules: [Rule]?
  public let repository: Repository
  public let headRef: String?
  public let headRepository: Repository?
  public let data: Value
}

struct ServerGitHubReadPayload: Encodable, Sendable {
  let scope: ServerGitHubScope
  let read: ServerGitHubRead

  private enum CodingKeys: String, CodingKey {
    case filter, selection, number, cursor, fullRef, remote, field, query
  }

  func encode(to encoder: Encoder) throws {
    try scope.encode(to: encoder)
    var fields = encoder.container(keyedBy: CodingKeys.self)
    switch read {
    case .repository, .current:
      break
    case .list(let filter, let selection):
      try fields.encode(filter.rawValue, forKey: .filter)
      try fields.encode(selection.rawValue, forKey: .selection)
    case .detail(let number), .mergeAuthority(let number):
      try fields.encode(number, forKey: .number)
    case .checks(let number, let cursor):
      try fields.encode(number, forKey: .number)
      try fields.encodeIfPresent(cursor, forKey: .cursor)
    case .head(let fullRef, let remote):
      try fields.encode(fullRef, forKey: .fullRef)
      try fields.encodeIfPresent(remote, forKey: .remote)
    case .createMetadata(let field, let query):
      try fields.encode(field.rawValue, forKey: .field)
      try fields.encodeIfPresent(query, forKey: .query)
    }
  }
}
