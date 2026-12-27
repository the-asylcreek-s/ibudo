import Foundation
import IbudoCore

public enum GitHubServiceError: Error, Equatable, Sendable {
  case executableMissing
  case environmentUnavailable
  case unsupportedNetworkConfiguration
  case repositoryUnresolved
  case repositoryAmbiguous
  case authenticationRequired(candidateHost: String?)
  case malformedOutput
  case timeout
  case cancelled
  case commandFailed
  /// The request got no answer from GitHub.
  case unreachable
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
  static let pullRequestSelection = """
    number title state isDraft baseRefName headRefName headRefOid author { login avatarUrl(size:64) }
    headRepository { nameWithOwner url } isCrossRepository mergeable reviewDecision url updatedAt
    latestOpinionatedReviews(first:10) { nodes { state author { login } } }
    """

  let executor: any GitHubHTTPExecuting
  let timeout: TimeInterval
  private let gitRunner: any GitCommandRunning
  private let environmentResolver: any RepositoryEnvironmentResolving

  public init(
    executor: any GitHubHTTPExecuting = GitHubRoutingHTTPExecutor(),
    gitRunner: any GitCommandRunning = GitHubRoutingGitRunner(),
    environmentResolver: any RepositoryEnvironmentResolving = RepositoryEnvironmentResolver(),
    timeout: TimeInterval = 15
  ) {
    self.executor = executor
    self.gitRunner = gitRunner
    self.environmentResolver = environmentResolver
    self.timeout = timeout
  }

  var forwardedOwner: ServerGitHubService? {
    GitHubEnvironmentScope.current?.remoteBackend?.forwardedGitHub
  }

  func readForwarded(
    _ read: ServerGitHubRead, repository: GitHubRepositoryID? = nil
  ) async throws -> ServerGitHubReadResult<ServerGitHubJSON> {
    guard let forwardedOwner else { throw GitHubServiceError.environmentUnavailable }
    do {
      let result: ServerGitHubReadResult<ServerGitHubJSON> = try await forwardedOwner.read(read)
      guard try repository.map({ try result.repository.validatedID() == $0 }) ?? true else {
        throw GitHubServiceError.repositoryUnresolved
      }
      for renamed in result.renamed ?? [] {
        GitHubRepositoryNames.record(
          try renamed.from.validatedID(), answer: try renamed.to.validatedID())
      }
      return result
    } catch let error as ServerServiceError {
      guard case .remote(let code, _) = error else { throw error }
      // The same failures a local read reports, so the panel says the same about them.
      switch code {
      case "authenticationRequired":
        throw GitHubServiceError.authenticationRequired(candidateHost: repository?.host)
      case "credentialExecutableMissing": throw GitHubServiceError.executableMissing
      case "repositoryUnresolved": throw GitHubServiceError.repositoryUnresolved
      case "repositoryAmbiguous": throw GitHubServiceError.repositoryAmbiguous
      case "unsupportedNetworkConfiguration":
        throw GitHubServiceError.unsupportedNetworkConfiguration
      case "environmentUnavailable": throw GitHubServiceError.environmentUnavailable
      case "timeout": throw GitHubServiceError.timeout
      case "transport": throw GitHubServiceError.unreachable
      default: throw error
      }
    }
  }

  private func forwardedRepository(
    expected: GitHubRepositoryID? = nil
  ) async throws -> GitHubResolvedRepository {
    let result = try await readForwarded(.repository, repository: expected)
    let repositoryID = try result.repository.validatedID()
    GitHubRepositoryNames.record(repositoryID, answer: repositoryID)
    return try GitHubParsers.resolvedRepository(
      graphQL: result.data.graphQLBody(), asked: repositoryID, usesOwnerIdentity: true)
  }

  public func forwardedHead(
    fullRef: String, remote: String?, expected: GitHubRepositoryID? = nil
  ) async throws -> GitHubCreateHeadObservation {
    let result = try await readForwarded(.head(fullRef: fullRef, remote: remote))
    guard result.headRef == fullRef, let head = try result.headRepository?.validatedID(),
      expected == nil || expected == head
    else { throw GitHubServiceError.repositoryUnresolved }
    return try GitHubParsers.createHeadObservation(
      result.data.graphQLBody(), repository: head, fullRef: fullRef)
  }

