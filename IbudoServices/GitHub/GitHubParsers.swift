import Foundation
import IbudoCore

public enum GitHubParseError: Error, Equatable, Sendable {
  case malformedOutput
  case rowLimitExceeded
  case commandFailed
  case authorityUnavailable
}

public enum GitHubParsers {
  public struct ExactBaseMergeRules: Equatable, Sendable {
    let allowedMethods: Set<GitHubMergeMethod>?
    let requiresLinearHistory: Bool
    let queueMethod: GitHubMergeMethod?

    public static let unrestricted = Self(
      allowedMethods: nil, requiresLinearHistory: false, queueMethod: nil)
  }

  public static func repository(_ data: Data) throws -> GitHubResolvedRepository {
    try repository(decode(RepositoryWire.self, from: data))
  }

  /// Decodes a repository query response in one pass.
  static func resolvedRepository(
    graphQL data: Data, asked: GitHubRepositoryID, usesOwnerIdentity: Bool = false
  ) throws -> GitHubResolvedRepository {
    struct Root: Decodable {
      struct Viewer: Decodable { let login: String? }
      let viewer: Viewer?
      let repository: RepositoryWire?
    }
    let root = try graphQLData(Root.self, from: data)
    guard let login = root.viewer?.login, !login.isEmpty else {
      throw GitHubServiceError.authenticationRequired(candidateHost: asked.host)
    }
    guard var wire = root.repository else { throw GitHubServiceError.repositoryUnresolved }
    if usesOwnerIdentity { wire.nameWithOwner = asked.nameWithOwner }
    let repository: GitHubResolvedRepository
    do { repository = try Self.repository(wire) } catch { throw GitHubServiceError.malformedOutput }
    guard repository.id.host == asked.host else { throw GitHubServiceError.repositoryUnresolved }
    return repository
  }

  /// `nil` when the response has no such repository.
  static func pullRequestList(
    graphQL data: Data, repository: GitHubRepositoryID, includesAvatars: Bool
  ) throws -> [GitHubPullRequestSummary]? {
    struct Repository: Decodable {
      struct Connection: Decodable { let nodes: [PullRequestWire] }
      let pullRequests: Connection
    }
    guard let wires = try graphQLRepository(Repository.self, from: data)?.pullRequests.nodes else {
      return nil
    }
    guard wires.count <= 30 else { throw GitHubParseError.rowLimitExceeded }
    return try wires.map { try pullRequest($0, repository: repository, includesAvatars: includesAvatars) }
  }

  /// The outer `nil` means the repository is missing; the inner one, the pull request.
  static func pullRequestDetail(
    graphQL data: Data, repository: GitHubRepositoryID, includesAvatars: Bool
  ) throws -> GitHubPullRequestSummary?? {
    struct Repository: Decodable { let pullRequest: PullRequestWire? }
    guard let value = try graphQLRepository(Repository.self, from: data) else { return nil }
    return .some(
      try value.pullRequest.map {
        try pullRequest($0, repository: repository, includesAvatars: includesAvatars)
      })
  }

  static func graphQLRepository<Value: Decodable>(
    _ type: Value.Type, from data: Data
  ) throws -> Value? {
    try graphQLData(GraphQLRepositoryWire<Value>.self, from: data).repository
  }

  /// Envelope errors fail like malformed output, as they do for the dictionary reads. A missing
  /// repository is an answer, which callers see as no `repository`.
  private static func graphQLData<Value: Decodable>(
    _ type: Value.Type, from data: Data
  ) throws -> Value {
    let response = try decode(GraphQLResponseWire<Value>.self, from: data)
    guard response.errors?.allSatisfy(\.isMissingRepository) ?? true, let value = response.data
    else {
      throw GitHubParseError.malformedOutput
    }
    return value
  }

