import Foundation
import IbudoCore
import Testing

@Suite("GitBranchScopeSwiftPMTests")
struct GitBranchScopeSwiftPMTests {
  @Test
  func branchSourceRoundTripsAndOldSessionsStillDecode() throws {
    for source in [
      CapturedDiffSource.branch(GitBranchScopeRefs()),
      .branch(GitBranchScopeRefs(base: "refs/heads/feature", against: "refs/remotes/origin/main")),
    ] {
      let data = try JSONEncoder().encode(source)
      #expect(try JSONDecoder().decode(CapturedDiffSource.self, from: data) == source)
    }
    #expect(try decode(#"{"kind":"branch"}"#) == .branch(GitBranchScopeRefs()))
    #expect(try decode(#"{"kind":"branch","against":"refs/heads/main"}"#)
      == .branch(GitBranchScopeRefs(against: "refs/heads/main")))
    #expect(try decode(#"{"kind":"uncommitted"}"#) == .uncommitted)
    #expect(try decode(#"{"kind":"working_tree","mode":"staged"}"#) == .uncommitted)
  }

  @Test
  func branchIsReadOnlyAndRefreshable() {
    let source = CapturedDiffSource.branch(GitBranchScopeRefs())
    #expect(source.scopeCapabilities == GitDiffScopeCapabilities(mutatesWorkingTree: false, canRefresh: true))
    #expect(GitDiffScope.buttonTitle(for: source, uncommittedCount: 4) == "Branch")
    #expect(GitDiffScope.buttonTitle(for: source, uncommittedCount: 4, capturedFileCount: 7) == "Branch (7)")
    #expect(!source.hasSameStableIdentity(as: .branch(GitBranchScopeRefs(against: "refs/heads/main"))))
  }

  @Test
  func barLabelsNameTheCheckoutAndTheResolvedDefaultBranch() {
    let defaults = GitBranchScopeRefs()
    #expect(defaults.baseTitle(currentBranch: "refs/heads/feature") == "feature")
    #expect(defaults.baseTitle(currentBranch: nil) == "HEAD")
    #expect(defaults.againstTitle(resolvedAutomatic: nil) == "Default branch")
    #expect(defaults.againstTitle(resolvedAutomatic: "origin/main") == "origin/main")
    let picked = GitBranchScopeRefs(base: "refs/heads/x", against: "refs/remotes/origin/main")
    #expect(picked.baseTitle(currentBranch: "refs/heads/feature") == "x")
    #expect(picked.againstTitle(resolvedAutomatic: "origin/dev") == "origin/main")
  }

  @Test
  func refListPairsPrimaryRemoteBranchesWithLocalOnes() throws {
    let list = GitBranchScopeRefList(entries: [
      try local("main"), try local("feature"), try local("local-only"),
      try remote("origin", "main"), try remote("origin", "remote-only"),
      try remote("upstream", "main"),
    ])
    #expect(list.rows.map(\.name) == ["feature", "local-only", "main", "remote-only", "upstream/main"])
    let main = try #require(list.rows.first { $0.name == "main" })
    #expect(main.hasBoth && main.localRef == "refs/heads/main" && main.remoteRef == "refs/remotes/origin/main")
    let remoteOnly = try #require(list.rows.first { $0.name == "remote-only" })
    #expect(remoteOnly.isRemoteOnly)
    #expect(list.rows.first { $0.name == "upstream/main" }?.remoteRef == "refs/remotes/upstream/main")
    #expect(list.filtered(by: " MAI ").map(\.name) == ["main", "upstream/main"])
  }

  @Test
  func withoutOriginTheFirstRemoteIsPrimary() throws {
    let list = GitBranchScopeRefList(entries: [try local("main"), try remote("fork", "main")])
    #expect(list.rows.map(\.name) == ["main"])
    #expect(list.rows.first?.hasBoth == true)
  }

  private func decode(_ json: String) throws -> CapturedDiffSource {
    try JSONDecoder().decode(CapturedDiffSource.self, from: Data(json.utf8))
  }

  private let objectID = String(repeating: "a", count: 40)

  private func local(_ name: String) throws -> GitBranchEntry {
    GitBranchEntry(fullRefName: "refs/heads/\(name)", displayName: name, kind: .local, objectID: try GitObjectID(objectID))
  }

  private func remote(_ remote: String, _ name: String) throws -> GitBranchEntry {
    GitBranchEntry(
      fullRefName: "refs/remotes/\(remote)/\(name)", displayName: "\(remote)/\(name)", kind: .remoteTracking,
      objectID: try GitObjectID(objectID), remoteName: remote)
  }
}