  public func resolveRepository(
    at currentDirectory: String, candidateHost: String? = nil
  ) async throws -> GitHubResolvedRepository {
    guard currentDirectory.hasPrefix("/"), currentDirectory != "/" else {
      throw GitHubServiceError.repositoryUnresolved
    }
    if let scope = GitHubEnvironmentScope.current, forwardedOwner != nil {
      guard GitRepositoryPath.lexicalRoot(currentDirectory) == scope.repositoryID.root else {
        throw GitHubServiceError.repositoryUnresolved
      }
      let repository = try await forwardedRepository()
      guard candidateHost == nil || candidateHost == repository.id.host else {
        throw GitHubServiceError.repositoryUnresolved
      }
      return repository
    }
    let repository: GitRepositoryID
    if let scope = GitHubEnvironmentScope.current, scope.remoteBackend != nil {
      guard GitRepositoryPath.lexicalRoot(currentDirectory) == scope.repositoryID.root else {
        throw GitHubServiceError.repositoryUnresolved
      }
      repository = scope.repositoryID
    } else {
      repository = GitRepositoryID(
        root: currentDirectory,
        endpoint: GitHubEnvironmentScope.current?.repositoryID.endpoint ?? .local)
    }
    guard repository.root != "/" else { throw GitHubServiceError.repositoryUnresolved }
    return try await GitHubEnvironmentScope.withRepository(repository) {
      let candidate = try await GitHubRepositoryDiscovery(
        runner: gitRunner, environmentResolver: environmentResolver
      ).resolve(root: repository.root, candidateHost: candidateHost)
      return try await currentRepository(candidate)
    }
  }

  public func resolveRepository(_ candidate: GitHubRepositoryID) async throws
    -> GitHubResolvedRepository
  {
    if forwardedOwner != nil { return try await forwardedRepository(expected: candidate) }
    let repository = try await currentRepository(candidate)
    guard repository.id == candidate else { throw GitHubServiceError.repositoryUnresolved }
    return repository
  }

  /// The repository a remote names, under the name it has now.
  func currentRepository(_ candidate: GitHubRepositoryID) async throws -> GitHubResolvedRepository {
    let input = try graphQLInput(
      repository: candidate,
      selection: """
        nameWithOwner url defaultBranchRef { name } mergeCommitAllowed squashMergeAllowed
        rebaseMergeAllowed viewerDefaultMergeMethod
        """, viewer: true)
    let body = try await GitHubMergeTiming.read("repository") {
      try await graphQLTransport(host: candidate.host, input: input)
    }
    let repository = try GitHubParsers.resolvedRepository(graphQL: body, asked: candidate)
    GitHubRepositoryNames.record(candidate, answer: repository.id)
    return repository
  }

  /// The name a remote's repository has now. GitHub is asked once: a fork can still have the name
  /// from before a rename, because nothing else has to ask about it.
  public func currentName(
    of named: GitHubRepositoryID, remote: String, headFullRef: String
  ) async throws -> GitHubRepositoryID {
    guard !GitHubRepositoryNames.isKnown(named) else { return GitHubRepositoryNames.current(named) }
    guard forwardedOwner != nil else { return try await currentRepository(named).id }
    let current = try await forwardedHead(fullRef: headFullRef, remote: remote).repositoryID
    GitHubRepositoryNames.record(named, answer: current)
    return current
  }

  /// The repository a push to a remote's address reaches. Another repository can take the old name
  /// of a renamed one, so a remembered answer is not enough here.
  public func pushDestination(_ named: GitHubRepositoryID) async throws -> GitHubRepositoryID {
    guard GitHubRepositoryNames.current(named) != named else { return named }
    return try await currentRepository(named).id
  }