  private static func repository(_ wire: RepositoryWire) throws -> GitHubResolvedRepository {
    guard let parsedURL = URL(string: wire.url),
      let branchValue = wire.defaultBranchRef?.name
    else { throw GitHubParseError.malformedOutput }
    let url: URL
    let branch: String
    do {
      url = try GitHubMetadataValidator.webURL(parsedURL, field: "repositoryURL")
      branch = try GitHubMetadataValidator.refName(branchValue, field: "defaultBranch")
    } catch { throw GitHubParseError.malformedOutput }
    guard let host = url.host else { throw GitHubParseError.malformedOutput }
    let id: GitHubRepositoryID
    do { id = try GitHubRepositoryID(host: host, nameWithOwner: wire.nameWithOwner ?? "") } catch {
      throw GitHubParseError.malformedOutput
    }
    var methods: Set<GitHubMergeMethod> = []
    if wire.mergeCommitAllowed { methods.insert(.mergeCommit) }
    if wire.squashMergeAllowed { methods.insert(.squash) }
    if wire.rebaseMergeAllowed { methods.insert(.rebase) }
    do {
      return try GitHubResolvedRepository(
        id: id, url: url, defaultBranch: branch, allowedMergeMethods: methods,
        defaultMergeMethod: mergeMethod(wire.viewerDefaultMergeMethod))
    } catch { throw GitHubParseError.malformedOutput }
  }

  public static func activeAuthentication(_ data: Data, host: String) throws -> Bool {
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let hosts = root["hosts"] as? [String: Any]
    else { throw GitHubParseError.malformedOutput }
    guard let value = hosts[host] else { return false }
    return hasSuccessfulActiveAccount(in: value)
  }

  public static func pullRequests(
    _ data: Data, repository: GitHubRepositoryID, includesAvatars: Bool = true
  ) throws -> [GitHubPullRequestSummary] {
    let wires: [PullRequestWire] = try decode([PullRequestWire].self, from: data)
    guard wires.count <= 30 else { throw GitHubParseError.rowLimitExceeded }
    return try wires.map { try pullRequest($0, repository: repository, includesAvatars: includesAvatars) }
  }

  public static func currentPullRequests(
    _ data: Data, baseRepository: GitHubRepositoryID,
    headRepository: GitHubRepositoryID, headRefName: String, expectedHeadObjectID: GitObjectID
  ) throws -> [GitHubPullRequestSummary] {
    let root: CurrentPullRequestRootWire = try decode(CurrentPullRequestRootWire.self, from: data)
    guard let ref = root.data?.repository?.ref else { return [] }
    guard let targetOID = ref.target?.oid else { return [] }
    let targetObjectID: GitObjectID
    do { targetObjectID = try GitObjectID(targetOID) } catch {
      throw GitHubParseError.malformedOutput
    }
    guard targetObjectID == expectedHeadObjectID else { return [] }
    let wires = ref.associatedPullRequests.nodes
    guard wires.count <= 30 else { throw GitHubParseError.rowLimitExceeded }
    return try wires.compactMap { wire in
      guard wire.state.lowercased() == "open" else { return nil }
      guard let baseWire = wire.repository, let headWire = wire.headRepository else { return nil }
      let base = try repositoryID(baseWire)
      let head = try repositoryID(headWire)
      guard base == baseRepository, head == headRepository,
        wire.headRefName == headRefName
      else { return nil }
      let headObjectID: GitObjectID
      do { headObjectID = try GitObjectID(wire.headRefOid) } catch {
        throw GitHubParseError.malformedOutput
      }
      guard headObjectID == expectedHeadObjectID else { return nil }
      return try pullRequest(wire, repository: baseRepository)
    }
  }

  public static func checks(_ data: Data, exitCode: Int32) throws -> GitHubCheckSummary {
    guard exitCode == 0 || exitCode == 8 else { throw GitHubParseError.commandFailed }
    let wires: [CheckWire] = try decode([CheckWire].self, from: data)
    let summary = try GitHubCheckSummary(wireBuckets: wires.map(\.bucket))
    if exitCode == 8, summary.counts.pending == 0 { throw GitHubParseError.commandFailed }
    return summary
  }

  public static func liveHead(
    _ data: Data, repository: GitHubRepositoryID, fullRef: String
  ) throws -> GitHubHeadRefIdentity {
    let wire: RefWire = try decode(RefWire.self, from: data)
    do {
      return try GitHubHeadRefIdentity(
        repositoryID: repository, fullRef: fullRef, objectID: try GitObjectID(wire.object.sha))
    } catch { throw GitHubParseError.malformedOutput }
  }

  public static func createHeadObservation(
    _ data: Data, repository: GitHubRepositoryID, fullRef: String
  ) throws -> GitHubCreateHeadObservation {
    let wire: CreateHeadRootWire = try decode(CreateHeadRootWire.self, from: data)
    guard let value = wire.data?.repository else { throw GitHubParseError.malformedOutput }
    let objectID: GitObjectID?
    do {
      if let ref = value.ref {
        guard let target = ref.target else { throw GitHubParseError.malformedOutput }
        objectID = try GitObjectID(target.oid)
      } else {
        objectID = nil
      }
    } catch { throw GitHubParseError.malformedOutput }
    let ownerKind = GitHubRepositoryOwnerKind(rawValue: value.owner.typeName) ?? .unknown
    do {
      return try GitHubCreateHeadObservation(
        repositoryID: repository, fullRef: fullRef, objectID: objectID,
        ownerKind: ownerKind, ownerLogin: value.owner.login)
    } catch { throw GitHubParseError.malformedOutput }
  }

