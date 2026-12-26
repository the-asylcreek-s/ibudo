import Foundation
import IbudoCore

struct GitHubNativePullRequestCheckout: Sendable {
  let runner: any GitCommandRunning
  let environmentResolver: any RepositoryEnvironmentResolving
  let credentialResolver: any GitHubCredentialResolving
  let timeout: TimeInterval

  /// Throws only when another worktree has the branch checked out.
  func checkout(_ context: GitHubCheckoutLiveContext) async throws -> GitCommandResult {
    let repository = context.localRepositoryID
    let presentation = context.presentation
    let id = presentation.pullRequestID
    do {
      guard let scope = GitHubEnvironmentScope.current else { return refusal(didStart: false) }
      let repositories = Set([id.repositoryID, presentation.headRepositoryID].compactMap { $0 })
      let runner: any GitCommandRunning
      if repository.endpoint == .local, scope.remoteBackend == nil {
        let environment = try await scope.environment(using: environmentResolver)
        runner = GitHubCheckoutEnvironmentGitRunner(
          base: self.runner, environment: environment,
          repositories: repositories, credentialResolver: credentialResolver)
      } else {
        runner = GitHubRemoteCheckoutGitRunner(base: self.runner, repositories: Array(repositories))
      }
      let remotes = try await GitHubCreateRemoteResolver(runner: runner, timeout: timeout)
        .repositories(
          localRepositoryID: repository, host: id.repositoryID.host,
          headFullRef: "refs/heads/\(presentation.headRefName)")
      let matching = remotes.filter { $0.value == id.repositoryID }.map(\.key).sorted()
      let baseRemote = matching.contains("origin") ? "origin" : matching.first
      let source = await fetchSource(
        id.repositoryID, remote: baseRemote, localRepository: repository, runner: runner)
      let fetch = await run(
        ["fetch", "--no-tags", "--", source, "refs/pull/\(id.number)/head"], repository,
        runner: runner)
      guard fetch.succeeded else { return fetch }
      let fetched = await run(["rev-parse", "--verify", "FETCH_HEAD"], repository, runner: runner)
      guard fetched.succeeded else { return fetched }
      guard value(fetched) == presentation.headObjectID.rawValue else {
        return refusal()
      }
      let branch = presentation.headRefName
      let existing = await run(
        ["rev-parse", "--verify", "--quiet", "refs/heads/\(branch)"], repository, runner: runner)
      guard existing.didStart, !existing.cancelled, !existing.timedOut,
        !existing.stdoutTruncated, existing.exitCode == 0 || existing.exitCode == 1
      else { return existing }
      if existing.exitCode == 0 {
        guard value(existing) == presentation.headObjectID.rawValue else {
          try await refuseBranchInOtherWorktree(branch, repository, runner: runner)
          return refusal()
        }
        let checkout = await run(["checkout", branch, "--"], repository, runner: runner)
        if !checkout.succeeded {
          try await refuseBranchInOtherWorktree(
            branch, repository, runner: runner, gitError: checkout.stderr)
        }
        return checkout
      }
      guard let headRepository = presentation.headRepositoryID else {
        return await run(
          ["checkout", "-b", branch, presentation.headObjectID.rawValue, "--"], repository,
          runner: runner)
      }
      guard
        let remote = await headRemote(
          headRepository, remotes: remotes, baseRemote: matching.first,
          localRepository: repository, runner: runner)
      else { return refusal() }
      let trackingRef = "refs/remotes/\(remote)/\(branch)"
      let headSource = await fetchSource(
        headRepository, remote: remote, localRepository: repository, runner: runner)
      let trackFetch = await run(
        ["fetch", "--no-tags", "--", headSource, "refs/heads/\(branch):\(trackingRef)"], repository,
        runner: runner)
      guard trackFetch.succeeded else { return trackFetch }
      let tracked = await run(["rev-parse", "--verify", trackingRef], repository, runner: runner)
      guard tracked.succeeded, value(tracked) == presentation.headObjectID.rawValue else {
        return refusal()
      }
      return await run(
        ["checkout", "--track", "-b", branch, trackingRef, "--"], repository, runner: runner)
    } catch let error as GitContractError
      where error.diagnosticCode == "github_checkout_other_worktree"
    {
      throw error
    } catch { return refusal(didStart: false) }
  }