  public func pullRequests(_ query: GitHubPullRequestListQuery) async throws
    -> [GitHubPullRequestSummary]
  {
    if forwardedOwner != nil {
      let result = try await readForwarded(
        .list(filter: query.filter, selection: query.currentBranch == nil ? .repository : .currentBranch),
        repository: query.repositoryID)
      if let current = query.currentBranch, result.headRef != current.headFullRef {
        throw GitHubServiceError.repositoryUnresolved
      }
      let rows = try listRows(body: result.data.graphQLBody(), repositoryID: query.repositoryID)
      guard let current = query.currentBranch else { return rows }
      let head = try result.headRepository?.validatedID() ?? query.repositoryID
      return await pushedRows(rows, to: head) {
        let head = try await self.forwardedHead(
          fullRef: current.headFullRef, remote: current.remoteName)
        return head.repositoryID
      }
    }
    let states: [String]
    switch query.filter {
    case .open: states = ["OPEN"]
    case .closed: states = ["CLOSED", "MERGED"]
    case .merged: states = ["MERGED"]
    case .all: states = ["OPEN", "CLOSED", "MERGED"]
    }
    var variables: [String: Any] = ["states": states]
    if let current = query.currentBranch {
      variables["head"] = try shortHeadRef(current.headFullRef)
    }
    let input = try graphQLInput(
      repository: query.repositoryID,
      selection: """
        pullRequests(first:30,states:$states,headRefName:$head,orderBy:{field:UPDATED_AT,direction:DESC}) {
          nodes { \(Self.pullRequestSelection) }
        }
        """, definitions: ",$states:[PullRequestState!],$head:String", variables: variables)
    guard let current = query.currentBranch else {
      let body = try await graphQLTransport(host: query.repositoryID.host, input: input)
      return try listRows(body: body, repositoryID: query.repositoryID)
    }
    async let head = headRepository(remote: current.remoteName, base: query.repositoryID)
    let body = try await graphQLTransport(host: query.repositoryID.host, input: input)
    let rows = try listRows(body: body, repositoryID: query.repositoryID)
    // GitHub matches the branch by name alone, so other people's forks answer too.
    let pushedTo = try await head
    return await pushedRows(rows, to: pushedTo) {
      try await self.currentRepository(pushedTo).id
    }
  }

  /// The rows whose head is `head`. When only other people's rows came back, `head` can be a fork's
  /// name from before a rename, so GitHub is asked once for the name it has now.
  private func pushedRows(
    _ rows: [GitHubPullRequestSummary], to head: GitHubRepositoryID,
    currentName: () async throws -> GitHubRepositoryID
  ) async -> [GitHubPullRequestSummary] {
    let pushed = rows.filter { $0.headRepositoryID == head }
    guard pushed.isEmpty, !rows.isEmpty, !GitHubRepositoryNames.isKnown(head),
      let current = try? await currentName()
    else { return pushed }
    GitHubRepositoryNames.record(head, answer: current)
    return rows.filter { $0.headRepositoryID == current }
  }

  /// The repository a remote pushes to, or `base` when the remote is not on the same GitHub host.
  private func headRepository(remote: String, base: GitHubRepositoryID) async throws
    -> GitHubRepositoryID
  {
    guard let checkout = GitHubEnvironmentScope.current?.repositoryID else {
      throw GitHubServiceError.repositoryUnresolved
    }
    let remoteURL = try await GitHubRemoteURLResolver.remoteURL(
      remote, in: checkout, runner: gitRunner, timeout: 5)
    guard (try? GitHubPublishedHeadResolver.repositoryID(remoteURL)) != nil else { return base }
    let head = try await GitHubRemoteURLResolver().resolve(remoteURL, root: checkout.root)
    return head.host == base.host ? GitHubRepositoryNames.current(head) : base
  }

  private func listRows(body: Data, repositoryID: GitHubRepositoryID) throws
    -> [GitHubPullRequestSummary]
  {
    let rows: [GitHubPullRequestSummary]?
    do {
      rows = try GitHubParsers.pullRequestList(
        graphQL: body, repository: repositoryID, includesAvatars: true)
    } catch { throw GitHubServiceError.malformedOutput }
    guard let rows else { throw GitHubServiceError.repositoryUnresolved }
    return rows
  }

