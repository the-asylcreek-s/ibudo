import Foundation
import IbudoCore
@testable import IbudoServices
import Testing

@Suite struct GitAuthorAvatarSwiftPMTests {
  @Test func assetDestinationsCannotBecomeCredentialedAPIOrArbitraryRequests() throws {
    let good = URL(string: "https://avatars.githubusercontent.com/u/123?s=64")!
    #expect(
      try GitHubHTTPRequest(host: "github.com", path: "avatar", avatarURL: good).destination()
        == good)
    for raw in [
      "http://avatars.githubusercontent.com/u/1", "https://github.com/user",
      "https://evil.test/u/1", "https://avatars.githubusercontent.com:444/u/1",
      "https://token@avatars.githubusercontent.com/u/1",
      "https://avatars.githubusercontent.com/u/../1",
    ] {
      #expect(!GitHubAvatarURL.isAllowed(URL(string: raw)!, host: "github.com"))
    }
    #expect(
      GitHubAvatarURL.isAllowed(
        URL(string: "https://git.example.test/avatars/u/1")!, host: "git.example.test"))
    #expect(
      !GitHubAvatarURL.isAllowed(
        URL(string: "https://git.example.test/api/v3/user")!, host: "git.example.test"))
    #expect(throws: GitHubHTTPFailure.invalidRequest) {
      try GitHubHTTPRequest(host: "github.com", path: "avatar", method: .post, avatarURL: good)
        .destination()
    }
  }

  @Test func commitBatchRetainsValidRowsWhenAnotherCommitIsUnpublished() async throws {
    let oid = String(repeating: "a", count: 40)
    let other = String(repeating: "b", count: 40)
    let executor = AvatarExecutor(
      body: Data(
        #"{"data":{"repository":{"c0":{"author":{"avatarUrl":"https://avatars.githubusercontent.com/u/1"}},"c1":null}},"errors":[{"message":"missing commit"}]}"#
          .utf8))
    let result = try await GitHubService(executor: executor).commitAvatarURLs(
      repository: GitHubRepositoryID(host: "github.com", nameWithOwner: "o/r"),
      commits: [oid, other])
    #expect(result.count == 1)
    #expect(result[oid]?.host == "avatars.githubusercontent.com")
    let request = try #require(await executor.requests.first)
    let json = try #require(try JSONSerialization.jsonObject(with: request.body!) as? [String: Any])
    #expect((json["variables"] as? [String: Any])?["oid0"] as? String == oid)
    #expect((json["variables"] as? [String: Any])?["oid1"] as? String == other)
  }

  @Test func imageURLCacheIsSharedAcrossRepositories() async {
    let executor = AvatarExecutor(body: Data([1, 2, 3]))
    let service = GitAuthorAvatarService(executor: executor)
    let source = GitAuthorAvatarSource.image(
      host: "github.com", url: URL(string: "https://avatars.githubusercontent.com/u/1")!)
    let first = await service.images(
      repository: GitRepositoryID(root: "/a"), sources: [source, source])
    let cached = await service.images(repository: GitRepositoryID(root: "/a"), sources: [source])
    #expect(first.images == cached.images && first.images[source] == Data([1, 2, 3]))
    #expect(await executor.requests.count == 1)
    _ = await service.images(repository: GitRepositoryID(root: "/b"), sources: [source])
    #expect(await executor.requests.count == 1)
  }

  @Test func authorEmailsAreSharedAcrossRepositoriesButNotProviderHosts() async throws {
    try await GitHubEnvironmentScope.$environmentResolver.withValue(NoOpAvatarEnvironment()) {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: root) }
      let repository = GitRepositoryID(root: root.path)
      let other = root.appendingPathComponent("other")
      let enterprise = root.appendingPathComponent("enterprise")
      for directory in [other, enterprise] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      }
      let executor = AuthorFallbackExecutor()
      let service = GitAuthorAvatarService(
        executor: executor,
        gitRunner: AvatarRepository(remotes: [
          other.path: "https://github.com/o/other.git",
          enterprise.path: "https://example.ghe.com/o/r.git",
        ]))
      let known = GitAuthorAvatarSource.commit(
        String(repeating: "a", count: 40), email: "author@example.test")
      let missing = GitAuthorAvatarSource.commit(
        String(repeating: "b", count: 40), email: "author@example.test")
      let unrelated = GitAuthorAvatarSource.commit(
        String(repeating: "c", count: 40), email: "other@example.test")
      let unknown = GitAuthorAvatarSource.commit(String(repeating: "d", count: 40))
      let first = await service.images(
        repository: repository, sources: [missing, known, unrelated, unknown])
      #expect(first.images[known] == Data([1, 2, 3]))
      #expect(first.images[missing] == first.images[known])
      #expect(first.images[unrelated] == nil)
      #expect(first.images[unknown] == nil)
      let cached = await service.images(repository: repository, sources: [missing])
      #expect(cached.images[missing] == first.images[known])
      let anotherRepository = await service.images(
        repository: GitRepositoryID(root: other.path), sources: [missing])
      #expect(anotherRepository.images[missing] == first.images[known])
      #expect(await executor.commitQueries == 1)
      #expect(await executor.imageDownloads == 1)
      let anotherHost = await service.images(
        repository: GitRepositoryID(root: enterprise.path), sources: [missing])
      #expect(anotherHost.images[missing] == nil)
      #expect(await executor.commitQueries == 2)
      let pr = GitAuthorAvatarSource.image(
        host: "github.com", url: URL(string: "https://avatars.githubusercontent.com/u/1")!)
      let prImages = await service.images(repository: repository, sources: [pr])
      #expect(prImages.images[pr] == first.images[known])
      #expect(await executor.imageDownloads == 1)
    }
  }

  @Test func commitURLsAreScopedToHostedRepositoryAndIndependentOfEmail() async throws {
    try await GitHubEnvironmentScope.$environmentResolver.withValue(NoOpAvatarEnvironment()) {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: root) }
      let other = root.appendingPathComponent("other")
      try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
      let executor = AuthorFallbackExecutor()
      let service = GitAuthorAvatarService(
        executor: executor,
        gitRunner: AvatarRepository(remotes: [other.path: "https://github.com/o/other.git"]))
      let oid = String(repeating: "a", count: 40)
      let source = GitAuthorAvatarSource.commit(oid)
      let repository = GitRepositoryID(root: root.path)
      _ = await service.images(repository: repository, sources: [source])
      let named = GitAuthorAvatarSource.commit(oid, email: "new@example.test")
      let repeated = await service.images(repository: repository, sources: [named])
      #expect(repeated.images[named] == Data([1, 2, 3]))
      #expect(await executor.commitQueries == 1)
      _ = await service.images(repository: GitRepositoryID(root: other.path), sources: [source])
      #expect(await executor.commitQueries == 2)
      #expect(await executor.imageDownloads == 1)
    }
  }

  @Test func unmatchedCommitIsDefiniteAndNotRequeriedWithinTTL() async throws {
    try await withHostedRepository { root, executor, service in
      let unmatched = GitAuthorAvatarSource.commit(String(repeating: "b", count: 40))
      let first = await service.images(repository: root, sources: [unmatched])
      let second = await service.images(repository: root, sources: [unmatched])
      #expect(first.images.isEmpty && first.retryable.isEmpty)
      #expect(second.images.isEmpty && second.retryable.isEmpty)
      #expect(await executor.commitQueries == 1)
    }
  }

  @Test func transportFailureIsRetryableAndRecovers() async throws {
    try await withHostedRepository(failingCommitQueries: 1) { root, executor, service in
      let source = GitAuthorAvatarSource.commit(String(repeating: "a", count: 40))
      let failed = await service.images(repository: root, sources: [source])
      #expect(failed.images.isEmpty && failed.retryable == [source])
      let recovered = await service.images(repository: root, sources: [source])
      #expect(recovered.images[source] == Data([1, 2, 3]) && recovered.retryable.isEmpty)
      #expect(await executor.commitQueries == 2)
    }
  }

  private func withHostedRepository(
    failingCommitQueries: Int = 0,
    _ body: (GitRepositoryID, AuthorFallbackExecutor, GitAuthorAvatarService) async throws -> Void
  ) async throws {
    try await GitHubEnvironmentScope.$environmentResolver.withValue(NoOpAvatarEnvironment()) {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: root) }
      let executor = AuthorFallbackExecutor(failingCommitQueries: failingCommitQueries)
      let service = GitAuthorAvatarService(executor: executor, gitRunner: AvatarRepository())
      try await body(GitRepositoryID(root: root.path), executor, service)
    }
  }

  @Test func fullHistoryDoesNotStarvePullRequestAvatars() async {
    await GitHubEnvironmentScope.$environmentResolver.withValue(NoOpAvatarEnvironment()) {
      let executor = AvatarExecutor(body: Data([1]))
      let service = GitAuthorAvatarService(executor: executor, gitRunner: NoAvatarRepository())
      let commits = (0..<50).map { GitAuthorAvatarSource.commit(String(format: "%040x", $0)) }
      let authors = (1...30).map {
        GitAuthorAvatarSource.image(
          host: "github.com",
          url: URL(string: "https://avatars.githubusercontent.com/u/\($0)")!)
      }
      let result = await service.images(
        repository: GitRepositoryID(root: "/fixture"), sources: commits + authors)
      #expect(authors.allSatisfy { result.images[$0] != nil })
      #expect(await executor.requests.count == 30)
    }
  }

  @Test func closingOneViewDoesNotCancelAnotherViewOrPoisonRetry() async {
    let executor = CancellableAvatarExecutor()
    let service = GitAuthorAvatarService(executor: executor)
    let source = GitAuthorAvatarSource.image(
      host: "github.com", url: URL(string: "https://avatars.githubusercontent.com/u/1")!)
    let repository = GitRepositoryID(root: "/fixture")
    let first = Task { await service.images(repository: repository, sources: [source]) }
    while await executor.calls == 0 { await Task.yield() }
    let second = Task { await service.images(repository: repository, sources: [source]) }
    first.cancel()
    _ = await first.value
    let result = await second.value
    #expect(result.images[source] == Data([1]))
    let retry = await service.images(repository: repository, sources: [source])
    #expect(retry.images[source] == Data([1]))
  }

  @Test func prAuthorSurvivesCacheAndOldRecordsRemainReadable() throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "o/r")
    let row: [String: Any] = [
      "number": 1, "title": "Avatar", "state": "OPEN", "isDraft": false,
      "baseRefName": "main", "headRefName": "feature",
      "headRefOid": String(repeating: "a", count: 40),
      "mergeable": "UNKNOWN", "mergeStateStatus": "UNKNOWN", "url": "https://github.com/o/r/pull/1",
      "updatedAt": "2026-10-23T12:00:00Z",
      "author": ["login": "person", "avatarUrl": "https://avatars.githubusercontent.com/u/1"],
    ]
    let parsed = try GitHubParsers.pullRequests(
      JSONSerialization.data(withJSONObject: [row]), repository: repository)[0]
    #expect(parsed.author?.login == "person")
    let encoded = try JSONEncoder().encode(parsed)
    #expect(try JSONDecoder().decode(GitHubPullRequestSummary.self, from: encoded) == parsed)
    var old = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    old.removeValue(forKey: "author")
    let decoded = try JSONDecoder().decode(
      GitHubPullRequestSummary.self, from: JSONSerialization.data(withJSONObject: old))
    #expect(decoded.author == nil)
  }
}

