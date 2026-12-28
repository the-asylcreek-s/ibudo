import Foundation

public enum GitHubContractValidationError: Error, Equatable, Sendable {
  case empty(String)
  case malformed(String)
  case exceedsLimit(String, Int)
  case outOfRange(String)
}

enum GitHubContractBounds {
  static let host = 253
  static let nameWithOwner = 201
  static let ref = 1_024
  static let title = 256
  static let url = 2_048

  static func text(_ value: String, field: String, maximum: Int) throws -> String {
    guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw GitHubContractValidationError.empty(field)
    }
    guard value.count <= maximum else {
      throw GitHubContractValidationError.exceedsLimit(field, maximum)
    }
    guard !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
      throw GitHubContractValidationError.malformed(field)
    }
    return value
  }

  static func ref(_ value: String, field: String) throws -> String {
    let value = try text(value, field: field, maximum: ref)
    guard !value.contains(where: { $0.isWhitespace }), !value.contains(".."),
      !value.hasSuffix("/"), !value.hasSuffix("."), !value.contains("@{")
    else { throw GitHubContractValidationError.malformed(field) }
    return value
  }

  static func opaqueID(_ value: String, field: String, maximum: Int) throws -> String {
    let value = try text(value, field: field, maximum: maximum)
    guard !value.contains(where: \Character.isWhitespace) else {
      throw GitHubContractValidationError.malformed(field)
    }
    return value
  }
}

public enum GitHubMetadataValidator {
  public static func refName(_ value: String, field: String) throws -> String {
    try GitHubContractBounds.ref(value, field: field)
  }

  public static func webURL(_ url: URL, field: String) throws -> URL {
    guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
      url.host != nil, url.absoluteString.count <= GitHubContractBounds.url
    else { throw GitHubContractValidationError.malformed(field) }
    return url
  }

  public static func repositoryURL(
    _ url: URL, matching id: GitHubRepositoryID, field: String
  ) throws -> URL {
    let url = try webURL(url, field: field)
    let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
      .replacingOccurrences(of: ".git", with: "", options: [.anchored, .backwards])
      .lowercased()
    guard url.host?.lowercased() == id.host, path == id.nameWithOwner else {
      throw GitHubContractValidationError.malformed(field)
    }
    return url
  }
}

public struct GitHubRepositoryID: Codable, Equatable, Hashable, Sendable {
  public let host: String
  public let nameWithOwner: String

  public init(host: String, nameWithOwner: String) throws {
    let host = try GitHubContractBounds.text(
      host, field: "host", maximum: GitHubContractBounds.host
    ).lowercased()
    guard Self.validHost(host) else { throw GitHubContractValidationError.malformed("host") }

    let name = try GitHubContractBounds.text(
      nameWithOwner, field: "nameWithOwner", maximum: GitHubContractBounds.nameWithOwner)
    let parts = name.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 2, parts.allSatisfy(Self.validNameComponent), parts[1] != ".git" else {
      throw GitHubContractValidationError.malformed("nameWithOwner")
    }

    self.host = host
    self.nameWithOwner = name.lowercased()
  }

  public var repositorySelector: String {
    host == "github.com" ? nameWithOwner : "\(host)/\(nameWithOwner)"
  }

  private static func validHost(_ host: String) -> Bool {
    guard !host.contains("://"), !host.contains("/"), !host.hasPrefix("."),
      !host.hasSuffix("."), !host.contains("..")
    else { return false }
    return host.split(separator: ".").allSatisfy { label in
      !label.isEmpty && label.count <= 63 && label.first != "-" && label.last != "-"
        && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
    }
  }

  private static func validNameComponent(_ component: Substring) -> Bool {
    !component.isEmpty && component.count <= 100
      && component.first != "." && component.last != "."
      && component.allSatisfy { $0.isLetter || $0.isNumber || "-_.".contains($0) }
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      host: container.decode(String.self, forKey: .host),
      nameWithOwner: container.decode(String.self, forKey: .nameWithOwner))
  }
}

public struct GitHubPullRequestID: Codable, Equatable, Hashable, Sendable {
  public static let maximumNumber = Int(Int32.max)
  public let repositoryID: GitHubRepositoryID
  public let number: Int