  public static func createConsequence(
    _ data: Data, identity: GitHubCreateConsequenceIdentity
  ) throws -> Bool {
    let nodes: [CreateConsequenceWire] = try decode([CreateConsequenceWire].self, from: data)
    let matches: [CreateConsequenceWire]
    do {
      matches = try nodes.filter { node in
        let base = try GitHubMetadataValidator.refName(
          node.base.ref, field: "createConsequence.baseRefName")
        let head = try GitHubMetadataValidator.refName(
          node.head.ref, field: "createConsequence.headRefName")
        let repository = try GitHubRepositoryID(
          host: identity.baseRepositoryID.host,
          nameWithOwner: node.head.repo.fullName)
        return base == identity.baseRefName && head == identity.headRefName
          && repository == identity.headRepositoryID
      }
    } catch { throw GitHubParseError.malformedOutput }
    guard matches.count <= 1 else { throw GitHubParseError.malformedOutput }
    guard let match = matches.first else { return false }
    guard let objectID = try? GitObjectID(match.head.sha),
      objectID == identity.headObjectID
    else { throw GitHubParseError.malformedOutput }
    return true
  }

  public static func mergeAuthority(
    _ data: Data, repository: GitHubRepositoryID, number: Int,
    allowedMethods: Set<GitHubMergeMethod>, defaultMethod: GitHubMergeMethod?,
    exactBaseRules: ExactBaseMergeRules = .unrestricted
  ) throws -> GitHubPullRequestMergeAuthority {
    let wire: AuthorityRootWire = try decode(AuthorityRootWire.self, from: data)
    guard wire.errors?.isEmpty != false else {
      throw GitHubParseError.authorityUnavailable
    }
    guard let pullRequest = wire.data?.repository?.pullRequest else {
      throw GitHubParseError.authorityUnavailable
    }
    guard pullRequest.hasCompleteAuthorityFields else {
      throw GitHubParseError.authorityUnavailable
    }
    let mode: GitHubPullRequestMergeAuthorityMode
    if let queue = pullRequest.mergeQueue {
      guard let method = mergeMethod(queue.configuration?.mergeMethod) else {
        throw GitHubParseError.authorityUnavailable
      }
      guard exactBaseRules.queueMethod.map({ $0 == method }) ?? true else {
        throw GitHubParseError.authorityUnavailable
      }
      let entry: GitHubMergeQueueEntry?
      do {
        entry = try pullRequest.mergeQueueEntry.map {
          guard let status = queueStatus($0.state) else {
            throw GitHubParseError.authorityUnavailable
          }
          return try GitHubMergeQueueEntry(id: $0.id, status: status)
        }
      } catch let error as GitHubParseError { throw error } catch {
        throw GitHubParseError.malformedOutput
      }
      let autoMergeRequest: GitHubAutoMergeRequest?
      if let rawMethod = pullRequest.autoMergeRequest?.mergeMethod {
        guard let autoMergeMethod = mergeMethod(rawMethod), autoMergeMethod == method else {
          throw GitHubParseError.authorityUnavailable
        }
        autoMergeRequest = GitHubAutoMergeRequest(method: autoMergeMethod)
      } else if pullRequest.autoMergeRequest != nil {
        throw GitHubParseError.authorityUnavailable
      } else {
        autoMergeRequest = nil
      }
      let capability: GitHubMergeQueueCapability
      if entry != nil || autoMergeRequest != nil {
        capability = .alreadyQueued
      } else if pullRequest.viewerCanEnableAutoMerge == true {
        capability = .canEnqueue
      } else if pullRequest.viewerCanEnableAutoMerge == nil {
        throw GitHubParseError.authorityUnavailable
      } else {
        capability = .unavailable
      }
      mode = .queueRequired(
        method: method, capability: capability, entry: entry,
        autoMergeRequest: autoMergeRequest)
    } else {
      guard exactBaseRules.queueMethod == nil else {
        throw GitHubParseError.authorityUnavailable
      }
      guard pullRequest.autoMergeRequest == nil else {
        throw GitHubParseError.authorityUnavailable
      }
      var effectiveMethods = allowedMethods
      if let restricted = exactBaseRules.allowedMethods {
        effectiveMethods.formIntersection(restricted)
      }
      if exactBaseRules.requiresLinearHistory {
        effectiveMethods.remove(.mergeCommit)
      }
      guard !effectiveMethods.isEmpty else { throw GitHubParseError.authorityUnavailable }
      let effectiveDefault = defaultMethod.flatMap { effectiveMethods.contains($0) ? $0 : nil }
      mode = .ordinary(allowedMethods: effectiveMethods, defaultMethod: effectiveDefault)
    }
    do {
      return try GitHubPullRequestMergeAuthority(
        repositoryID: repository, pullRequestNumber: number,
        baseRefName: pullRequest.baseRefName, mode: mode)
    } catch { throw GitHubParseError.malformedOutput }
  }

