import Foundation
import IbudoCore

/// Best-effort decoration, deliberately independent of repository refresh and mutation state.
public actor GitAuthorAvatarService {
  private struct CommitKey: Hashable {
    let repository: GitHubRepositoryID
    let oid: String
  }
  private struct AuthorKey: Hashable {
    let host: String
    let email: String
  }
  private struct Entry<Value: Sendable>: Sendable {
    let value: Value
    let expires: Date
    init(_ value: Value, lifetime: TimeInterval = 300) {
      self.value = value
      expires = Date().addingTimeInterval(lifetime)
    }
  }
  private let executor: any GitHubHTTPExecuting
  private let service: GitHubService
  private var repositories: [GitRepositoryID: Entry<GitHubRepositoryID>] = [:]
  private var commits: [CommitKey: Entry<URL?>] = [:]
  private var authors: [AuthorKey: Entry<URL>] = [:]
  private var imageData: [URL: Entry<Data>] = [:]

  public init(
    executor: any GitHubHTTPExecuting = GitHubRoutingHTTPExecutor(),
    gitRunner: any GitCommandRunning = GitHubRoutingGitRunner()
  ) {
    self.executor = executor
    service = GitHubService(executor: executor, gitRunner: gitRunner)
  }

  public func images(
    repository: GitRepositoryID, sources: [GitAuthorAvatarSource],
    backend: GitHubRemoteBackend? = nil
  ) async -> [GitAuthorAvatarSource: Data] {
    guard !Task.isCancelled else { return [:] }
    pruneCaches()
    // Each caller owns its cancellation and the transport used for cache misses.
    let result = await GitHubEnvironmentScope.withRepository(
      repository, backend: backend, fresh: true
    ) {
      await self.loadImages(repository: repository, sources: sources)
    }
    pruneCaches()
    return result
  }

  private func loadImages(
    repository: GitRepositoryID, sources: [GitAuthorAvatarSource]
  ) async -> [GitAuthorAvatarSource: Data] {
    var urls: [GitAuthorAvatarSource: URL] = [:]
    var hosts: [URL: String] = [:]
    let commitSources = sources.filter {
      if case .commit(let oid, _) = $0 { return (try? GitObjectID(oid)) != nil }
      return false
    }
    if !commitSources.isEmpty, let hosted = await hostedRepository(repository) {
      urls = await commitURLs(repository: hosted, sources: commitSources)
      for url in urls.values { hosts[url] = hosted.host }
    }
    for source in sources {
      if case .image(let host, let url) = source, GitHubAvatarURL.isAllowed(url, host: host) {
        urls[source] = url
        hosts[url] = host
      }
    }
    // PRs and commits share the same downloaded bytes, including across repositories/endpoints.
    let forwarded = GitHubEnvironmentScope.current?.remoteBackend?.forwardedGitHub
    let missing = hosts.filter { imageData[$0.key] == nil }.map { ($0.key, $0.value) }
    for start in stride(from: 0, to: missing.count, by: 4) {
      guard !Task.isCancelled else { return [:] }
      let loaded = await withTaskGroup(of: (URL, Data?).self) { group in
        for (url, host) in missing[start..<min(start + 4, missing.count)] {
          group.addTask { [executor] in
            if let forwarded {
              struct AvatarPayload: Decodable, Sendable { let body: Data }
              let body = try? await forwarded.read(
                .avatar(url: url.absoluteString), returning: AvatarPayload.self
              ).data.body
              return (url, body)
            }
            let response = await executor.execute(
              GitHubHTTPRequest(
                host: host, path: "avatar", timeout: 10, responseLimit: 524_288, avatarURL: url))
            return (url, response.succeeded ? response.body : nil)
          }
        }
        var result: [URL: Data] = [:]
        for await (url, data) in group { result[url] = data }
        return result
      }
      guard !Task.isCancelled else { return [:] }
      for (url, data) in loaded { imageData[url] = Entry(data) }
    }
    guard !Task.isCancelled else { return [:] }
    return urls.reduce(into: [:]) { result, entry in
      result[entry.key] = imageData[entry.value]?.value
    }
  }

  private func hostedRepository(_ repository: GitRepositoryID) async -> GitHubRepositoryID? {
    if let cached = repositories[repository] { return cached.value }
    guard let resolved = try? await service.resolveRepository(at: repository.root),
      !Task.isCancelled
    else { return nil }
    // This binding is endpoint-specific and short-lived so remote changes are rediscovered.
    repositories[repository] = Entry(resolved.id, lifetime: 30)
    return resolved.id
  }

  private func commitURLs(
    repository: GitHubRepositoryID, sources: [GitAuthorAvatarSource]
  ) async -> [GitAuthorAvatarSource: URL] {
    var missing: [String] = []
    for source in sources {
      guard case .commit(let oid, let email) = source else { continue }
      let knownAuthor = email.flatMap { authors[AuthorKey(host: repository.host, email: $0)] }
      if commits[CommitKey(repository: repository, oid: oid)] == nil,
        knownAuthor == nil, !missing.contains(oid)
      {
        missing.append(oid)
      }
    }
    for start in stride(from: 0, to: missing.count, by: 64) {
      guard !Task.isCancelled else { return [:] }
      let batch = Array(missing[start..<min(start + 64, missing.count)])
      guard
        let resolved = try? await service.commitAvatarURLs(repository: repository, commits: batch),
        !Task.isCancelled
      else { continue }
      for oid in batch {
        let url = resolved[oid]
        commits[CommitKey(repository: repository, oid: oid)] = Entry(
          url, lifetime: url == nil ? 30 : 300)
      }
    }
    var result: [GitAuthorAvatarSource: URL] = [:]
    for source in sources {
      guard case .commit(let oid, let email) = source,
        let url = commits[CommitKey(repository: repository, oid: oid)]?.value
      else { continue }
      result[source] = url
      if let email, !email.isEmpty {
        authors[AuthorKey(host: repository.host, email: email)] = Entry(url)
      }
    }
    for source in sources where result[source] == nil {
      if case .commit(_, let email?) = source {
        result[source] = authors[AuthorKey(host: repository.host, email: email)]?.value
      }
    }
    return result
  }

  private func pruneCaches() {
    repositories = Self.pruned(repositories)
    commits = Self.pruned(commits)
    authors = Self.pruned(authors)
    imageData = Self.pruned(imageData)
  }

  private static func pruned<Key, Value>(_ cache: [Key: Entry<Value>]) -> [Key: Entry<Value>] {
    let now = Date()
    let entries = cache.filter { $0.value.expires > now }
      .sorted { $0.value.expires > $1.value.expires }.prefix(256)
    return Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0.value) })
  }
}