  public init(repositoryID: GitHubRepositoryID, number: Int) throws {
    guard (1...Self.maximumNumber).contains(number) else {
      throw GitHubContractValidationError.outOfRange("pullRequestNumber")
    }
    self.repositoryID = repositoryID
    self.number = number
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      repositoryID: container.decode(GitHubRepositoryID.self, forKey: .repositoryID),
      number: container.decode(Int.self, forKey: .number))
  }
}

public enum GitHubPullRequestState: String, Codable, CaseIterable, Sendable {
  case open
  case closed
  case merged
}

public enum GitHubCrossRepositoryClassification: String, Codable, Sendable {
  case yes
  case no
  case unknown
}

public enum GitHubPullRequestMergeability: String, Codable, Sendable {
  case mergeable
  case conflicting
  case unknown
}

public enum GitHubPullRequestMergeState: String, Codable, Sendable {
  case behind
  case blocked
  case clean
  case dirty
  case draft
  case hasHooks = "has_hooks"
  case unstable
  case unknown
}

public enum GitHubReviewDecision: String, Codable, Sendable {
  case approved
  case changesRequested = "changes_requested"
  case reviewRequired = "review_required"
}

/// Why GitHub would not merge a pull request right now.
public enum GitHubMergeBlocker: Equatable, Sendable {
  case draft
  case conflicts
  case checkingMergeability
  case reviewRequired
  case changesRequested
  case checksRunning(done: Int, total: Int)
  case checksFailing(failed: Int, total: Int)
  case behind
  case blockedByRules

  /// Waiting blockers can clear without anyone acting, so the sheet re-reads them sooner.
  public var isWaiting: Bool {
    switch self {
    case .checkingMergeability, .checksRunning: true
    default: false
    }
  }
}

public struct GitHubPullRequestSummary: Codable, Equatable, Sendable, Identifiable {
  public static let maximumTitleLength = GitHubContractBounds.title
  public let id: GitHubPullRequestID
  public let title: String
  public let state: GitHubPullRequestState
  public let isDraft: Bool
  public let baseRefName: String
  public let headRefName: String
  public let headObjectID: GitObjectID
  public let headRepositoryID: GitHubRepositoryID?
  public let crossRepository: GitHubCrossRepositoryClassification
  public let mergeability: GitHubPullRequestMergeability
  public let reviewDecision: GitHubReviewDecision?
  /// Reported whether or not the repository requires reviews, unlike `reviewDecision`.
  public let reviews: [GitHubReview]
  public let url: URL
  public let updatedAt: Date
  public let author: GitHubAuthor?

  public init(
    id: GitHubPullRequestID, title: String, state: GitHubPullRequestState, isDraft: Bool,
    baseRefName: String, headRefName: String, headObjectID: GitObjectID,
    headRepositoryID: GitHubRepositoryID?,
    crossRepository: GitHubCrossRepositoryClassification,
    mergeability: GitHubPullRequestMergeability,
    reviewDecision: GitHubReviewDecision? = nil, reviews: [GitHubReview] = [],
    url: URL, updatedAt: Date, author: GitHubAuthor? = nil
  ) throws {
    self.id = id
    self.title = try GitHubContractBounds.text(
      title, field: "title", maximum: Self.maximumTitleLength)
    self.state = state
    self.isDraft = isDraft
    self.baseRefName = try GitHubMetadataValidator.refName(baseRefName, field: "baseRefName")
    self.headRefName = try GitHubMetadataValidator.refName(headRefName, field: "headRefName")
    self.headObjectID = headObjectID
    self.headRepositoryID = headRepositoryID
    self.crossRepository = crossRepository
    self.mergeability = mergeability
    self.reviewDecision = reviewDecision
    self.reviews = reviews
    self.url = try GitHubMetadataValidator.webURL(url, field: "url")
    self.updatedAt = updatedAt
    self.author = author
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      id: container.decode(GitHubPullRequestID.self, forKey: .id),
      title: container.decode(String.self, forKey: .title),
      state: container.decode(GitHubPullRequestState.self, forKey: .state),
      isDraft: container.decode(Bool.self, forKey: .isDraft),
      baseRefName: container.decode(String.self, forKey: .baseRefName),
      headRefName: container.decode(String.self, forKey: .headRefName),
      headObjectID: container.decode(GitObjectID.self, forKey: .headObjectID),
      headRepositoryID: container.decodeIfPresent(
        GitHubRepositoryID.self, forKey: .headRepositoryID),
      crossRepository: container.decode(
        GitHubCrossRepositoryClassification.self, forKey: .crossRepository),
      mergeability: container.decode(GitHubPullRequestMergeability.self, forKey: .mergeability),
      reviewDecision: container.decodeIfPresent(
        GitHubReviewDecision.self, forKey: .reviewDecision),
      reviews: container.decodeIfPresent([GitHubReview].self, forKey: .reviews) ?? [],
      url: container.decode(URL.self, forKey: .url),
      updatedAt: container.decode(Date.self, forKey: .updatedAt),
      author: container.decodeIfPresent(GitHubAuthor.self, forKey: .author))
  }
}

