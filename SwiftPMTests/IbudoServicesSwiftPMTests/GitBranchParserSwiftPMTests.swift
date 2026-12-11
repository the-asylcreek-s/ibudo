import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitBranchParserSwiftPMTests")
struct GitBranchParserSwiftPMTests {
  @Test
  func parsesLocalAndRemoteBranchesWithMachineReadableMetadata() throws {
    let output = Self.output([
      [
        "refs/heads/feature/nested", Self.objectID("a"),
        "refs/remotes/origin/feature/nested", "*", "", "/worktrees/nested",
      ],
      [
        "refs/remotes/origin/feature/nested", Self.objectID("b"),
        "", " ", "", "",
      ],
    ])

    let entries = try GitBranchParser.parseBranches(
      output,
      repoRoot: "/repo",
      configuredRemoteNames: ["origin"]
    ).get()

    #expect(entries.count == 2)
    #expect(
      entries[0]
        == GitBranchEntry(
          fullRefName: "refs/heads/feature/nested",
          displayName: "feature/nested",
          kind: .local,
          objectID: try GitObjectID(Self.objectID("a")),
          upstreamFullRefName: "refs/remotes/origin/feature/nested",
          upstreamDisplayName: "origin/feature/nested",
          upstreamTrack: .upToDate,
          isCurrent: true,
          checkedOutWorktreePath: "/worktrees/nested"
        )
    )
    #expect(entries[1].fullRefName == "refs/remotes/origin/feature/nested")
    #expect(entries[1].displayName == "origin/feature/nested")
    #expect(entries[1].kind == .remoteTracking)
    #expect(entries[1].remoteName == "origin")
    #expect(entries[1].isCurrent == false)
  }

  @Test
  func resolvesSlashContainingConfiguredRemoteIdentity() throws {
    let output = Self.output([
      [
        "refs/remotes/team/origin/feature", Self.objectID("a"),
        "", " ", "", "",
      ]
    ])

    let entries = try GitBranchParser.parseBranches(
      output,
      repoRoot: "/repo",
      configuredRemoteNames: ["team/origin"]
    ).get()

    #expect(entries[0].remoteName == "team/origin")
    #expect(entries[0].localName == "feature")
    #expect(entries[0].remoteQualifiedDisplayName == "team/origin/feature")
  }

  @Test
  func refusesAmbiguousConfiguredRemoteIdentity() {
    let output = Self.output([
      [
        "refs/remotes/team/origin/feature", Self.objectID("a"),
        "", " ", "", "",
      ]
    ])

    guard case .failure(let error) = GitBranchParser.parseBranches(
      output,
      repoRoot: "/repo",
      configuredRemoteNames: ["team", "team/origin"]
    ) else {
      Issue.record("Expected configured remote identity to be rejected")
      return
    }
    #expect(error.diagnosticCode == "git_branch_parse_failed")
  }

  @Test
  func omitsRefsWithoutAConfiguredRemoteInsteadOfInventingAuthority() throws {
    let output = Self.output([
      ["refs/heads/main", Self.objectID("a"), "", "*", "", ""],
      ["refs/remotes/upstream/main", Self.objectID("a"), "", " ", "", ""],
      ["refs/remotes/team/origin/feature", Self.objectID("a"), "", " ", "", ""],
    ])
    for remotes in [["origin"], []] {
      let entries = try GitBranchParser.parseBranches(
        output, repoRoot: "/repo", configuredRemoteNames: remotes).get()
      #expect(entries.map(\.fullRefName) == ["refs/heads/main"])
    }
  }

  @Test
  func marksTheBranchTheRemoteHeadSymrefPointsAt() throws {
    // HEAD sorts before the branch it points at, so the mark cannot depend on record order.
    let output = Self.output([
      ["refs/remotes/origin/HEAD", Self.objectID("a"), "", " ", "refs/remotes/origin/main", ""],
      ["refs/remotes/origin/dev", Self.objectID("b"), "", " ", "", ""],
      ["refs/remotes/origin/main", Self.objectID("a"), "", " ", "", ""],
    ])

    let entries = try GitBranchParser.parseBranches(
      output, repoRoot: "/repo", configuredRemoteNames: ["origin"]
    ).get()

    #expect(entries.map(\.fullRefName) == ["refs/remotes/origin/dev", "refs/remotes/origin/main"])
    #expect(entries.map(\.isRemoteDefault) == [false, true])
  }

  @Test
  func preservesDuplicateRemoteLeavesAndUnusualValidNames() throws {
    let output = Self.output([
      ["refs/remotes/origin/team/release-v1.2", Self.objectID("a"), "", " ", "", ""],
      ["refs/remotes/upstream/team/release-v1.2", Self.objectID("b"), "", " ", "", ""],
      ["refs/heads/topic/@-and_unicode-ø", Self.objectID("c"), "", " ", "", ""],
    ])

    let entries = try GitBranchParser.parseBranches(
      output,
      repoRoot: "/repo",
      configuredRemoteNames: ["origin", "upstream"]
    ).get()

    #expect(
      entries.map(\.fullRefName)
        == [
          "refs/remotes/origin/team/release-v1.2",
          "refs/remotes/upstream/team/release-v1.2",
          "refs/heads/topic/@-and_unicode-ø",
        ]
    )
    #expect(entries.prefix(2).map(\.remoteName) == ["origin", "upstream"])
    #expect(entries.prefix(2).map(\.localName) == ["team/release-v1.2", "team/release-v1.2"])
  }

  @Test
  func excludesSymbolicRemoteHeadAliasesAndKeepsGoneUpstreamIdentity() throws {
    let output = Self.output([
      [
        "refs/remotes/origin/HEAD", Self.objectID("a"), "", " ",
        "refs/remotes/origin/main", "",
      ],
      [
        "refs/heads/gone-upstream", Self.objectID("b"),
        "refs/remotes/origin/deleted", " ", "", "", "gone",
      ],
    ])

    let entries = try GitBranchParser.parseBranches(
      output,
      repoRoot: "/repo",
      configuredRemoteNames: ["origin"]
    ).get()

    #expect(entries.count == 1)
    #expect(entries[0].fullRefName == "refs/heads/gone-upstream")
    #expect(entries[0].upstreamFullRefName == "refs/remotes/origin/deleted")
    #expect(entries[0].upstreamDisplayName == "origin/deleted")
    #expect(entries[0].upstreamTrack == .gone)
  }

  /// Strings are what `%(upstream:track,nobracket)` printed in a real repository (Git 2.54).
  @Test(arguments: [
    ("", GitBranchUpstreamTrack.upToDate),
    ("ahead 1", .ahead(1)),
    ("behind 12", .behind(12)),
    ("ahead 1, behind 2", .diverged(ahead: 1, behind: 2)),
    ("gone", .gone),
  ])
  func parsesUpstreamTrackOfBranchesWithAnUpstream(text: String, expected: GitBranchUpstreamTrack)
    throws
  {
    let output = Self.output([
      ["refs/heads/main", Self.objectID("a"), "refs/remotes/origin/main", "*", "", "", text]
    ])

    let entries = try GitBranchParser.parseBranches(
      output, repoRoot: "/repo", configuredRemoteNames: ["origin"]
    ).get()

    #expect(entries[0].upstreamTrack == expected)
  }

  @Test
  func branchWithoutUpstreamHasNoTrackAndUnknownWordingIsNotTrusted() throws {
    let output = Self.output([
      ["refs/heads/plain", Self.objectID("a"), "", " ", "", "", ""],
      ["refs/heads/odd", Self.objectID("b"), "refs/remotes/origin/odd", " ", "", "", "voraus 1"],
    ])

    let entries = try GitBranchParser.parseBranches(
      output, repoRoot: "/repo", configuredRemoteNames: ["origin"]
    ).get()

    #expect(entries[0].upstreamTrack == nil)
    #expect(entries[1].upstreamTrack == nil)
  }

  @Test
  func detachedBranchOutputDoesNotFabricateCurrentEntry() throws {
    let output = Self.output([
      ["refs/heads/main", Self.objectID("a"), "", " ", "", ""],
      ["refs/remotes/origin/main", Self.objectID("a"), "", " ", "", ""],
    ])

    let entries = try GitBranchParser.parseBranches(
      output,
      repoRoot: "/repo",
      configuredRemoteNames: ["origin"]
    ).get()

    #expect(entries.allSatisfy { $0.isCurrent == false })
  }

  @Test
  func preservesControlCharactersAndFakeRecordsInsideWorktreePath() throws {
    let fakeRecord = [
      "refs/heads/injected", Self.objectID("f"), "", "*", "", "/fake",
    ].joined(separator: GitParseFormat.fieldSeparator)
    let path =
      "/worktrees/control\(GitParseFormat.fieldSeparator)\(GitParseFormat.recordSeparator)\n"
      + fakeRecord + "\(GitParseFormat.recordSeparator)\nend"
    let output = Self.output([
      ["refs/heads/main", Self.objectID("a"), "", "*", "", path]
    ])

    let entries = try GitBranchParser.parseBranches(output, repoRoot: "/repo").get()

    #expect(entries.count == 1)
    #expect(entries[0].fullRefName == "refs/heads/main")
    #expect(entries[0].checkedOutWorktreePath == path)
  }

  @Test(arguments: [
    Data("refs/heads/main".utf8),
    Self.output([["refs/heads/main", "invalid", "", "*", "", ""]]),
    Self.output([["refs/tags/v1", Self.objectID("a"), "", " ", "", ""]]),
    Self.output([["refs/heads/main", Self.objectID("a"), "", "?", "", ""]]),
    Self.output([["refs/heads/main", Self.objectID("a"), "", "*", "", ""]])
      + Data("trailing".utf8),
  ])
  func refusesMalformedOrPartialRecords(_ output: Data) {
    let result = GitBranchParser.parseBranches(output, repoRoot: "/repo")

    guard case .failure(let error) = result else {
      Issue.record("Expected malformed branch output to fail")
      return
    }
    #expect(error.code == .parseFailed)
    #expect(error.operationFamily == .branch)
    #expect(error.diagnosticCode == "git_branch_parse_failed")
  }

  @Test
  func acceptsEmptyOutput() throws {
    let entries = try GitBranchParser.parseBranches(Data(), repoRoot: "/repo").get()

    #expect(entries.isEmpty)
  }

  /// Pads 6-field fixture records with an empty `upstream:track` field; the parser itself requires 7.
  private static func output(_ records: [[String]]) -> Data {
    Data(
      records.map { $0.count == 6 ? $0 + [""] : $0 }.flatMap { record in
        Array((record.joined(separator: "\0") + "\0\n").utf8)
      })
  }

  private static func objectID(_ character: Character) -> String {
    String(repeating: character, count: 40)
  }
}