  public func currentPullRequest(_ identity: GitHubCurrentBranchQueryIdentity) async throws
    -> GitHubPullRequestSummary?
  {
    let headRef = try shortHeadRef(identity.head.fullRef)
    _ = try shortHeadRef(identity.localFullRef)
    guard let remoteHeadObjectID = identity.head.objectID else { return nil }
    guard identity.head.repositoryID.host == identity.repositoryID.host else {
      throw GitHubServiceError.malformedOutput
    }
    if forwardedOwner != nil {
      let result = try await readForwarded(.current, repository: identity.repositoryID)
      if case .null = result.data { return nil }
      guard result.headRef == identity.head.fullRef,
        try result.headRepository?.validatedID() == identity.head.repositoryID,
        let summary = try parsePullRequests(
          JSONEncoder().encode([result.data]), repository: identity.repositoryID).first,
        summary.state == .open, summary.headRepositoryID == identity.head.repositoryID,
        summary.headRefName == headRef, summary.headObjectID == remoteHeadObjectID
      else { throw GitHubServiceError.malformedOutput }
      return summary
    }
    let body = try await graphQL(
      host: identity.repositoryID.host, input: currentPullRequestInput(identity.head))
    let rows: [GitHubPullRequestSummary]
    do {
      rows = try GitHubParsers.currentPullRequests(
        body, baseRepository: identity.repositoryID,
        headRepository: identity.head.repositoryID, headRefName: headRef,
        expectedHeadObjectID: remoteHeadObjectID)
    } catch { throw GitHubServiceError.malformedOutput }
    return rows.first {
      $0.headRepositoryID == identity.head.repositoryID && $0.headRefName == headRef
        && $0.headObjectID == remoteHeadObjectID
    }
  }

  public func pullRequest(_ id: GitHubPullRequestID) async throws -> GitHubPullRequestSummary {
    let body: Data
    if forwardedOwner != nil {
      body = try await readForwarded(.detail(number: id.number), repository: id.repositoryID)
        .data.graphQLBody()
    } else {
      let input = try graphQLInput(
        repository: id.repositoryID,
        selection: "pullRequest(number:$number) { \(Self.pullRequestSelection) }",
        definitions: ",$number:Int!", variables: ["number": id.number])
      body = try await graphQLTransport(host: id.repositoryID.host, input: input)
    }
    let detail: GitHubPullRequestSummary??
    do {
      detail = try GitHubParsers.pullRequestDetail(
        graphQL: body, repository: id.repositoryID, includesAvatars: true)
    } catch { throw GitHubServiceError.malformedOutput }
    guard let detail else { throw GitHubServiceError.repositoryUnresolved }
    guard let summary = detail, summary.id == id else { throw GitHubServiceError.malformedOutput }
    return summary
  }

  public func checks(_ id: GitHubPullRequestID) async throws -> GitHubCheckSummary {
    try await GitHubCheckReader(executor: executor, timeout: timeout).read(id)
  }

  /// Reads the checks of many pull requests in a few aliased requests. Each outcome stands alone.
  public func checksBatch(_ ids: [GitHubPullRequestID]) async -> GitHubCheckBatchResults {
    await GitHubCheckReader(executor: executor, timeout: timeout).readMany(ids)
  }

  /// Everything the status of one pull request is made of, in one request unless its checks
  /// need more pages.
  public func pullRequestStatusDetail(_ id: GitHubPullRequestID) async throws
    -> GitHubPullRequestStatusDetail
  {
    try await GitHubCheckReader(executor: executor, timeout: timeout).statusDetail(id)
  }

  private enum DetailRead: Sendable {
    case summary(GitHubPullRequestSummary)
    case checks(GitHubCheckSummary)
  }

  public func pullRequestDetail(_ id: GitHubPullRequestID) async throws -> GitHubPullRequestDetail {
    try await withThrowingTaskGroup(of: DetailRead.self) { group in
      group.addTask {
        .summary(try await GitHubMergeTiming.read("summary") { try await self.pullRequest(id) })
      }
      group.addTask {
        .checks(try await GitHubMergeTiming.read("checks") { try await self.checks(id) })
      }
      var summary: GitHubPullRequestSummary?
      var checks: GitHubCheckSummary?
      for try await read in group {
        switch read {
        case .summary(let result): summary = result
        case .checks(let result): checks = result
        }
      }
      guard let summary, let checks else { throw GitHubServiceError.malformedOutput }
      return GitHubPullRequestDetail(summary: summary, checks: checks)
    }
  }

