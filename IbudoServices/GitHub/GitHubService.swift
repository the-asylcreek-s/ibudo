import Foundation
import IbudoCore

public enum GitHubServiceError: Error, Equatable, Sendable {
  case executableMissing
  case environmentUnavailable
  case repositoryUnresolved
  case repositoryAmbiguous
  case authenticationRequired(candidateHost: String?)
  case malformedOutput
  case timeout
  case cancelled
  case commandFailed
  case mergeQueueAuthorityUnavailable
}

public struct GitHubResolvedRepository: Equatable, Sendable {
  public let id: GitHubRepositoryID
  public let url: URL
  public let defaultBranch: String
  public let allowedMergeMethods: Set<GitHubMergeMethod>
  public let defaultMergeMethod: GitHubMergeMethod?

  public init(
    id: GitHubRepositoryID, url: URL, defaultBranch: String,
    allowedMergeMethods: Set<GitHubMergeMethod>, defaultMergeMethod: GitHubMergeMethod?
  ) throws {
    self.id = id
    self.url = try GitHubMetadataValidator.repositoryURL(
      url, matching: id, field: "repositoryURL")
    self.defaultBranch = try GitHubMetadataValidator.refName(
      defaultBranch, field: "defaultBranch")
    self.allowedMergeMethods = allowedMergeMethods
    self.defaultMergeMethod = defaultMergeMethod
  }
}

public struct GitHubService: Sendable {
  public static let pullRequestFields = [
    "number", "title", "state", "isDraft", "baseRefName", "headRefName", "headRefOid",
    "headRepository", "isCrossRepository", "mergeable", "mergeStateStatus", "url", "updatedAt",
  ].joined(separator: ",")

  private let commandRunner: GitHubCommandRunning
  private let timeout: TimeInterval

  public init(
    commandRunner: GitHubCommandRunning = GitHubProcessCommandRunner(), timeout: TimeInterval = 15
  ) {
    self.commandRunner = commandRunner
    self.timeout = timeout
  }

  public func resolveRepository(
    at currentDirectory: String, candidateHost: String? = nil
  ) async throws -> GitHubResolvedRepository {
    if !GitHubEnvironmentScope.contains(currentDirectory) {
      return try await GitHubEnvironmentScope.withRoot(currentDirectory) {
        try await self.resolveRepository(at: currentDirectory, candidateHost: candidateHost)
      }
    }
    guard currentDirectory.hasPrefix("/") else {
      throw GitHubServiceError.repositoryUnresolved
    }
    let request = GitHubCommandRequest(
      currentDirectory: currentDirectory,
      arguments: [
        "repo", "view", "--json",
        "nameWithOwner,url,defaultBranchRef,mergeCommitAllowed,squashMergeAllowed,rebaseMergeAllowed,viewerDefaultMergeMethod",
      ], timeout: timeout)
    let result = await commandRunner.run(request)
    try validateResolution(result, candidateHost: candidateHost)
    let repository: GitHubResolvedRepository
    do { repository = try GitHubParsers.repository(result.stdout) } catch {
      throw GitHubServiceError.malformedOutput
    }

    let auth = await commandRunner.run(
      GitHubCommandRequest(
        currentDirectory: currentDirectory,
        arguments: [
          "auth", "status", "--active", "--hostname", repository.id.host, "--json", "hosts",
        ], timeout: timeout))
    try validateAuthentication(auth, host: repository.id.host)
    do {
      guard try GitHubParsers.activeAuthentication(auth.stdout, host: repository.id.host) else {
        throw GitHubServiceError.authenticationRequired(candidateHost: repository.id.host)
      }
    } catch let error as GitHubServiceError { throw error } catch {
      throw GitHubServiceError.malformedOutput
    }
    return repository
  }

  public func resolveRepository(
    _ candidate: GitHubRepositoryID
  ) async throws -> GitHubResolvedRepository {
    let result = await commandRunner.run(
      GitHubCommandRequest(
        currentDirectory: "/",
        arguments: [
          "repo", "view", candidate.repositorySelector, "--json",
          "nameWithOwner,url,defaultBranchRef,mergeCommitAllowed,squashMergeAllowed,rebaseMergeAllowed,viewerDefaultMergeMethod",
        ], timeout: timeout))
    try validateResolution(result, candidateHost: candidate.host)
    let repository: GitHubResolvedRepository
    do { repository = try GitHubParsers.repository(result.stdout) } catch {
      throw GitHubServiceError.malformedOutput
    }
    guard repository.id == candidate else { throw GitHubServiceError.repositoryUnresolved }
    let auth = await commandRunner.run(
      GitHubCommandRequest(
        currentDirectory: "/",
        arguments: [
          "auth", "status", "--active", "--hostname", repository.id.host, "--json", "hosts",
        ], timeout: timeout))
    try validateAuthentication(auth, host: repository.id.host)
    guard (try? GitHubParsers.activeAuthentication(auth.stdout, host: repository.id.host)) == true
    else { throw GitHubServiceError.authenticationRequired(candidateHost: repository.id.host) }
    return repository
  }