private struct NoOpAvatarEnvironment: RepositoryEnvironmentResolving {
  func resolve(root: String) async throws -> [String: String] { [:] }
}

private actor AvatarExecutor: GitHubHTTPExecuting {
  var requests: [GitHubHTTPRequest] = []
  let body: Data
  init(body: Data) { self.body = body }
  func execute(_ request: GitHubHTTPRequest) async -> GitHubHTTPResult {
    requests.append(request)
    return GitHubHTTPResult(body: body, statusCode: 200)
  }
}

private struct NoAvatarRepository: GitCommandRunning {
  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    .init(stdout: Data(), stderr: Data(), exitCode: 1, commandSummary: "git")
  }
}

private actor CancellableAvatarExecutor: GitHubHTTPExecuting {
  var calls = 0
  func execute(_ request: GitHubHTTPRequest) async -> GitHubHTTPResult {
    calls += 1
    if calls == 1 {
      do { try await Task.sleep(for: .seconds(60)) } catch {
        return .init(outcome: .notDispatched, failure: .cancelled)
      }
    }
    return .init(body: Data([1]), statusCode: 200)
  }
}

private struct AvatarRepository: GitCommandRunning {
  var remotes: [String: String] = [:]
  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    let output =
      request.arguments == ["remote"]
      ? "origin"
      : (request.arguments.starts(with: ["remote", "get-url"])
        ? (remotes[request.repoRoot] ?? "https://github.com/o/r.git") : "")
    return .init(stdout: Data(output.utf8), stderr: Data(), exitCode: 0, commandSummary: "git")
  }
}

