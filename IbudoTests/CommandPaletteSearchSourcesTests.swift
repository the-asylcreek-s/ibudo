import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class CommandPaletteSearchSourcesTests: XCTestCase {
  private func identity(owner: String?, root: String = "/repo") -> CommandPaletteSourceIdentity {
    CommandPaletteSourceIdentity(
      owner: owner, repository: GitRepositoryID(root: root), fileRootPath: root, filePane: "pane")
  }

  private func cacheKey(owner: String?, revision: Int = 1) -> CommandPaletteRowCacheKey {
    CommandPaletteRowCacheKey(
      owner: owner, session: 1, revision: revision, context: ActionContextSnapshot(),
      scopeID: nil, composerDraft: nil, remoteServersRevision: 0)
  }

  private func branchSnapshot() throws -> (GitBranchSearchSnapshot, CommandPaletteGitBranchInput) {
    let entry = GitBranchEntry(
      fullRefName: "refs/heads/topic", displayName: "topic", kind: .local,
      objectID: try GitObjectID(String(repeating: "a", count: 40)))
    let status = GitBranchSnapshot(currentName: "main")
    let repositoryID = GitRepositoryID(root: "/repo")
    let snapshot = try GitBranchSearchSnapshot(
      repositoryID: repositoryID, branches: [entry], status: status)
    let input = CommandPaletteGitBranchInput(
      repositoryID: repositoryID, branches: [entry], status: status, acceptedAt: nil)
    return (snapshot, input)
  }

  func testTwoOwnersWithTheSameRepositoryAndRootKeepSeparateRetainedRows() throws {
    let sources = CommandPaletteSearchSources()
    let (snapshot, input) = try branchSnapshot()
    let row = RootSearchRowFixture.action(actionID: "test.retained")
    let local = identity(owner: nil)
    let server = identity(owner: "server-a")

    _ = sources.begin(identity: local)
    sources.setBranches(snapshot, input: input)
    sources.files = [row]
    sources.publishedSlowRows = [row]
    XCTAssertEqual(sources.retainedCandidates(identity: local), [row])
    XCTAssertTrue(sources.retainedCandidates(identity: server).isEmpty)
    // The sync search runs before the owner's first async search resets the sources.
    XCTAssertFalse(sources.branchCandidates(for: input, owner: nil).isEmpty)
    XCTAssertTrue(sources.branchCandidates(for: input, owner: "server-a").isEmpty)

    _ = sources.begin(identity: server)
    XCTAssertNil(sources.branches)
    XCTAssertTrue(sources.files.isEmpty)
    XCTAssertTrue(sources.publishedSlowRows.isEmpty)
  }

  func testTwoOwnersDoNotShareCachedRows() {
    let sources = CommandPaletteSearchSources()
    var builds = 0
    let build = { () -> [RootSearchRow] in
      builds += 1
      return []
    }
    _ = sources.nonFileRows(key: cacheKey(owner: nil), build: build)
    _ = sources.nonFileRows(key: cacheKey(owner: nil), build: build)
    XCTAssertEqual(builds, 1)
    _ = sources.nonFileRows(key: cacheKey(owner: "server-a"), build: build)
    XCTAssertEqual(builds, 2)
    _ = sources.githubRows(key: cacheKey(owner: nil), build: build)
    _ = sources.githubRows(key: cacheKey(owner: "server-a"), build: build)
    XCTAssertEqual(builds, 4)
  }

  func testStagingAChangeKeepsBranchesAndFilesForTheSameIdentity() throws {
    let sources = CommandPaletteSearchSources()
    let (snapshot, input) = try branchSnapshot()
    let row = RootSearchRowFixture.action(actionID: "test.retained")
    let same = identity(owner: nil)

    _ = sources.begin(identity: same)
    sources.setBranches(snapshot, input: input)
    sources.files = [row]
    sources.publishedSlowRows = [row]

    // Staging flips `hasStagedChanges` on the captured context; the location is unchanged.
    _ = sources.begin(identity: same)
    XCTAssertNotNil(sources.branches)
    XCTAssertEqual(sources.files, [row])
    XCTAssertEqual(sources.retainedCandidates(identity: same), [row])
  }
}
