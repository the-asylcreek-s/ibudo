import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitHubCreateBranchSelectionPolicySwiftPMTests")
struct GitHubCreateBranchSelectionPolicySwiftPMTests {
  @Test func buildsGitBackedHeadAndBaseChoices() throws {
    let baseRepository = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "acme/widgets")
    let forkRepository = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "alice/widgets")
    let branches = [
      branch("refs/heads/topic", kind: .local, current: true, oid: "a"),
      branch("refs/heads/unpublished", kind: .local, oid: "b"),
      branch("refs/remotes/origin/main", kind: .remoteTracking, remote: "origin", oid: "c"),
      branch("refs/remotes/origin/release", kind: .remoteTracking, remote: "origin", oid: "d"),
      branch("refs/remotes/fork/topic", kind: .remoteTracking, remote: "fork", oid: "a"),
    ]

    let choices = GitHubCreateBranchSelectionPolicy.choices(
      branches: branches,
      remoteRepositories: ["origin": baseRepository, "fork": forkRepository],
      baseRepositoryID: baseRepository,
      defaultBaseRefName: "main",
      currentLocalFullRef: "refs/heads/topic")

    #expect(
      choices.heads.map(\.fullRefName) == [
        "refs/heads/topic",
        "refs/heads/unpublished",
        "refs/remotes/fork/topic",
        "refs/remotes/origin/main",
        "refs/remotes/origin/release",
      ])
    #expect(
      choices.bases.map(\.fullRefName) == [
        "refs/remotes/origin/main",
        "refs/remotes/origin/release",
      ])
    #expect(choices.selectedHeadFullRef == "refs/heads/topic")
    #expect(choices.selectedBaseFullRef == "refs/remotes/origin/main")
  }

  @Test func excludesOtherHostsAndUnmappedRemoteBranches() throws {
    let baseRepository = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "acme/widgets")
    let enterpriseRepository = try GitHubRepositoryID(
      host: "github.example.com", nameWithOwner: "acme/widgets")
    let branches = [
      branch("refs/heads/topic", kind: .local, current: true, oid: "a"),
      branch(
        "refs/remotes/enterprise/topic", kind: .remoteTracking, remote: "enterprise", oid: "b"),
      branch("refs/remotes/unknown/topic", kind: .remoteTracking, remote: "unknown", oid: "c"),
    ]

    let choices = GitHubCreateBranchSelectionPolicy.choices(
      branches: branches,
      remoteRepositories: ["enterprise": enterpriseRepository],
      baseRepositoryID: baseRepository,
      defaultBaseRefName: "main",
      currentLocalFullRef: "refs/heads/topic")

    #expect(choices.heads.map(\.fullRefName) == ["refs/heads/topic"])
    #expect(choices.bases.isEmpty)
    #expect(choices.selectedBaseFullRef == nil)
  }

  @Test func comparisonRejectsAHeadWithNoCommitsAhead() async throws {
    let base = branch(
      "refs/remotes/origin/main", kind: .remoteTracking, remote: "origin", oid: "a")
    let head = branch("refs/heads/topic", kind: .local, oid: "b")
    let runner = CreateBranchComparisonGitRunner([
      .success(String(repeating: "a", count: 40)),
      .success(String(repeating: "b", count: 40)),
      .success("0\t0"),
    ])
    let service = GitHubCreateBranchComparisonService(runner: runner)

    let result = await service.compare(
      repositoryID: GitRepositoryID(root: "/repo"),
      base: choice(base), head: choice(head))

    #expect(result == .noCommitsAhead)
    #expect(
      await runner.arguments == [
        ["rev-parse", "--verify", "refs/remotes/origin/main^{commit}"],
        ["rev-parse", "--verify", "refs/heads/topic^{commit}"],
        ["rev-list", "--left-right", "--count", "refs/remotes/origin/main...refs/heads/topic"],
      ])
  }

  @Test func comparisonReturnsAheadBehindAndRejectsChangedRefs() async throws {
    let base = choice(
      branch(
        "refs/remotes/origin/main", kind: .remoteTracking, remote: "origin", oid: "a"))
    let head = choice(
      branch("refs/remotes/fork/topic", kind: .remoteTracking, remote: "fork", oid: "b"))
    let valid = GitHubCreateBranchComparisonService(
      runner: CreateBranchComparisonGitRunner([
        .success(String(repeating: "a", count: 40)),
        .success(String(repeating: "b", count: 40)),
        .success("3 2"),
      ]))
    #expect(
      await valid.compare(
        repositoryID: GitRepositoryID(root: "/repo"), base: base, head: head)
        == .valid(ahead: 2, behind: 3))

    let changed = GitHubCreateBranchComparisonService(
      runner: CreateBranchComparisonGitRunner([
        .success(String(repeating: "c", count: 40))
      ]))
    #expect(
      await changed.compare(
        repositoryID: GitRepositoryID(root: "/repo"), base: base, head: head)
        == .staleSelection)
  }

  @Test func resolvesConfiguredGitRemotesToGitHubRepositoriesWithoutFetching() async throws {
    let runner = CreateBranchComparisonGitRunner([
      .success("fork\norigin\nprivate"),
      .success("git@github.com:alice/widgets.git"),
      .success("https://github.com/acme/widgets.git"),
      .success("/srv/widgets.git"),
    ])

    let repositories = try await GitHubCreateRemoteResolver(runner: runner).repositories(
      localRepositoryID: GitRepositoryID(root: "/repo"), host: "github.com")

    #expect(repositories["fork"]?.nameWithOwner == "alice/widgets")
    #expect(repositories["origin"]?.nameWithOwner == "acme/widgets")
    #expect(repositories["private"] == nil)
    #expect(
      await runner.arguments == [
        ["remote"],
        ["remote", "get-url", "--", "fork"],
        ["remote", "get-url", "--", "origin"],
        ["remote", "get-url", "--", "private"],
      ])
  }

  @Test func suggestedDescriptionRequiresExactlyOneComparisonCommit() async throws {
    let repository = GitRepositoryID(root: "/repo")
    let base = choice(
      branch("refs/remotes/origin/main", kind: .remoteTracking, remote: "origin", oid: "a"))
    let head = choice(branch("refs/heads/topic", kind: .local, oid: "b"))
    let one = SuggestedDescriptionGitRunner([
      .success(Data("Feature title\0Detailed body\0".utf8))
    ])

    let suggestion = await GitHubCreateBranchComparisonService(runner: one)
      .suggestedDescription(repositoryID: repository, base: base, head: head)

    #expect(suggestion?.title == "Feature title")
    #expect(suggestion?.body == "Detailed body")
    #expect(
      await one.arguments == [
        [
          "log", "-z", "--max-count=2", "--format=%s%x00%b",
          "\(base.objectID.rawValue)..\(head.objectID.rawValue)",
        ]
      ])

    for output in [Data(), Data("First\0\0Second\0Body\0".utf8)] {
      let runner = SuggestedDescriptionGitRunner([.success(output)])
      #expect(
        await GitHubCreateBranchComparisonService(runner: runner)
          .suggestedDescription(repositoryID: repository, base: base, head: head) == nil)
    }
  }

  @Test func suggestedDescriptionFailsClosedForInvalidOrTruncatedOutput() async throws {
    let repository = GitRepositoryID(root: "/repo")
    let base = choice(
      branch("refs/remotes/origin/main", kind: .remoteTracking, remote: "origin", oid: "a"))
    let head = choice(branch("refs/heads/topic", kind: .local, oid: "b"))
    for response in [
      SuggestedDescriptionGitRunner.Response.failure,
      .truncated,
      .success(Data("missing terminator".utf8)),
    ] {
      let runner = SuggestedDescriptionGitRunner([response])
      #expect(
        await GitHubCreateBranchComparisonService(runner: runner)
          .suggestedDescription(repositoryID: repository, base: base, head: head) == nil)
    }
  }

  private func branch(
    _ fullRefName: String, kind: GitBranchKind, remote: String? = nil,
    current: Bool = false, oid: Character
  ) -> GitBranchEntry {
    GitBranchEntry(
      fullRefName: fullRefName,
      displayName: kind == .local
        ? String(fullRefName.dropFirst("refs/heads/".count))
        : String(fullRefName.dropFirst("refs/remotes/".count)),
      kind: kind,
      objectID: try! GitObjectID(String(repeating: String(oid), count: 40)),
      remoteName: remote,
      isCurrent: current)
  }

  private func choice(_ branch: GitBranchEntry) -> GitHubCreateBranchChoice {
    let repositoryID = try? GitHubRepositoryID(
      host: "github.com",
      nameWithOwner: branch.remoteName == "fork" ? "alice/widgets" : "acme/widgets")
    return GitHubCreateBranchChoice(
      fullRefName: branch.fullRefName, refName: branch.localName,
      displayName: branch.remoteQualifiedDisplayName, kind: branch.kind,
      objectID: branch.objectID, remoteName: branch.remoteName,
      repositoryID: branch.kind == .remoteTracking ? repositoryID : nil,
      upstreamFullRefName: branch.upstreamFullRefName)
  }
}