  public func pullRequests(
    _ query: GitHubPullRequestListQuery
  ) async throws -> [GitHubPullRequestSummary] {
    var arguments = [
      "pr", "list", "--repo", query.repositoryID.repositorySelector,
      "--state", query.filter.rawValue, "--limit", "30", "--json", Self.pullRequestFields,
    ]
    if let currentBranch = query.currentBranch {
      arguments += ["--head", try shortHeadRef(currentBranch.headFullRef)]
    }
    let result = await commandRunner.run(
      GitHubCommandRequest(
        currentDirectory: "/",
        arguments: arguments, timeout: timeout))
    try validateCommand(result)
    return try parsePullRequests(result.stdout, repository: query.repositoryID)
  }

  public func currentPullRequest(
    _ identity: GitHubCurrentBranchQueryIdentity
  ) async throws -> GitHubPullRequestSummary? {
    let headRef = try shortHeadRef(identity.head.fullRef)
    _ = try shortHeadRef(identity.localFullRef)
    guard let remoteHeadObjectID = identity.head.objectID else { return nil }
    guard identity.head.repositoryID.host == identity.repositoryID.host else {
      throw GitHubServiceError.malformedOutput
    }
    let input = try currentPullRequestInput(identity.head)
    let result = await commandRunner.run(
      GitHubCommandRequest(
        currentDirectory: "/",
        arguments: [
          "api", "graphql", "--hostname", identity.repositoryID.host, "--input", "-",
        ], standardInput: input, timeout: timeout))
    try validateCommand(result)
    let rows: [GitHubPullRequestSummary]
    do {
      rows = try GitHubParsers.currentPullRequests(
        result.stdout, baseRepository: identity.repositoryID,
        headRepository: identity.head.repositoryID, headRefName: headRef,
        expectedHeadObjectID: remoteHeadObjectID)
    } catch { throw GitHubServiceError.malformedOutput }
    return rows.first {
      $0.headRepositoryID == identity.head.repositoryID && $0.headRefName == headRef
        && $0.headObjectID == remoteHeadObjectID
    }
  }

  public func pullRequest(_ id: GitHubPullRequestID) async throws -> GitHubPullRequestSummary {
    let result = await commandRunner.run(
      GitHubCommandRequest(
        currentDirectory: "/",
        arguments: [
          "pr", "view", String(id.number), "--repo", id.repositoryID.repositorySelector,
          "--json", Self.pullRequestFields,
        ], timeout: timeout))
    try validateCommand(result)
    let objectData = Data("[".utf8) + result.stdout + Data("]".utf8)
    guard let summary = try parsePullRequests(objectData, repository: id.repositoryID).first,
      summary.id == id
    else { throw GitHubServiceError.malformedOutput }
    return summary
  }

  public func checks(_ id: GitHubPullRequestID) async throws -> GitHubCheckSummary {
    let result = await commandRunner.run(
      GitHubCommandRequest(
        currentDirectory: "/",
        arguments: [
          "pr", "checks", String(id.number), "--repo", id.repositoryID.repositorySelector,
          "--json", "bucket",
        ], timeout: timeout))
    try validateStart(result)
    if result.cancelled { throw GitHubServiceError.cancelled }
    if result.timedOut { throw GitHubServiceError.timeout }
    if result.stdoutTruncated || result.stderrTruncated {
      throw GitHubServiceError.malformedOutput
    }
    if result.exitCode != 0 && result.exitCode != 8 {
      let message = String(data: result.stderr, encoding: .utf8)?.lowercased() ?? ""
      if result.exitCode == 1, result.stdout.isEmpty, Self.isNoChecksMessage(message) {
        return try GitHubCheckSummary(wireBuckets: [])
      }
      try validateCommand(result)
    }
    guard !result.stdoutTruncated else { throw GitHubServiceError.malformedOutput }
    do { return try GitHubParsers.checks(result.stdout, exitCode: result.exitCode) } catch {
      throw GitHubServiceError.malformedOutput
    }
  }