extension GitHubService {
  public func commitAvatarURLs(repository: GitHubRepositoryID, commits: [String]) async throws
    -> [String: URL]
  {
    let commits = Array(commits.prefix(64))
    guard !commits.isEmpty else { return [:] }
    let body: Data
    if let forwarded = forwardedOwner {
      for commit in commits { _ = try GitObjectID(commit) }
      let result: ServerGitHubReadResult<ServerGitHubJSON>
      do {
        result = try await forwarded.read(.commitAvatars(commits: commits))
      } catch {
        return [:]
      }
      guard try result.repository.validatedID() == repository else {
        throw GitHubServiceError.repositoryUnresolved
      }
      body = try result.data.graphQLBody()
    } else {
      var variables: [String: Any] = [:]
      var definitions = ""
      var selection = ""
      for (index, commit) in commits.enumerated() {
        _ = try GitObjectID(commit)
        definitions += ",$oid\(index):GitObjectID!"
        variables["oid\(index)"] = commit
        selection += "c\(index):object(oid:$oid\(index)){... on Commit{author{avatarUrl(size:64)}}} "
      }
      let input = try graphQLInput(
        repository: repository, selection: selection, definitions: definitions, variables: variables)
      let response = await executor.execute(
        GitHubHTTPRequest(
          host: repository.host, path: "graphql", method: .post, body: input, timeout: 10))
      body = try response.requireBody(host: repository.host)
    }
    // Unpublished commits can be null or produce partial GraphQL errors. Other rows remain useful.
    guard let root = try JSONSerialization.jsonObject(with: body) as? [String: Any],
      let data = root["data"] as? [String: Any], let values = data["repository"] as? [String: Any]
    else { return [:] }
    var urls: [String: URL] = [:]
    for (index, commit) in commits.enumerated() {
      if let value = values["c\(index)"] as? [String: Any],
        let author = value["author"] as? [String: Any],
        let raw = author["avatarUrl"] as? String, let url = URL(string: raw),
        GitHubAvatarURL.isAllowed(url, host: repository.host)
      {
        urls[commit] = url
      }
    }
    return urls
  }
}