public enum GitHubCheckOverallStatus: String, Codable, CaseIterable, Sendable {
  case noChecks = "no_checks"
  case failing
  case pending
  case unknown
  case cancelled
  case skipping
  case passing
}

public struct GitHubCheckCounts: Codable, Equatable, Hashable, Sendable {
  public static let maximumCount = 1_000_000
  public let pass: Int
  public let fail: Int
  public let pending: Int
  public let skipping: Int
  public let cancelled: Int
  public let unknown: Int
  public var unsuccessful: Int { fail + cancelled }

  public init(
    pass: Int = 0, fail: Int = 0, pending: Int = 0, skipping: Int = 0,
    cancelled: Int = 0, unknown: Int = 0
  ) throws {
    let values = [pass, fail, pending, skipping, cancelled, unknown]
    guard values.allSatisfy({ (0...Self.maximumCount).contains($0) }) else {
      throw GitHubContractValidationError.outOfRange("checkCounts")
    }
    self.pass = pass
    self.fail = fail
    self.pending = pending
    self.skipping = skipping
    self.cancelled = cancelled
    self.unknown = unknown
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      pass: container.decode(Int.self, forKey: .pass),
      fail: container.decode(Int.self, forKey: .fail),
      pending: container.decode(Int.self, forKey: .pending),
      skipping: container.decode(Int.self, forKey: .skipping),
      cancelled: container.decode(Int.self, forKey: .cancelled),
      unknown: container.decode(Int.self, forKey: .unknown))
  }
}

public struct GitHubCheckSummary: Codable, Equatable, Hashable, Sendable {
  public let counts: GitHubCheckCounts
  /// The commit these checks belong to; `nil` only when the source does not report it.
  public let headObjectID: GitObjectID?
  /// GitHub's merge state for that commit; `nil` only when the source does not report it.
  public let mergeState: GitHubPullRequestMergeState?
  /// Failed, cancelled and unfinished checks, in that order and by name within each.
  public let attentionChecks: [GitHubCheck]
  public var overallStatus: GitHubCheckOverallStatus { Self.overallStatus(for: counts) }
  public var hasPending: Bool { counts.pending > 0 }

  /// Whether a check failed or was cancelled that had not in `earlier`. Checks can share a name
  /// across workflows, so a higher count tells too; two of them swapping results goes unseen.
  public func hasNewFailure(since earlier: Self) -> Bool {
    counts.unsuccessful > earlier.counts.unsuccessful
      || !unsuccessfulNames.isSubset(of: earlier.unsuccessfulNames)
  }

  private var unsuccessfulNames: Set<String> {
    Set(attentionChecks.filter { $0.outcome != .running }.map(\.name))
  }

  public init(
    counts: GitHubCheckCounts, headObjectID: GitObjectID? = nil,
    mergeState: GitHubPullRequestMergeState? = nil, attentionChecks: [GitHubCheck] = []
  ) {
    self.counts = counts
    self.headObjectID = headObjectID
    self.mergeState = mergeState
    self.attentionChecks = attentionChecks
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      counts: container.decode(GitHubCheckCounts.self, forKey: .counts),
      headObjectID: container.decodeIfPresent(GitObjectID.self, forKey: .headObjectID),
      mergeState: container.decodeIfPresent(
        GitHubPullRequestMergeState.self, forKey: .mergeState),
      attentionChecks: container.decodeIfPresent([GitHubCheck].self, forKey: .attentionChecks)
        ?? [])
  }

  public init(
    wireBuckets: [String], headObjectID: GitObjectID? = nil,
    mergeState: GitHubPullRequestMergeState? = nil, attentionChecks: [GitHubCheck] = []
  ) throws {
    self.headObjectID = headObjectID
    self.mergeState = mergeState
    self.attentionChecks = attentionChecks
    guard wireBuckets.count <= GitHubCheckCounts.maximumCount else {
      throw GitHubContractValidationError.exceedsLimit(
        "checkBuckets", GitHubCheckCounts.maximumCount)
    }
    var pass = 0
    var fail = 0
    var pending = 0
    var skipping = 0
    var cancelled = 0
    var unknown = 0
    for bucket in wireBuckets {
      switch bucket.lowercased() {
      case "pass": pass += 1
      case "fail": fail += 1
      case "pending": pending += 1
      case "skipping": skipping += 1
      case "cancel": cancelled += 1
      default: unknown += 1
      }
    }
    counts = try GitHubCheckCounts(
      pass: pass, fail: fail, pending: pending, skipping: skipping, cancelled: cancelled,
      unknown: unknown)
  }

  private static func overallStatus(for counts: GitHubCheckCounts) -> GitHubCheckOverallStatus {
    if counts.pass == 0, counts.fail == 0, counts.pending == 0, counts.unknown == 0,
      counts.cancelled == 0, counts.skipping == 0
    {
      return .noChecks
    }
    if counts.fail > 0 { return .failing }
    if counts.pending > 0 { return .pending }
    if counts.unknown > 0 { return .unknown }
    if counts.cancelled > 0 { return .cancelled }
    if counts.skipping > 0 { return .skipping }
    return .passing
  }
}