  /// Nil when GitHub has no such branch.
  public func liveHeadIfPresent(repository: GitHubRepositoryID, fullRef: String) async throws
    -> GitHubHeadRefIdentity?
  {
    let path = endpoint(repository: repository, prefix: "git/ref", ref: try shortGitRef(fullRef))
    let response = try await executor.execute(
      GitHubHTTPRequest(host: repository.host, path: path, timeout: timeout))
    if response.statusCode == 404 { return nil }
    let body = try response.requireBody(host: repository.host)
    do { return try GitHubParsers.liveHead(body, repository: repository, fullRef: fullRef) } catch {
      throw GitHubServiceError.malformedOutput
    }
  }

  public func createHeadObservation(
    repository: GitHubRepositoryID, fullRef: String, remote: String? = nil
  ) async throws -> GitHubCreateHeadObservation
  {
    if forwardedOwner != nil {
      return try await forwardedHead(fullRef: fullRef, remote: remote, expected: repository)
    }
    _ = try shortHeadRef(fullRef)
    let body = try await graphQL(
      host: repository.host, input: createHeadInput(repository: repository, fullRef: fullRef))
    do {
      return try GitHubParsers.createHeadObservation(body, repository: repository, fullRef: fullRef)
    } catch { throw GitHubServiceError.malformedOutput }
  }

  public func createConsequence(_ identity: GitHubCreateConsequenceIdentity) async throws -> Bool {
    let headOwner = identity.headRepositoryID.nameWithOwner.split(separator: "/")[0]
    let path =
      "repos/\(identity.baseRepositoryID.nameWithOwner)/pulls?state=open&base=\(encode(identity.baseRefName))&head=\(encode("\(headOwner):\(identity.headRefName)"))&per_page=100"
    let result = await executor.execute(
      GitHubHTTPRequest(host: identity.baseRepositoryID.host, path: path, timeout: timeout))
    let body = try result.requireBody(host: identity.baseRepositoryID.host)
    // An incomplete result cannot establish absence for mutation reconciliation.
    guard !(result.headers["link"] ?? "").contains("rel=\"next\"") else {
      throw GitHubServiceError.malformedOutput
    }
    do { return try GitHubParsers.createConsequence(body, identity: identity) } catch {
      throw GitHubServiceError.malformedOutput
    }
  }

  /// With `expectedBaseRefName`, the base branch rules are read alongside the authority and
  /// used only if the authority reports that base.
  public func mergeAuthority(
    repository: GitHubResolvedRepository, number: Int, expectedBaseRefName: String? = nil
  ) async throws -> GitHubPullRequestMergeAuthority {
    if forwardedOwner != nil {
      let result = try await readForwarded(
        .mergeAuthority(number: number, baseRef: expectedBaseRefName), repository: repository.id)
      guard let rules = result.rules else { throw GitHubServiceError.mergeQueueAuthorityUnavailable }
      do {
        return try GitHubParsers.mergeAuthority(
          result.data.graphQLBody(), repository: repository.id, number: number,
          allowedMethods: repository.allowedMergeMethods, defaultMethod: repository.defaultMergeMethod,
          exactBaseRules: GitHubParsers.exactBaseMergeRules(JSONEncoder().encode(rules)))
      } catch GitHubParseError.authorityUnavailable {
        throw GitHubServiceError.mergeQueueAuthorityUnavailable
      }
    }
    async let earlyRules = earlyBaseRules(repository.id, baseRefName: expectedBaseRefName)
    let body: Data
    do {
      body = try await GitHubMergeTiming.read("authority") {
        try await graphQL(
          host: repository.id.host, input: graphqlInput(repository: repository.id, number: number))
      }
    } catch GitHubServiceError.malformedOutput {
      throw GitHubServiceError.mergeQueueAuthorityUnavailable
    }
    do {
      let preliminary = try GitHubParsers.mergeAuthority(
        body, repository: repository.id, number: number,
        allowedMethods: repository.allowedMergeMethods, defaultMethod: repository.defaultMergeMethod
      )
      let result: GitHubHTTPResult
      if let early = await earlyRules, preliminary.baseRefName == expectedBaseRefName {
        result = early
      } else {
        result = await exactBaseRules(repository.id, baseRefName: preliminary.baseRefName)
      }
      let rulesBody = try result.requireBody(host: repository.id.host)
      guard !(result.headers["link"] ?? "").contains("rel=\"next\"") else {
        throw GitHubParseError.authorityUnavailable
      }
      let rules = try GitHubParsers.exactBaseMergeRules(rulesBody)
      return try GitHubParsers.mergeAuthority(
        body, repository: repository.id, number: number,
        allowedMethods: repository.allowedMergeMethods,
        defaultMethod: repository.defaultMergeMethod, exactBaseRules: rules)
    } catch GitHubParseError.authorityUnavailable {
      throw GitHubServiceError.mergeQueueAuthorityUnavailable
    } catch let error as GitHubServiceError { throw error } catch {
      throw GitHubServiceError.malformedOutput
    }
  }