private actor SuggestedDescriptionGitRunner: GitCommandRunning {
  enum Response {
    case success(Data)
    case failure
    case truncated
  }

  private var responses: [Response]
  private(set) var arguments: [[String]] = []

  init(_ responses: [Response]) { self.responses = responses }

  func run(_ request: GitCommandRequest) -> GitCommandResult {
    arguments.append(request.arguments)
    switch responses.removeFirst() {
    case .success(let output):
      return GitCommandResult(
        stdout: output, stderr: Data(), exitCode: 0, commandSummary: "git")
    case .failure:
      return GitCommandResult(
        stdout: Data(), stderr: Data(), exitCode: 1, commandSummary: "git")
    case .truncated:
      return GitCommandResult(
        stdout: Data("Title\0Body\0".utf8), stderr: Data(), exitCode: 0,
        commandSummary: "git", stdoutTruncated: true)
    }
  }
}

private actor CreateBranchComparisonGitRunner: GitCommandRunning {
  enum Response {
    case success(String)
  }

  private var responses: [Response]
  private(set) var arguments: [[String]] = []

  init(_ responses: [Response]) {
    self.responses = responses
  }

  func run(_ request: GitCommandRequest) -> GitCommandResult {
    arguments.append(request.arguments)
    let response = responses.removeFirst()
    switch response {
    case .success(let output):
      return GitCommandResult(
        stdout: Data("\(output)\n".utf8), stderr: Data(), exitCode: 0,
        commandSummary: "git")
    }
  }
}