public struct GitHubPullRequestDetail: Codable, Equatable, Sendable {
  public let summary: GitHubPullRequestSummary
  public let checks: GitHubCheckSummary

  public init(summary: GitHubPullRequestSummary, checks: GitHubCheckSummary) {
    self.summary = summary
    self.checks = checks
  }
}

public enum GitHubPullRequestFilter: String, Codable, CaseIterable, Sendable {
  case open
  case closed
  case merged
  case all

  public static let initial: Self = .open
}

public enum GitHubRefreshState: String, Codable, CaseIterable, Sendable {
  case idle
  case pending
  case accepted
  case failedRetainingData = "failed_retaining_data"
}

public enum GitHubDataFreshness: String, Codable, CaseIterable, Sendable {
  case fresh
  case stale
}

public struct GitHubHeadRefIdentity: Codable, Equatable, Hashable, Sendable {
  public let repositoryID: GitHubRepositoryID
  public let fullRef: String
  public let objectID: GitObjectID?

  public init(repositoryID: GitHubRepositoryID, fullRef: String, objectID: GitObjectID?) throws {
    self.repositoryID = repositoryID
    self.fullRef = try GitHubContractBounds.ref(fullRef, field: "headFullRef")
    self.objectID = objectID
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      repositoryID: container.decode(GitHubRepositoryID.self, forKey: .repositoryID),
      fullRef: container.decode(String.self, forKey: .fullRef),
      objectID: container.decodeIfPresent(GitObjectID.self, forKey: .objectID))
  }
}

public struct GitHubCurrentBranchQueryIdentity: Codable, Equatable, Hashable, Sendable {
  public let repositoryID: GitHubRepositoryID
  public let localFullRef: String
  public let localHeadObjectID: GitObjectID
  public let head: GitHubHeadRefIdentity
  public let generation: Int

  public init(
    repositoryID: GitHubRepositoryID, localFullRef: String, localHeadObjectID: GitObjectID,
    head: GitHubHeadRefIdentity, generation: Int
  ) throws {
    guard generation >= 0 else { throw GitHubContractValidationError.outOfRange("generation") }
    self.repositoryID = repositoryID
    self.localFullRef = try GitHubContractBounds.ref(localFullRef, field: "localFullRef")
    self.localHeadObjectID = localHeadObjectID
    self.head = head
    self.generation = generation
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      repositoryID: container.decode(GitHubRepositoryID.self, forKey: .repositoryID),
      localFullRef: container.decode(String.self, forKey: .localFullRef),
      localHeadObjectID: container.decode(GitObjectID.self, forKey: .localHeadObjectID),
      head: container.decode(GitHubHeadRefIdentity.self, forKey: .head),
      generation: container.decode(Int.self, forKey: .generation))
  }
}

public struct GitHubPullRequestCurrentBranchScope: Codable, Equatable, Hashable, Sendable {
  public let localFullRef: String
  public let remoteName: String
  public let headFullRef: String

  public init(localFullRef: String, remoteName: String, headFullRef: String) throws {
    self.localFullRef = try GitHubContractBounds.ref(localFullRef, field: "localFullRef")
    self.remoteName = remoteName
    self.headFullRef = try GitHubContractBounds.ref(headFullRef, field: "headFullRef")
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      localFullRef: container.decode(String.self, forKey: .localFullRef),
      remoteName: container.decode(String.self, forKey: .remoteName),
      headFullRef: container.decode(String.self, forKey: .headFullRef))
  }
}