private actor AuthorFallbackExecutor: GitHubHTTPExecuting {
  var commitQueries = 0
  var imageDownloads = 0
  private var failingCommitQueries: Int
  init(failingCommitQueries: Int = 0) { self.failingCommitQueries = failingCommitQueries }
  func execute(_ request: GitHubHTTPRequest) async -> GitHubHTTPResult {
    if request.avatarURL != nil {
      imageDownloads += 1
      return .init(body: Data([1, 2, 3]), statusCode: 200)
    }
    let input = (try? JSONSerialization.jsonObject(with: request.body ?? Data())) as? [String: Any]
    let query = input?["query"] as? String ?? ""
    let variables = input?["variables"] as? [String: Any] ?? [:]
    let name = "\(variables["owner"] as? String ?? "o")/\(variables["name"] as? String ?? "r")"
    var repository: [String: Any] = [:]
    if query.contains("nameWithOwner") {
      repository = [
        "nameWithOwner": name, "url": "https://\(request.host)/\(name)",
        "defaultBranchRef": ["name": "main"], "mergeCommitAllowed": true,
        "squashMergeAllowed": true, "rebaseMergeAllowed": false,
      ]
    } else {
      commitQueries += 1
      if failingCommitQueries > 0 {
        failingCommitQueries -= 1
        return .init(outcome: .notDispatched, failure: .transport)
      }
      for (key, value) in variables where key.hasPrefix("oid") {
        repository["c" + key.dropFirst(3)] =
          (value as? String) == String(repeating: "a", count: 40)
          ? ["author": ["avatarUrl": "https://avatars.githubusercontent.com/u/1"]] : NSNull()
      }
    }
    let body = try! JSONSerialization.data(withJSONObject: [
      "data": ["viewer": ["login": "tester"], "repository": repository]
    ])
    return .init(body: body, statusCode: 200)
  }
}