  public static func exactBaseMergeRules(_ data: Data) throws -> ExactBaseMergeRules {
    let rules: [ExactBaseRuleWire] = try decode([ExactBaseRuleWire].self, from: data)
    guard rules.count < 100 else { throw GitHubParseError.authorityUnavailable }
    var allowedMethods: Set<GitHubMergeMethod>?
    var requiresLinearHistory = false
    var queueMethod: GitHubMergeMethod?
    for rule in rules {
      switch rule.type {
      case "required_linear_history":
        requiresLinearHistory = true
      case "pull_request":
        guard let rawMethods = rule.parameters?.allowedMergeMethods else {
          throw GitHubParseError.authorityUnavailable
        }
        let methods = try Set(rawMethods.map { raw in
          guard let method = mergeMethod(raw) else {
            throw GitHubParseError.authorityUnavailable
          }
          return method
        })
        guard !methods.isEmpty else { throw GitHubParseError.authorityUnavailable }
        allowedMethods = allowedMethods.map { $0.intersection(methods) } ?? methods
      case "merge_queue":
        guard let rawMethod = rule.parameters?.mergeMethod,
          let method = mergeMethod(rawMethod),
          queueMethod.map({ $0 == method }) ?? true
        else { throw GitHubParseError.authorityUnavailable }
        queueMethod = method
      default:
        continue
      }
    }
    if let allowedMethods, allowedMethods.isEmpty {
      throw GitHubParseError.authorityUnavailable
    }
    return ExactBaseMergeRules(
      allowedMethods: allowedMethods, requiresLinearHistory: requiresLinearHistory,
      queueMethod: queueMethod)
  }

  private static func pullRequest(
    _ wire: PullRequestWire, repository: GitHubRepositoryID, includesAvatars: Bool = true
  ) throws -> GitHubPullRequestSummary {
    do {
      let headRepository = try wire.headRepository.map { value in
        let host: String
        if let rawURL = value.url {
          guard let url = URL(string: rawURL), let parsedHost = url.host else {
            throw GitHubParseError.malformedOutput
          }
          host = parsedHost
        } else {
          host = repository.host
        }
        return try GitHubRepositoryID(host: host, nameWithOwner: value.nameWithOwner)
      }
      guard let url = URL(string: wire.url), let date = date(wire.updatedAt) else {
        throw GitHubParseError.malformedOutput
      }
      return try GitHubPullRequestSummary(
        id: GitHubPullRequestID(repositoryID: repository, number: wire.number),
        title: wire.title, state: try pullRequestState(wire.state), isDraft: wire.isDraft,
        baseRefName: wire.baseRefName, headRefName: wire.headRefName,
        headObjectID: GitObjectID(wire.headRefOid), headRepositoryID: headRepository,
        crossRepository: crossRepository(wire.isCrossRepository),
        mergeability: mergeability(wire.mergeable),
        reviewDecision: wire.reviewDecision.flatMap(reviewDecision),
        reviews: wire.latestOpinionatedReviews?.reviews(includesAvatars: includesAvatars) ?? [],
        url: url, updatedAt: date,
        author: wire.author.map {
          GitHubAuthor(login: $0.login, avatarURL: includesAvatars ? $0.avatarUrl.flatMap(URL.init(string:)) : nil)
        })
    } catch let error as GitHubParseError { throw error } catch {
      throw GitHubParseError.malformedOutput
    }
  }