  private func earlyBaseRules(
    _ repository: GitHubRepositoryID, baseRefName: String?
  ) async -> GitHubHTTPResult? {
    guard let baseRefName else { return nil }
    return await exactBaseRules(repository, baseRefName: baseRefName)
  }

  private func exactBaseRules(
    _ repository: GitHubRepositoryID, baseRefName: String
  ) async -> GitHubHTTPResult {
    let path =
      endpoint(repository: repository, prefix: "rules/branches", ref: baseRefName)
      + "?per_page=100"
    return await GitHubMergeTiming.read("exact_base_rules") {
      await executor.execute(GitHubHTTPRequest(host: repository.host, path: path, timeout: timeout))
    }
  }

  func graphQL(host: String, input: Data) async throws -> Data {
    let body = try await graphQLTransport(host: host, input: input)
    _ = try graphQLData(body)
    return body
  }

  /// For callers that validate the envelope themselves while decoding, in a single pass.
  func graphQLTransport(host: String, input: Data) async throws -> Data {
    try await executor.execute(
      GitHubHTTPRequest(
        host: host, path: "graphql", method: .post,
        semantics: .read, body: input, timeout: timeout)
    ).requireBody(host: host)
  }

  func graphQLInput(
    repository: GitHubRepositoryID, selection: String, definitions: String = "",
    variables: [String: Any] = [:], viewer: Bool = false
  ) throws -> Data {
    let parts = repository.nameWithOwner.split(separator: "/")
    var values = variables
    values["owner"] = String(parts[0])
    values["name"] = String(parts[1])
    return try JSONSerialization.data(withJSONObject: [
      "query":
        "query($owner:String!,$name:String!\(definitions)){\(viewer ? "viewer { login }" : "") repository(owner:$owner,name:$name){\(selection)}}",
      "variables": values,
    ])
  }

  func graphQLData(_ body: Data) throws -> [String: Any] {
    guard let root = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
      root["errors"] == nil || (root["errors"] as? [Any])?.isEmpty == true,
      let data = root["data"] as? [String: Any]
    else { throw GitHubServiceError.malformedOutput }
    return data
  }

  func graphQLRepository(_ body: Data) throws -> [String: Any] {
    guard let repository = try graphQLData(body)["repository"] as? [String: Any]
    else { throw GitHubServiceError.repositoryUnresolved }
    return repository
  }

  private func parsePullRequests(
    _ data: Data, repository: GitHubRepositoryID
  ) throws -> [GitHubPullRequestSummary] {
    do {
      return try GitHubParsers.pullRequests(data, repository: repository, includesAvatars: true)
    } catch {
      throw GitHubServiceError.malformedOutput
    }
  }

  func shortHeadRef(_ fullRef: String) throws -> String {
    guard fullRef.hasPrefix("refs/heads/") else { throw GitHubServiceError.malformedOutput }
    let ref = String(fullRef.dropFirst("refs/heads/".count))
    guard !ref.isEmpty else { throw GitHubServiceError.malformedOutput }
    return ref
  }

  private func shortGitRef(_ fullRef: String) throws -> String {
    guard fullRef.hasPrefix("refs/") else { throw GitHubServiceError.malformedOutput }
    return String(fullRef.dropFirst("refs/".count))
  }

  func endpoint(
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

  func encode(_ value: String) -> String {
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
      query($owner:String!,$name:String!,$qualifiedName:String!){repository(owner:$owner,name:$name){ref(qualifiedName:$qualifiedName){target{oid} associatedPullRequests(first:30,states:OPEN){nodes{repository{nameWithOwner url} \(Self.pullRequestSelection)}}}}}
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

}
