import Foundation
import IbudoCore

public enum ServerGitHubRead: Sendable {
  public enum Selection: String, Sendable { case repository, currentBranch }

  case repository
  case list(filter: GitHubPullRequestFilter, selection: Selection)
  case current
  case detail(number: Int)
  case checks(number: Int, cursor: String?)
  /// Page one of the checks of several pull requests of the repository, in one request.
  case checksBatch(numbers: [Int])
  /// Page one of one pull request's checks with its reviews, requests and comment count.
  case statusDetail(number: Int)
  case head(fullRef: String, remote: String?)
  case createMetadata(field: GitHubCreateMetadataField, query: String?)
  case mergeAuthority(number: Int, baseRef: String? = nil)
  /// Fetches an allowlisted avatar image through the repository owner.
  case avatar(url: String)
  /// Resolves commit author avatar URLs for up to 64 commit OIDs through the repository owner.
  case commitAvatars(commits: [String])

  var method: String {
    switch self {
    case .repository: "repository"
    case .list: "list"
    case .current: "current"
    case .detail: "detail"
    case .checks: "checks"
    case .checksBatch: "checksBatch"
    case .statusDetail: "statusDetail"
    case .head: "head"
    case .createMetadata: "createMetadata"
    case .mergeAuthority: "mergeAuthority"
    case .avatar: "avatar"
    case .commitAvatars: "commitAvatars"
    }
  }
}

public struct ServerGitHubReadResult<Value: Decodable & Sendable>: Decodable, Sendable {
  public struct Repository: Decodable, Sendable {
    public let host: String
    public let nameWithOwner: String
  }

  public struct Rule: Codable, Sendable {
    public struct Parameters: Codable, Sendable {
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

  public struct Renamed: Decodable, Sendable {
    public let from: Repository
    public let to: Repository
  }

  public let rules: [Rule]?
  public let renamed: [Renamed]?
  public let repository: Repository
  public let headRef: String?
  public let headRepository: Repository?
  public let data: Value
}

struct ServerGitHubReadPayload: Encodable, Sendable {
  let scope: ServerGitHubScope
  let read: ServerGitHubRead

  private enum CodingKeys: String, CodingKey {
    case filter, selection, number, numbers, cursor, fullRef, remote, field, query, baseRef,
      avatarUrl, commits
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
    case .detail(let number), .statusDetail(let number):
      try fields.encode(number, forKey: .number)
    case .mergeAuthority(let number, let baseRef):
      try fields.encode(number, forKey: .number)
      try fields.encodeIfPresent(baseRef, forKey: .baseRef)
    case .checksBatch(let numbers):
      try fields.encode(numbers, forKey: .numbers)
    case .checks(let number, let cursor):
      try fields.encode(number, forKey: .number)
      try fields.encodeIfPresent(cursor, forKey: .cursor)
    case .head(let fullRef, let remote):
      try fields.encode(fullRef, forKey: .fullRef)
      try fields.encodeIfPresent(remote, forKey: .remote)
    case .createMetadata(let field, let query):
      try fields.encode(field.rawValue, forKey: .field)
      try fields.encodeIfPresent(query, forKey: .query)
    case .avatar(let url):
      try fields.encode(url, forKey: .avatarUrl)
    case .commitAvatars(let commits):
      try fields.encode(commits, forKey: .commits)
    }
  }
}

// The owner returns GitHub's data object. Preserve it for the existing GitHub
// decoders, which also validate URLs, refs and repository identities.
enum ServerGitHubJSON: Codable, Sendable {
  case object([String: Self]), array([Self]), string(String), number(Double), bool(Bool), null

  init(from decoder: Decoder) throws {
    let value = try decoder.singleValueContainer()
    if value.decodeNil() { self = .null }
    else if let object = try? value.decode([String: Self].self) { self = .object(object) }
    else if let array = try? value.decode([Self].self) { self = .array(array) }
    else if let string = try? value.decode(String.self) { self = .string(string) }
    else if let bool = try? value.decode(Bool.self) { self = .bool(bool) }
    else { self = .number(try value.decode(Double.self)) }
  }

  func encode(to encoder: Encoder) throws {
    var value = encoder.singleValueContainer()
    switch self {
    case .object(let object): try value.encode(object)
    case .array(let array): try value.encode(array)
    case .string(let string): try value.encode(string)
    case .number(let number): try value.encode(number)
    case .bool(let bool): try value.encode(bool)
    case .null: try value.encodeNil()
    }
  }

  func graphQLBody() throws -> Data {
    try JSONEncoder().encode(["data": self])
  }
}

extension ServerGitHubReadResult.Repository {
  func validatedID() throws -> GitHubRepositoryID {
    try GitHubRepositoryID(host: host, nameWithOwner: nameWithOwner)
  }
}