  private static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
    do { return try JSONDecoder().decode(type, from: data) } catch {
      throw GitHubParseError.malformedOutput
    }
  }

  private static func hasSuccessfulActiveAccount(in value: Any) -> Bool {
    if let dictionary = value as? [String: Any] {
      if dictionary["active"] as? Bool == true,
        (dictionary["state"] as? String)?.lowercased() == "success"
      {
        return true
      }
      return dictionary.values.contains { hasSuccessfulActiveAccount(in: $0) }
    }
    if let array = value as? [Any] {
      return array.contains { hasSuccessfulActiveAccount(in: $0) }
    }
    return false
  }

  static func date(_ value: String) -> Date? { ISO8601Timestamp.date(from: value) }

  private static func pullRequestState(_ value: String) throws -> GitHubPullRequestState {
    switch value.lowercased() {
    case "open": return .open
    case "closed": return .closed
    case "merged": return .merged
    default: throw GitHubParseError.malformedOutput
    }
  }

  private static func crossRepository(_ value: Bool?) -> GitHubCrossRepositoryClassification {
    value.map { $0 ? .yes : .no } ?? .unknown
  }

  private static func mergeability(_ value: String) -> GitHubPullRequestMergeability {
    switch value.lowercased() {
    case "mergeable": .mergeable
    case "conflicting": .conflicting
    default: .unknown
    }
  }

  static func mergeState(_ value: String) -> GitHubPullRequestMergeState {
    GitHubPullRequestMergeState(rawValue: value.lowercased()) ?? .unknown
  }

  private static func reviewDecision(_ value: String) -> GitHubReviewDecision? {
    GitHubReviewDecision(rawValue: value.lowercased())
  }

  private static func mergeMethod(_ value: String?) -> GitHubMergeMethod? {
    guard let value else { return nil }
    switch value.lowercased() {
    case "merge", "merge_commit": return .mergeCommit
    case "squash": return .squash
    case "rebase": return .rebase
    default: return nil
    }
  }

  private static func queueStatus(_ value: String) -> GitHubMergeQueueEntryStatus? {
    switch value.lowercased() {
    case "awaiting_checks", "awaitingchecks": .awaitingChecks
    case "locked": .merging
    case "mergeable": .queued
    case "queued": .queued
    case "unmergeable": .blocked
    default: nil
    }
  }

  private static func repositoryID(_ wire: PullRequestWire.Repository) throws -> GitHubRepositoryID
  {
    guard let rawURL = wire.url, let url = URL(string: rawURL), let host = url.host else {
      throw GitHubParseError.malformedOutput
    }
    return try GitHubRepositoryID(host: host, nameWithOwner: wire.nameWithOwner)
  }
}

private struct GraphQLResponseWire<Value: Decodable>: Decodable {
  struct Failure: Decodable {
    private enum CodingKeys: CodingKey { case type, path }
    let isMissingRepository: Bool

    init(from decoder: Decoder) throws {
      let container = try? decoder.container(keyedBy: CodingKeys.self)
      isMissingRepository =
        (try? container?.decode(String.self, forKey: .type)) == "NOT_FOUND"
        && (try? container?.decode([String].self, forKey: .path)) == ["repository"]
    }
  }

  let data: Value?
  let errors: [Failure]?
}

private struct GraphQLRepositoryWire<Repository: Decodable>: Decodable {
  let repository: Repository?
}

private struct RepositoryWire: Decodable {
  struct Branch: Decodable { let name: String }
  /// A forwarded owner's repository body omits it; the owner's identity stands in.
  var nameWithOwner: String?
  let url: String
  let defaultBranchRef: Branch?
  let mergeCommitAllowed: Bool
  let squashMergeAllowed: Bool
  let rebaseMergeAllowed: Bool
  let viewerDefaultMergeMethod: String?
}

private struct PullRequestWire: Decodable {
  struct Author: Decodable { let login: String; let avatarUrl: String? }
  let author: Author?
  struct Repository: Decodable {
    let nameWithOwner: String
    let url: String?
  }
  let number: Int
  let title: String
  let state: String
  let isDraft: Bool
  let baseRefName: String
  let headRefName: String
  let headRefOid: String
  let repository: Repository?
  let headRepository: Repository?
  let isCrossRepository: Bool?
  let mergeable: String
  let reviewDecision: String?
  let latestOpinionatedReviews: GitHubReviewConnectionWire?
  let url: String
  let updatedAt: String
}