public struct GitHubPullRequestListSelection: Codable, Equatable, Hashable, Sendable {
  public static let initial = GitHubPullRequestListSelection(filter: .initial)

  public let filter: GitHubPullRequestFilter
  public let currentBranch: GitHubPullRequestCurrentBranchScope?

  public init(
    filter: GitHubPullRequestFilter,
    currentBranch: GitHubPullRequestCurrentBranchScope? = nil
  ) {
    self.filter = filter
    self.currentBranch = currentBranch
  }

  public var showsCurrentBranch: Bool { currentBranch != nil }
}

public struct GitHubPullRequestListQuery: Codable, Equatable, Hashable, Sendable {
  public static let maximumCount = 30
  public let repositoryID: GitHubRepositoryID
  public let selection: GitHubPullRequestListSelection
  public let generation: Int

  public init(
    repositoryID: GitHubRepositoryID, selection: GitHubPullRequestListSelection,
    generation: Int
  ) throws {
    guard generation >= 0 else { throw GitHubContractValidationError.outOfRange("generation") }
    self.repositoryID = repositoryID
    self.selection = selection
    self.generation = generation
  }

  public init(repositoryID: GitHubRepositoryID, filter: GitHubPullRequestFilter, generation: Int)
    throws
  {
    try self.init(
      repositoryID: repositoryID, selection: GitHubPullRequestListSelection(filter: filter),
      generation: generation)
  }

  public var filter: GitHubPullRequestFilter { selection.filter }
  public var currentBranch: GitHubPullRequestCurrentBranchScope? { selection.currentBranch }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let selection =
      try container.decodeIfPresent(GitHubPullRequestListSelection.self, forKey: .selection)
      ?? GitHubPullRequestListSelection(
        filter: container.decode(GitHubPullRequestFilter.self, forKey: .filter))
    try self.init(
      repositoryID: container.decode(GitHubRepositoryID.self, forKey: .repositoryID),
      selection: selection,
      generation: container.decode(Int.self, forKey: .generation))
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(repositoryID, forKey: .repositoryID)
    try container.encode(selection, forKey: .selection)
    try container.encode(generation, forKey: .generation)
  }

  private enum CodingKeys: String, CodingKey {
    case repositoryID
    case selection
    case filter
    case generation
  }
}

public enum GitHubFailureClass: String, Codable, CaseIterable, Sendable {
  case unsupportedNetworkConfiguration = "unsupported_network_configuration"
  case environmentUnavailable = "environment_unavailable"
  case executableMissing = "executable_missing"
  case repositoryUnresolved = "repository_unresolved"
  case repositoryAmbiguous = "repository_ambiguous"
  case authenticationRequired = "authentication_required"
  case unsupportedRepository = "unsupported_repository"
  case malformedOutput = "malformed_output"
  case timeout
  case unreachable
  case cancelled
  case lostMutationResponse = "lost_mutation_response"
  case staleContext = "stale_context"
  case permissionRefused = "permission_refused"
  case publishFailed = "publish_failed"
  case pullRequestUnavailable = "pull_request_unavailable"
  case checkoutRefused = "checkout_refused"
  case closeRefused = "close_refused"
  case mergeRefused = "merge_refused"
  case checksPending = "checks_pending"
  case draftPullRequest = "draft_pull_request"
  case protectedBranch = "protected_branch"
  case mergeQueueAuthorityUnavailable = "merge_queue_authority_unavailable"
  case headRepositoryUnavailable = "head_repository_unavailable"
  case headIdentityMismatch = "head_identity_mismatch"
  case divergedUpstream = "diverged_upstream"
  case liveHeadIdentityUnavailable = "live_head_identity_unavailable"
  case browserHandoffDeclined = "browser_handoff_declined"
  case partialOutcome = "partial_outcome"
  case unresolvedMutation = "unresolved_mutation"

  /// The other failures need the user to change something, so a read waits for the next look.
  public var canPassByItself: Bool {
    switch self {
    case .unsupportedNetworkConfiguration, .executableMissing, .repositoryUnresolved,
      .repositoryAmbiguous, .authenticationRequired, .unsupportedRepository:
      false
    default: true
    }
  }
}