  public func pullRequestDetail(_ id: GitHubPullRequestID) async throws -> GitHubPullRequestDetail {
    async let summary = pullRequest(id)
    async let checks = checks(id)
    return try await GitHubPullRequestDetail(summary: summary, checks: checks)
  }

  public func liveHead(
    repository: GitHubRepositoryID, fullRef: String
  ) async throws -> GitHubHeadRefIdentity {
    let ref = try shortGitRef(fullRef)
    let endpoint = endpoint(repository: repository, prefix: "git/ref", ref: ref)
    let result = await commandRunner.run(
      GitHubCommandRequest(
        currentDirectory: "/",
        arguments: [
          "api", "--hostname", repository.host, endpoint,
        ], timeout: timeout))
    try validateCommand(result)
    do {
      return try GitHubParsers.liveHead(result.stdout, repository: repository, fullRef: fullRef)
    } catch { throw GitHubServiceError.malformedOutput }
  }

  public func createHeadObservation(
    repository: GitHubRepositoryID, fullRef: String
  ) async throws -> GitHubCreateHeadObservation {
    guard fullRef.hasPrefix("refs/heads/") else { throw GitHubServiceError.malformedOutput }
    let input = try createHeadInput(repository: repository, fullRef: fullRef)
    let result = await commandRunner.run(
      GitHubCommandRequest(
        currentDirectory: "/",
        arguments: [
          "api", "graphql", "--hostname", repository.host, "--input", "-",
        ], standardInput: input, timeout: timeout))
    try validateCommand(result)
    do {
      return try GitHubParsers.createHeadObservation(
        result.stdout, repository: repository, fullRef: fullRef)
    } catch { throw GitHubServiceError.malformedOutput }
  }

  public func createConsequence(
    _ identity: GitHubCreateConsequenceIdentity
  ) async throws -> Bool {
    let headOwner = identity.headRepositoryID.nameWithOwner.split(separator: "/")[0]
    let result = await commandRunner.run(
      GitHubCommandRequest(
        currentDirectory: "/",
        arguments: [
          "api", "--hostname", identity.baseRepositoryID.host, "--method", "GET",
          "repos/\(identity.baseRepositoryID.nameWithOwner)/pulls",
          "-f", "state=open", "-f", "base=\(identity.baseRefName)",
          "-f", "head=\(headOwner):\(identity.headRefName)", "-f", "per_page=100",
        ], timeout: timeout))
    try validateCommand(result)
    do { return try GitHubParsers.createConsequence(result.stdout, identity: identity) } catch {
      throw GitHubServiceError.malformedOutput
    }
  }

  public func mergeAuthority(
    repository: GitHubResolvedRepository, number: Int
  ) async throws -> GitHubPullRequestMergeAuthority {
    let input = try graphqlInput(repository: repository.id, number: number)
    let result = await commandRunner.run(
      GitHubCommandRequest(
        currentDirectory: "/",
        arguments: [
          "api", "graphql", "--hostname", repository.id.host, "--input", "-",
        ], standardInput: input, timeout: timeout))
    try validateCommand(result)
    do {
      let preliminary = try GitHubParsers.mergeAuthority(
        result.stdout, repository: repository.id, number: number,
        allowedMethods: repository.allowedMergeMethods,
        defaultMethod: repository.defaultMergeMethod)
      let rulesResult = await commandRunner.run(
        GitHubCommandRequest(
          currentDirectory: "/",
          arguments: [
            "api", "--hostname", repository.id.host, "--method", "GET",
            endpoint(
              repository: repository.id, prefix: "rules/branches",
              ref: preliminary.baseRefName),
            "-f", "per_page=100",
          ], timeout: timeout))
      try validateCommand(rulesResult)
      let rules = try GitHubParsers.exactBaseMergeRules(rulesResult.stdout)
      return try GitHubParsers.mergeAuthority(
        result.stdout, repository: repository.id, number: number,
        allowedMethods: repository.allowedMergeMethods,
        defaultMethod: repository.defaultMergeMethod, exactBaseRules: rules)
    } catch GitHubParseError.authorityUnavailable {
      throw GitHubServiceError.mergeQueueAuthorityUnavailable
    } catch {
      throw GitHubServiceError.malformedOutput
    }
  }