/// GitHub may report the connection or a node as null; both mean no review.
struct GitHubReviewConnectionWire: Decodable {
  struct Node: Decodable {
    struct Author: Decodable { let login: String; let avatarUrl: String? }
    let state: String
    let author: Author?
    let bodyText: String?
    let submittedAt: String?
  }
  let nodes: [Node?]?

  func reviews(includesAvatars: Bool) -> [GitHubReview] {
    (nodes ?? []).compactMap { node in
      guard let node, let outcome = GitHubReviewOutcome(rawValue: node.state.lowercased())
      else { return nil }
      return GitHubReview(
        author: node.author.map {
          GitHubAuthor(
            login: $0.login,
            avatarURL: includesAvatars ? $0.avatarUrl.flatMap(URL.init(string:)) : nil)
        },
        outcome: outcome, submittedAt: node.submittedAt.flatMap(GitHubParsers.date),
        body: node.bodyText)
    }
  }
}

private struct CurrentPullRequestRootWire: Decodable {
  struct RootData: Decodable { let repository: Repository? }
  struct Repository: Decodable { let ref: Ref? }
  struct Ref: Decodable {
    struct Target: Decodable { let oid: String }
    struct Connection: Decodable { let nodes: [PullRequestWire] }
    let target: Target?
    let associatedPullRequests: Connection
  }
  let data: RootData?
}

private struct CheckWire: Decodable { let bucket: String }
private struct ExactBaseRuleWire: Decodable {
  struct Parameters: Decodable {
    let allowedMergeMethods: [String]?
    let mergeMethod: String?

    private enum CodingKeys: String, CodingKey {
      case allowedMergeMethods = "allowed_merge_methods"
      case mergeMethod = "merge_method"
    }
  }

  let type: String
  let parameters: Parameters?
}
private struct RefWire: Decodable {
  struct Object: Decodable { let sha: String }
  let object: Object
}

private struct CreateHeadRootWire: Decodable {
  struct RootData: Decodable { let repository: Repository? }
  struct Repository: Decodable {
    let owner: Owner
    let ref: Ref?
  }
  struct Owner: Decodable {
    let typeName: String
    let login: String

    private enum CodingKeys: String, CodingKey {
      case typeName = "__typename"
      case login
    }
  }
  struct Ref: Decodable { let target: Target? }
  struct Target: Decodable { let oid: String }
  let data: RootData?
}

private struct CreateConsequenceWire: Decodable {
  struct Ref: Decodable { let ref: String }
  struct Head: Decodable {
    struct Repository: Decodable {
      let fullName: String

      enum CodingKeys: String, CodingKey { case fullName = "full_name" }
    }

    let ref: String
    let sha: String
    let repo: Repository
  }

  let base: Ref
  let head: Head
}

private struct AuthorityRootWire: Decodable {
  struct GraphQLError: Decodable {}
  struct RootData: Decodable { let repository: Repository? }
  struct Repository: Decodable { let pullRequest: PullRequest? }
  struct PullRequest: Decodable {
    let baseRefName: String
    let viewerCanEnableAutoMerge: Bool?
    let mergeQueue: Queue?
    let mergeQueueEntry: Entry?
    let autoMergeRequest: AutoMergeRequest?
    let hasCompleteAuthorityFields: Bool

    private enum CodingKeys: String, CodingKey {
      case baseRefName, viewerCanEnableAutoMerge, mergeQueue, mergeQueueEntry, autoMergeRequest
    }

    init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      baseRefName = try container.decode(String.self, forKey: .baseRefName)
      viewerCanEnableAutoMerge = try container.decodeIfPresent(
        Bool.self, forKey: .viewerCanEnableAutoMerge)
      mergeQueue = try container.decodeIfPresent(Queue.self, forKey: .mergeQueue)
      mergeQueueEntry = try container.decodeIfPresent(Entry.self, forKey: .mergeQueueEntry)
      autoMergeRequest = try container.decodeIfPresent(
        AutoMergeRequest.self, forKey: .autoMergeRequest)
      hasCompleteAuthorityFields =
        container.contains(.viewerCanEnableAutoMerge)
        && container.contains(.mergeQueue) && container.contains(.mergeQueueEntry)
        && container.contains(.autoMergeRequest)
    }
  }
  struct Queue: Decodable { let configuration: Configuration? }
  struct Configuration: Decodable { let mergeMethod: String? }
  struct Entry: Decodable {
    let id: String
    let state: String
  }
  struct AutoMergeRequest: Decodable { let mergeMethod: String? }
  let data: RootData?
  let errors: [GraphQLError]?
}