  /// The remote, or the repository's own URL when no remote names it. Fetches over HTTPS follow no
  /// redirect, so a remote with an HTTPS URL from before a rename is not usable either.
  private func fetchSource(
    _ id: GitHubRepositoryID, remote: String?, localRepository: GitRepositoryID,
    runner: any GitCommandRunning
  ) async -> String {
    let current = "https://\(id.host)/\(id.nameWithOwner).git"
    guard let remote else { return current }
    guard GitHubRepositoryNames.hasFormerName(id) else { return remote }
    let read = await run(["remote", "get-url", "--", remote], localRepository, runner: runner)
    guard read.succeeded, let url = value(read), url.hasPrefix("https://"),
      let named = try? GitHubPublishedHeadResolver.repositoryID(url), named != id
    else { return remote }
    return current
  }

  /// Names the worktree behind a refused checkout. Git decides first: a bare repository is listed
  /// as a worktree but blocks nothing. `gitError` must name the folder, whatever git's language.
  private func refuseBranchInOtherWorktree(
    _ branch: String, _ repository: GitRepositoryID, runner: any GitCommandRunning,
    gitError: Data? = nil
  ) async throws {
    let read = await run(
      ["for-each-ref", "--format=%(HEAD)|%(worktreepath)", "refs/heads/\(branch)"], repository,
      runner: runner)
    guard read.succeeded, let line = value(read), line.hasPrefix("|"), line.count > 1
    else { return }
    let path = String(line.dropFirst())
    if let gitError, !String(decoding: gitError, as: UTF8.self).contains(path) { return }
    let name = GitRepositoryPath.distinctName(path, among: [repository.root])
    throw GitContractError(
      code: .commandFailed, repoRoot: repository.root, operationFamily: .branch,
      diagnosticCode: "github_checkout_other_worktree", retrySuitability: .notRetryable,
      message: "\(branch) is checked out in another worktree: \(name).")
  }

  private func headRemote(
    _ head: GitHubRepositoryID, remotes: [String: GitHubRepositoryID],
    baseRemote: String?, localRepository: GitRepositoryID, runner: any GitCommandRunning
  ) async -> String? {
    let matches = remotes.filter { $0.value == head }.map(\.key).sorted()
    if matches.contains("origin") { return "origin" }
    if let match = matches.first { return match }
    let name = String(head.nameWithOwner.split(separator: "/")[0])
    let names = await run(["remote"], localRepository, runner: runner)
    guard names.succeeded, let existing = value(names),
      !existing.split(whereSeparator: \Character.isNewline).contains(Substring(name))
    else { return nil }
    var url = "https://\(head.host)/\(head.nameWithOwner).git"
    if let baseRemote {
      let baseURL = await run(
        ["remote", "get-url", "--", baseRemote], localRepository, runner: runner)
      guard baseURL.succeeded, let value = value(baseURL) else { return nil }
      if value.hasPrefix("ssh://"), var components = URLComponents(string: value) {
        components.path = "/\(head.nameWithOwner).git"
        guard let target = components.url?.absoluteString else { return nil }
        url = target
      } else if !value.contains("://"), !value.hasPrefix("/"),
        let colon = value.firstIndex(of: ":")
      {
        // Keep the user's SSH alias/account and port configuration for the fork.
        url = "\(value[..<colon]):\(head.nameWithOwner).git"
      }
    }
    let added = await run(["remote", "add", "--", name, url], localRepository, runner: runner)
    return added.succeeded ? name : nil
  }

  private func run(
    _ arguments: [String], _ repository: GitRepositoryID, runner: any GitCommandRunning
  ) async -> GitCommandResult {
    await runner.run(
      GitCommandRequest(
        repoRoot: repository.root, repositoryID: repository,
        arguments: arguments, standardInput: .closed, timeout: timeout,
        requestID: GitRequestID(UUID().uuidString), stdoutLimit: 16_384, stderrLimit: 4_096))
  }

  private func value(_ result: GitCommandResult) -> String? {
    guard !result.stdoutTruncated else { return nil }
    return String(data: result.stdout, encoding: .utf8)?.trimmingCharacters(
      in: .whitespacesAndNewlines)
  }

  private func refusal(didStart: Bool = true) -> GitCommandResult {
    .init(
      stdout: Data(), stderr: Data(), exitCode: 1, commandSummary: "git checkout",
      didStart: didStart)
  }
}

private struct GitHubRemoteCheckoutGitRunner: GitCommandRunning {
  let base: any GitCommandRunning
  let repositories: [GitHubRepositoryID]
  var boundRepositoryID: GitRepositoryID? { base.boundRepositoryID }
  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    await GitHubEnvironmentScope.$allowedFetchRepositories.withValue(repositories) {
      await base.run(request)
    }
  }
}