  public func createRequest(
    repository: GitHubRepositoryID, base: String, head: String, title: String, body: Data,
    draft: Bool, metadata: GitHubCreatePullRequestMetadata = .empty,
    currentDirectory: String
  ) -> GitHubCommandRequest {
    var arguments = [
      "pr", "create", "--repo", repository.repositorySelector, "--base", base,
      "--head", head, "--title", title, "--body-file", "-",
    ]
    if draft { arguments.append("--draft") }
    for reviewer in metadata.reviewerHandles { arguments += ["--reviewer", reviewer] }
    for assignee in metadata.assigneeLogins { arguments += ["--assignee", assignee] }
    for label in metadata.labelNames { arguments += ["--label", label] }
    return GitHubCommandRequest(
      currentDirectory: currentDirectory, arguments: arguments, standardInput: body,
      timeout: timeout)
  }

  public func checkoutRequest(
    repository: GitHubRepositoryID, number: Int, currentDirectory: String
  ) -> GitHubCommandRequest {
    GitHubCommandRequest(
      currentDirectory: currentDirectory,
      arguments: ["pr", "checkout", String(number), "--repo", repository.repositorySelector],
      timeout: timeout)
  }

  public func closeRequest(
    repository: GitHubRepositoryID, number: Int, currentDirectory: String
  ) -> GitHubCommandRequest {
    GitHubCommandRequest(
      currentDirectory: currentDirectory,
      arguments: ["pr", "close", String(number), "--repo", repository.repositorySelector],
      timeout: timeout)
  }

  public func mergeRequest(
    repository: GitHubRepositoryID, number: Int, headObjectID: GitObjectID,
    authorization: GitHubMergeAuthorization, currentDirectory: String
  ) -> GitHubCommandRequest {
    var arguments = ["pr", "merge", String(number), "--repo", repository.repositorySelector]
    arguments += ["--match-head-commit", headObjectID.rawValue]
    if case .ordinary(let method) = authorization {
      arguments.append(strategyFlag(method))
    }
    return GitHubCommandRequest(
      currentDirectory: currentDirectory, arguments: arguments, timeout: timeout)
  }

  public func deleteRemoteHeadRequest(
    repository: GitHubRepositoryID, fullRef: String, currentDirectory: String
  ) throws -> GitHubCommandRequest {
    let ref = "heads/\(try shortHeadRef(fullRef))"
    return GitHubCommandRequest(
      currentDirectory: currentDirectory,
      arguments: [
        "api", "--hostname", repository.host, "--method", "DELETE",
        endpoint(repository: repository, prefix: "git/refs", ref: ref),
      ], timeout: timeout)
  }

  private func validateResolution(
    _ result: GitHubCommandResult, candidateHost: String?
  ) throws {
    try validateStart(result)
    if result.cancelled { throw GitHubServiceError.cancelled }
    if result.timedOut { throw GitHubServiceError.timeout }
    if result.stdoutTruncated || result.stderrTruncated {
      throw GitHubServiceError.malformedOutput
    }
    guard result.exitCode == 0 else {
      let message = String(data: result.stderr, encoding: .utf8)?.lowercased() ?? ""
      if result.exitCode == 4 || message.contains("auth") || message.contains("login") {
        throw GitHubServiceError.authenticationRequired(candidateHost: candidateHost)
      }
      if message.contains("multiple") || message.contains("ambiguous")
        || message.contains("repo set-default")
      {
        throw GitHubServiceError.repositoryAmbiguous
      }
      if message.contains("not a git repository") || message.contains("no git remotes") {
        throw GitHubServiceError.repositoryUnresolved
      }
      throw GitHubServiceError.commandFailed
    }
  }

  private func validateCommand(_ result: GitHubCommandResult) throws {
    try validateStart(result)
    if result.cancelled { throw GitHubServiceError.cancelled }
    if result.timedOut { throw GitHubServiceError.timeout }
    if result.stdoutTruncated || result.stderrTruncated {
      throw GitHubServiceError.malformedOutput
    }
    guard result.exitCode == 0 else { throw GitHubServiceError.commandFailed }
  }

  private func validateAuthentication(_ result: GitHubCommandResult, host: String) throws {
    try validateStart(result)
    if result.cancelled { throw GitHubServiceError.cancelled }
    if result.timedOut { throw GitHubServiceError.timeout }
    if result.stdoutTruncated || result.stderrTruncated {
      throw GitHubServiceError.malformedOutput
    }
    guard result.exitCode == 0 else {
      throw GitHubServiceError.authenticationRequired(candidateHost: host)
    }
  }

  private func validateStart(_ result: GitHubCommandResult) throws {
    switch result.startFailure {
    case .executableMissing:
      throw GitHubServiceError.executableMissing
    case .environmentUnavailable:
      throw GitHubServiceError.environmentUnavailable
    case .launchFailed:
      throw GitHubServiceError.commandFailed
    case nil:
      guard result.didStart else { throw GitHubServiceError.commandFailed }
    }
  }

  private func parsePullRequests(
    _ data: Data, repository: GitHubRepositoryID
  ) throws -> [GitHubPullRequestSummary] {
    do { return try GitHubParsers.pullRequests(data, repository: repository) } catch {
      throw GitHubServiceError.malformedOutput
    }
  }

  private func shortHeadRef(_ fullRef: String) throws -> String {
    guard fullRef.hasPrefix("refs/heads/") else { throw GitHubServiceError.malformedOutput }
    let ref = String(fullRef.dropFirst("refs/heads/".count))
    guard !ref.isEmpty else { throw GitHubServiceError.malformedOutput }
    return ref
  }

  private func shortGitRef(_ fullRef: String) throws -> String {
    guard fullRef.hasPrefix("refs/") else { throw GitHubServiceError.malformedOutput }
    return String(fullRef.dropFirst("refs/".count))
  }

  private func endpoint(
    repository: GitHubRepositoryID, prefix: String, ref: String
  ) -> String {
    let parts = repository.nameWithOwner.split(separator: "/", omittingEmptySubsequences: false)
    let refParts = ref.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
    let encodedRef =
      refParts.count == 2
      ? "\(encode(String(refParts[0])))/\(encode(String(refParts[1])))"
      : encode(ref)
    return "repos/\(encode(String(parts[0])))/\(encode(String(parts[1])))/\(prefix)/\(encodedRef)"
  }

  private func encode(_ value: String) -> String {
    value.utf8.map { byte in
      switch byte {
      case 45, 46, 48...57, 65...90, 95, 97...122, 126:
        String(UnicodeScalar(byte))
      default:
        String(format: "%%%02X", byte)
      }
    }.joined()
  }

  private func graphqlInput(repository: GitHubRepositoryID, number: Int) throws -> Data {
    let names = repository.nameWithOwner.split(separator: "/")
    let query = """
      query($owner:String!,$name:String!,$number:Int!){repository(owner:$owner,name:$name){pullRequest(number:$number){baseRefName viewerCanEnableAutoMerge mergeQueue{configuration{mergeMethod}} mergeQueueEntry{id state} autoMergeRequest{mergeMethod}}}}
      """
    return try JSONSerialization.data(withJSONObject: [
      "query": query,
      "variables": [
        "owner": String(names[0]), "name": String(names[1]), "number": number,
      ],
    ])
  }

  private func currentPullRequestInput(_ head: GitHubHeadRefIdentity) throws -> Data {
    let names = head.repositoryID.nameWithOwner.split(separator: "/")
    let query = """
      query($owner:String!,$name:String!,$qualifiedName:String!){repository(owner:$owner,name:$name){ref(qualifiedName:$qualifiedName){target{oid} associatedPullRequests(first:30,states:OPEN){nodes{number title state isDraft baseRefName headRefName headRefOid repository{nameWithOwner url} headRepository{nameWithOwner url} isCrossRepository mergeable mergeStateStatus url updatedAt}}}}}
      """
    return try JSONSerialization.data(withJSONObject: [
      "query": query,
      "variables": [
        "owner": String(names[0]), "name": String(names[1]),
        "qualifiedName": head.fullRef,
      ],
    ])
  }

  private func createHeadInput(
    repository: GitHubRepositoryID, fullRef: String
  ) throws -> Data {
    let names = repository.nameWithOwner.split(separator: "/")
    let query = """
      query($owner:String!,$name:String!,$qualifiedName:String!){repository(owner:$owner,name:$name){owner{__typename login} ref(qualifiedName:$qualifiedName){target{oid}}}}
      """
    return try JSONSerialization.data(withJSONObject: [
      "query": query,
      "variables": [
        "owner": String(names[0]), "name": String(names[1]), "qualifiedName": fullRef,
      ],
    ])
  }

  private static func isNoChecksMessage(_ message: String) -> Bool {
    message.range(
      of: #"^no checks reported on the '[^\n]+' branch\n?$"#,
      options: .regularExpression) != nil
  }

  private func strategyFlag(_ method: GitHubMergeMethod) -> String {
    switch method {
    case .mergeCommit: "--merge"
    case .squash: "--squash"
    case .rebase: "--rebase"
    }
  }
}
