import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitChangesDiffServiceSwiftPMTests")
struct GitChangesDiffServiceSwiftPMTests {
  @Test
  func combinedModeAcquiresSeparateMachineStableLanesAndGroupsRailPath() async throws {
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(
        path: "partial.txt", status: .modified, stagedState: .modified,
        unstagedState: .modified, bucket: .partiallyStaged)
    ])
    let runner = DiffRecordingRunner(results: [
      .succeeded(stdout: Data("abc123\n".utf8), stderr: Data()),
      .succeeded(stdout: Data(Self.stagedPatch.utf8), stderr: Data()),
      .succeeded(stdout: Data(Self.unstagedPatch.utf8), stderr: Data()),
    ])
    let service = GitChangesDiffService(commandRunner: runner, renderPolicy: Self.policy)

    let snapshot = try await service.acquire(
      Self.request(mode: .workingTreeCombined, status: status))

    let requests = await runner.requests
    #expect(requests.count == 3)
    #expect(requests[0].arguments == ["rev-parse", "--verify", "HEAD^{commit}"])
    #expect(requests[1].arguments.contains("--cached"))
    #expect(requests[1].arguments.contains("abc123"))
    #expect(requests[2].arguments.contains("--cached") == false)
    let diffRequests = Array(requests.dropFirst())
    #expect(diffRequests.allSatisfy { $0.arguments.contains("--no-ext-diff") })
    #expect(diffRequests.allSatisfy { $0.arguments.contains("--no-textconv") })
    #expect(diffRequests.allSatisfy { $0.stdoutLimit == Self.policy.budget.hardSourceBytes })
    #expect(Set(snapshot.document.files.compactMap(\.lane)) == [.staged, .unstaged])
    #expect(Set(snapshot.document.files.map(\.fileID)).count == 2)
    #expect(snapshot.document.fileRail?.rows.count == 1)
    #expect(snapshot.document.fileRail?.rows.first?.stagedState == .partial)
    #expect(snapshot.fileActionsByID.count == 2)
    #expect(Set(snapshot.fileActionsByID.values.map(\.operation)) == [.stage, .unstage])
  }

  func realRepositoryIncludesPartiallyStagedAndUntrackedFilesWithoutMergingLanes() async throws {
    let repo = try ChangesTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("partial.txt", "staged\n")
    try repo.git(["add", "partial.txt"])
    try repo.write("partial.txt", "staged\nunstaged\n")
    try repo.write("untracked.txt", "one\ntwo\n")
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(
        path: "partial.txt", status: .modified, stagedState: .modified,
        unstagedState: .modified, bucket: .partiallyStaged),
      GitChangedFile(
        path: "untracked.txt", status: .untracked, unstagedState: .untracked,
        bucket: .untracked),
    ])
    let service = GitChangesDiffService(renderPolicy: Self.policy)

    let snapshot = try await service.acquire(
      Self.request(repoRoot: repo.root.path, mode: .workingTreeCombined, status: status))

    #expect(snapshot.document.files.filter { $0.displayPath == "partial.txt" }.count == 2)
    let untracked = try #require(
      snapshot.document.files.first { $0.displayPath == "untracked.txt" })
    #expect(untracked.lane == .unstaged)
    #expect(untracked.hunks?.first?.lines.count == 2)
    #expect(untracked.hunks?.first?.header == "@@ -0,0 +1,2 @@")
    let row = try #require(
      snapshot.document.fileRail?.rows.first { $0.path.value == "untracked.txt" })
    #expect(row.stageActionID != nil)
    #expect(row.unstageActionID == nil)
  }

  func realRepositoryPreservesRenameDeletionBinaryModeAndSubmoduleClassifications() async throws {
    let repo = try ChangesTemporaryGitRepository()
    let module = try ChangesTemporaryGitRepository()
    defer {
      try? repo.remove()
      try? module.remove()
    }
    try repo.write("deleted.txt", "gone\n")
    try repo.write("script.sh", "#!/bin/sh\n")
    try repo.writeData("image.bin", Data([0, 1, 2, 3]))
    try repo.git(["add", "."])
    try repo.git(["commit", "-m", "Add fixtures"])
    try repo.git([
      "-c", "protocol.file.allow=always", "submodule", "add", module.root.path, "vendor/lib",
    ])
    try repo.git(["commit", "-am", "Add submodule"])
    try repo.git(["mv", "partial.txt", "renamed.txt"])
    try FileManager.default.removeItem(at: repo.root.appendingPathComponent("deleted.txt"))
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: repo.root.appendingPathComponent("script.sh").path)
    try repo.writeData("image.bin", Data([0, 4, 5, 6]))
    try Data("dirty\n".utf8).write(
      to: repo.root.appendingPathComponent("vendor/lib/partial.txt"), options: .atomic)
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(
        path: "renamed.txt", oldPath: "partial.txt", status: .renamed, stagedState: .renamed,
        bucket: .renamed),
      GitChangedFile(
        path: "deleted.txt", status: .deleted, unstagedState: .deleted, bucket: .deleted),
      GitChangedFile(
        path: "script.sh", status: .modified, unstagedState: .modified, bucket: .unstaged),
      GitChangedFile(
        path: "image.bin", status: .modified, unstagedState: .modified, bucket: .unstaged),
      GitChangedFile(
        path: "vendor/lib", status: .modified, unstagedState: .modified, bucket: .unstaged),
    ])

    let snapshot = try await GitChangesDiffService(renderPolicy: Self.policy).acquire(
      Self.request(repoRoot: repo.root.path, mode: .workingTreeCombined, status: status))

    #expect(snapshot.document.files.first { $0.displayPath == "renamed.txt" }?.status == .renamed)
    #expect(snapshot.document.files.first { $0.displayPath == "deleted.txt" }?.status == .deleted)
    #expect(snapshot.document.files.first { $0.displayPath == "image.bin" }?.isBinary == true)
    #expect(snapshot.document.files.first { $0.displayPath == "script.sh" }?.fallback != nil)
    #expect(snapshot.document.files.first { $0.displayPath == "vendor/lib" }?.fallback != nil)
  }

  func realConflictUsesStatusTruthAndRetainsResolvedFileStageAction() async throws {
    let repo = try ChangesTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.git(["checkout", "-b", "other"])
    try repo.write("partial.txt", "other\n")
    try repo.git(["commit", "-am", "Other"])
    try repo.git(["checkout", "main"])
    try repo.write("partial.txt", "main\n")
    try repo.git(["commit", "-am", "Main"])
    #expect(try repo.gitAllowingFailure(["merge", "other"]) != 0)
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(
        path: "partial.txt", status: .conflicted, stagedState: .conflicted,
        unstagedState: .conflicted, bucket: .conflicted,
        conflict: GitFileConflict(kind: .bothModified))
    ])

    let snapshot = try await GitChangesDiffService(renderPolicy: Self.policy).acquire(
      Self.request(repoRoot: repo.root.path, mode: .workingTreeCombined, status: status))

    let file = try #require(snapshot.document.files.first { $0.displayPath == "partial.txt" })
    let row = try #require(snapshot.document.fileRail?.rows.first)
    #expect(file.status == .unmerged)
    #expect(file.fallback != nil)
    #expect(row.isConflicted)
    #expect(row.stageActionID != nil)
    #expect(row.unstageActionID == nil)
  }

  func realLinkedWorktreeUsesItsCapturedRoot() async throws {
    let repo = try ChangesTemporaryGitRepository()
    let linked = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-linked-worktree-\(UUID().uuidString)")
    defer {
      try? repo.git(["worktree", "remove", "--force", linked.path])
      try? repo.remove()
    }
    try repo.git(["worktree", "add", "-b", "linked", linked.path])
    try Data("linked change\n".utf8).write(to: linked.appendingPathComponent("partial.txt"))
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(path: "partial.txt", status: .modified, unstagedState: .modified)
    ])

    let snapshot = try await GitChangesDiffService(renderPolicy: Self.policy).acquire(
      Self.request(repoRoot: linked.path, mode: .workingTree, status: status))

    #expect(snapshot.repoRoot == GitRepositoryPath.canonicalRoot(linked.path))
    #expect(snapshot.document.files.first?.displayPath == "partial.txt")
  }

  func unbornRepositoryUsesEmptyTreeBaseForStagedLane() async throws {
    let repo = try ChangesTemporaryGitRepository(commitInitial: false)
    defer { try? repo.remove() }
    try repo.write("new.txt", "new\n")
    try repo.git(["add", "new.txt"])
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(path: "new.txt", status: .added, stagedState: .added, bucket: .staged)
    ])

    let snapshot = try await GitChangesDiffService(renderPolicy: Self.policy).acquire(
      Self.request(repoRoot: repo.root.path, mode: .staged, status: status))

    #expect(snapshot.document.files.map(\.displayPath) == ["new.txt"])
    #expect(snapshot.document.files.first?.status == .added)
  }

  @Test
  func truncatedLaneBecomesPerStatusFallbackAndIsNeverParsedAsComplete() async throws {
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(path: "large.txt", status: .modified, unstagedState: .modified)
    ])
    let runner = DiffRecordingRunner(results: [
      GitCommandResult(
        stdout: Data(Self.unstagedPatch.utf8), stderr: Data(), exitCode: 0,
        commandSummary: "git diff", stdoutTruncated: true)
    ])
    let service = GitChangesDiffService(commandRunner: runner, renderPolicy: Self.policy)

    let snapshot = try await service.acquire(Self.request(mode: .workingTree, status: status))

    let file = try #require(snapshot.document.files.first)
    #expect(file.hunks == nil)
    #expect(file.fallback != nil)
    #expect(snapshot.document.fileRail?.rows.first?.contentState == .fallback)
  }

  @Test
  func railCountsUseRenderedLaneTotalsWithoutAddingStatusTotalsAgain() async throws {
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(
        path: "partial.txt", status: .modified, stagedState: .modified,
        unstagedState: .modified, bucket: .partiallyStaged, additions: 2, deletions: 1)
    ])
    let runner = DiffRecordingRunner(results: [
      .succeeded(stdout: Data("abc123\n".utf8), stderr: Data()),
      .succeeded(stdout: Data(Self.stagedPatch.utf8), stderr: Data()),
      .succeeded(stdout: Data(Self.unstagedPatch.utf8), stderr: Data()),
    ])

    let snapshot = try await GitChangesDiffService(
      commandRunner: runner, renderPolicy: Self.policy
    ).acquire(Self.request(mode: .workingTreeCombined, status: status))

    #expect(snapshot.document.fileRail?.rows.first?.additions == 2)
    #expect(snapshot.document.fileRail?.rows.first?.deletions == 1)
  }

  @Test
  func timeoutCancellationAndCommandFailureRemainTyped() async {
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(path: "file.txt", status: .modified, unstagedState: .modified)
    ])
    for (result, expected) in [
      (
        GitCommandResult(
          stdout: Data(), stderr: Data(), exitCode: -1, commandSummary: "git", timedOut: true),
        GitChangesDiffError.timeout
      ),
      (
        GitCommandResult(
          stdout: Data(), stderr: Data(), exitCode: -1, commandSummary: "git", cancelled: true),
        GitChangesDiffError.cancelled
      ),
      (
        GitCommandResult.failed(exitCode: 1, stdout: Data(), stderr: Data("failed".utf8)),
        GitChangesDiffError.commandFailed
      ),
    ] {
      let service = GitChangesDiffService(
        commandRunner: DiffRecordingRunner(results: [result]), renderPolicy: Self.policy)
      await #expect(throws: expected) {
        try await service.acquire(Self.request(mode: .workingTree, status: status))
      }
    }
  }

  func invalidOrEscapingUntrackedPathsProduceMetadataOnlyFallback() async throws {
    let repo = try ChangesTemporaryGitRepository()
    defer { try? repo.remove() }
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(
        path: "../outside.txt", status: .untracked, unstagedState: .untracked, bucket: .untracked)
    ])
    let runner = DiffRecordingRunner(results: [.succeeded(stdout: Data(), stderr: Data())])

    let snapshot = try await GitChangesDiffService(
      commandRunner: runner, renderPolicy: Self.policy
    ).acquire(Self.request(repoRoot: repo.root.path, mode: .workingTree, status: status))

    #expect(snapshot.document.files.first?.fallback != nil)
    #expect(snapshot.document.fileRail?.rows.first == nil)
  }

  func emptyUntrackedFileHasNoSyntheticAddedLine() async throws {
    let repo = try ChangesTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("empty.txt", "")
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(
        path: "empty.txt", status: .untracked, unstagedState: .untracked, bucket: .untracked)
    ])

    let snapshot = try await GitChangesDiffService(renderPolicy: Self.policy).acquire(
      Self.request(repoRoot: repo.root.path, mode: .workingTree, status: status))

    #expect(snapshot.document.files.first?.stats.additions == 0)
    #expect(snapshot.document.files.first?.hunks?.first?.lines.isEmpty == true)
  }

  @Test
  func combinedConflictProducesFallbackForEachApplicableLane() async throws {
    let conflict = GitChangedFile(
      path: "conflict.txt", status: .conflicted, stagedState: .conflicted,
      unstagedState: .conflicted, bucket: .conflicted,
      conflict: GitFileConflict(kind: .bothModified))
    let runner = DiffRecordingRunner(results: [
      .succeeded(stdout: Data("abc123\n".utf8), stderr: Data()),
      .succeeded(stdout: Data(), stderr: Data()),
      .succeeded(stdout: Data(), stderr: Data()),
    ])

    let snapshot = try await GitChangesDiffService(
      commandRunner: runner, renderPolicy: Self.policy
    ).acquire(
      Self.request(
        mode: .workingTreeCombined,
        status: GitWorkingTreeSnapshot(changedFiles: [conflict])))

    #expect(Set(snapshot.document.files.compactMap(\.lane)) == [.staged, .unstaged])
    #expect(snapshot.document.files.allSatisfy { $0.fallback != nil })
  }

  @Test
  func unstagedOnlyConflictNeverProducesStagedFallback() async throws {
    let conflict = GitChangedFile(
      path: "conflict.txt", status: .conflicted, unstagedState: .conflicted,
      bucket: .conflicted, conflict: GitFileConflict(kind: .bothModified))
    let runner = DiffRecordingRunner(results: [.succeeded(stdout: Data(), stderr: Data())])

    let snapshot = try await GitChangesDiffService(
      commandRunner: runner, renderPolicy: Self.policy
    ).acquire(
      Self.request(
        mode: .workingTree,
        status: GitWorkingTreeSnapshot(changedFiles: [conflict])))

    #expect(snapshot.document.files.map(\.lane) == [.unstaged])
  }

  @Test
  func aggregateHardFileBoundProducesOneTypedFallback() async throws {
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(path: "one.txt", unstagedState: .modified),
      GitChangedFile(path: "two.txt", unstagedState: .modified),
    ])
    let patch =
      Self.patch(path: "one.txt", additions: 2)
      + "\n" + Self.patch(path: "two.txt", additions: 2)
    let runner = DiffRecordingRunner(results: [
      .succeeded(stdout: Data(patch.utf8), stderr: Data())
    ])
    let policy = Self.policy(hardFileCount: 1)

    let snapshot = try await GitChangesDiffService(
      commandRunner: runner, renderPolicy: policy
    ).acquire(Self.request(mode: .workingTree, status: status))

    #expect(snapshot.classification == .bounded([.fileCount]))
    #expect(snapshot.document.files.count == 1)
    #expect(snapshot.document.files.first?.fallback != nil)
    #expect(snapshot.document.fileRail?.rows.count == 2)
    #expect(snapshot.document.fileRail?.rows.allSatisfy { $0.contentState == .fallback } == true)
    #expect(snapshot.document.summary.additions == 4)
    #expect(snapshot.fileActionsByID.count == 2)
  }

  @Test
  func aggregateHardLineBoundPreservesPerFileFallbackAccordions() async throws {
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(path: "one.txt", unstagedState: .modified),
      GitChangedFile(path: "two.txt", unstagedState: .modified),
    ])
    let patch =
      Self.patch(path: "one.txt", additions: 8)
      + "\n" + Self.patch(path: "two.txt", additions: 8)
    let runner = DiffRecordingRunner(results: [
      .succeeded(stdout: Data(patch.utf8), stderr: Data())
    ])
    let policy = Self.policy(hardLineCount: 15)

    let snapshot = try await GitChangesDiffService(
      commandRunner: runner, renderPolicy: policy
    ).acquire(Self.request(mode: .workingTree, status: status))

    #expect(snapshot.classification == .bounded([.lineCount]))
    #expect(snapshot.document.files.map(\.displayPath) == ["one.txt", "two.txt"])
    #expect(snapshot.document.files.allSatisfy { $0.hunks == nil })
    #expect(
      snapshot.document.files.allSatisfy {
        $0.fallback == .metadataOnly(reason: "aggregate_bound")
      })
  }

  func untrackedContentBetweenNormalAndHardLimitsIsLargeButStructured() async throws {
    let repo = try ChangesTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("large.txt", "one\ntwo\nthree\n")
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(
        path: "large.txt", status: .untracked, unstagedState: .untracked, bucket: .untracked)
    ])
    let policy = Self.policy(normalLineCount: 2, hardLineCount: 10)

    let snapshot = try await GitChangesDiffService(renderPolicy: policy).acquire(
      Self.request(repoRoot: repo.root.path, mode: .workingTree, status: status))

    #expect(snapshot.classification == .large([.lineCount]))
    #expect(snapshot.document.files.first?.sizeClass == .large)
    #expect(snapshot.document.files.first?.hunks != nil)
    #expect(snapshot.document.files.first?.fallback == nil)
  }

  func untrackedAggregateLimitsStopRetainingContentAndPreserveStatusActions() async throws {
    let repo = try ChangesTemporaryGitRepository()
    defer { try? repo.remove() }
    for path in ["one.txt", "two.txt", "three.txt"] {
      try repo.write(path, String(repeating: path, count: 5))
    }
    let status = GitWorkingTreeSnapshot(
      changedFiles: ["one.txt", "two.txt", "three.txt"].map {
        GitChangedFile(path: $0, status: .untracked, unstagedState: .untracked, bucket: .untracked)
      })

    let snapshot = try await GitChangesDiffService(
      renderPolicy: Self.policy(hardSourceBytes: 50)
    ).acquire(Self.request(repoRoot: repo.root.path, mode: .workingTree, status: status))

    #expect(snapshot.classification == .bounded([.sourceBytes]))
    #expect(snapshot.document.files.map(\.displayPath) == ["one.txt", "two.txt", "three.txt"])
    #expect(snapshot.document.files.allSatisfy { $0.hunks == nil && $0.fallback != nil })
    #expect(snapshot.document.fileRail?.rows.count == 3)
    #expect(snapshot.document.fileRail?.rows.map(\.additions) == [1, 1, 1])
    #expect(snapshot.document.summary.additions == 3)
    #expect(snapshot.fileActionsByID.count == 3)
  }

  func untrackedFileAndMaximumLineLimitsBoundBeforeBuildingContent() async throws {
    let repo = try ChangesTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("one.txt", String(repeating: "x", count: 40))
    try repo.write("two.txt", "two\n")
    let status = GitWorkingTreeSnapshot(
      changedFiles: ["one.txt", "two.txt"].map {
        GitChangedFile(path: $0, status: .untracked, unstagedState: .untracked, bucket: .untracked)
      })

    let fileBound = try await GitChangesDiffService(
      renderPolicy: Self.policy(hardFileCount: 1)
    ).acquire(Self.request(repoRoot: repo.root.path, mode: .workingTree, status: status))
    let lineBound = try await GitChangesDiffService(
      renderPolicy: Self.policy(hardMaximumLineBytes: 16)
    ).acquire(Self.request(repoRoot: repo.root.path, mode: .workingTree, status: status))

    #expect(fileBound.classification == .bounded([.fileCount]))
    #expect(lineBound.classification == .bounded([.maximumLineBytes]))
  }

  func untrackedSymlinkUsesFallbackInsteadOfFollowingTargetContent() async throws {
    let repo = try ChangesTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("target.txt", "secret target content\n")
    try FileManager.default.createSymbolicLink(
      atPath: repo.root.appendingPathComponent("link.txt").path,
      withDestinationPath: "target.txt")
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(
        path: "link.txt", status: .untracked, unstagedState: .untracked, bucket: .untracked)
    ])

    let snapshot = try await GitChangesDiffService(renderPolicy: Self.policy).acquire(
      Self.request(repoRoot: repo.root.path, mode: .workingTree, status: status))

    let file = try #require(snapshot.document.files.first)
    #expect(file.hunks == nil)
    #expect(file.fallback == .metadataOnly(reason: "symlink"))
    #expect(snapshot.document.fileRail?.rows.first?.stageActionID != nil)
  }

  @Test
  func statusIdentityAndPendingFileOperationFlowIntoSnapshotRailAndActions() async throws {
    let path = try RepositoryRelativePath("file.txt")
    let pending = GitChangesPendingFileOperation(
      operationID: GitOperationID("operation"), family: .stage, paths: [path])
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(path: path.value, unstagedState: .modified)
    ])
    let runner = DiffRecordingRunner(results: [
      .succeeded(stdout: Data(Self.patch(path: path.value, additions: 1).utf8), stderr: Data())
    ])

    let snapshot = try await GitChangesDiffService(
      commandRunner: runner, renderPolicy: Self.policy
    ).acquire(
      Self.request(
        mode: .workingTree,
        status: status,
        statusIdentity: GitChangesStatusIdentity("status-7"),
        pendingOperations: [pending]))

    #expect(snapshot.statusIdentity == GitChangesStatusIdentity("status-7"))
    #expect(snapshot.document.fileRail?.rows.first?.isPending == true)
    #expect(snapshot.fileActionsByID.values.allSatisfy { $0.isPending })
    #expect(snapshot.fileActionsByID.values.allSatisfy { $0.isEligible == false })
  }

  @Test
  func unbornStagedAcquisitionResolvesAndPassesExplicitEmptyTreeBase() async throws {
    let emptyTree = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
    let runner = DiffRecordingRunner(results: [
      .failed(exitCode: 128, stdout: Data(), stderr: Data()),
      .succeeded(stdout: Data("refs/heads/main\n".utf8), stderr: Data()),
      .failed(exitCode: 1, stdout: Data(), stderr: Data()),
      .succeeded(stdout: Data("\(emptyTree)\n".utf8), stderr: Data()),
      .succeeded(stdout: Data(Self.stagedPatch.utf8), stderr: Data()),
    ])
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(path: "partial.txt", stagedState: .modified, bucket: .staged)
    ])

    _ = try await GitChangesDiffService(
      commandRunner: runner, renderPolicy: Self.policy
    ).acquire(Self.request(mode: .staged, status: status))

    let requests = await runner.requests
    #expect(requests[1].arguments == ["symbolic-ref", "-q", "HEAD"])
    #expect(requests[2].arguments == ["show-ref", "--verify", "--quiet", "refs/heads/main"])
    #expect(requests[3].arguments == ["hash-object", "-t", "tree", "/dev/null"])
    #expect(requests[4].arguments.contains(emptyTree))
    #expect(requests[4].arguments.contains("--root") == false)
  }

  @Test
  func corruptHeadIsAcquisitionFailureInsteadOfUnbornRepository() async {
    let runner = DiffRecordingRunner(results: [
      .failed(exitCode: 128, stdout: Data(), stderr: Data()),
      .succeeded(stdout: Data("refs/heads/main\n".utf8), stderr: Data()),
      .failed(exitCode: 128, stdout: Data(), stderr: Data("bad ref".utf8)),
    ])
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(path: "partial.txt", stagedState: .modified, bucket: .staged)
    ])

    await #expect(throws: GitChangesDiffError.commandFailed) {
      try await GitChangesDiffService(
        commandRunner: runner, renderPolicy: Self.policy
      ).acquire(Self.request(mode: .staged, status: status))
    }
    #expect(await runner.requests.count == 3)
  }

  func realRepositoryReturnsCleanLaneSpecificModesForPartialFile() async throws {
    let repo = try ChangesTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("partial.txt", "staged\n")
    try repo.git(["add", "partial.txt"])
    try repo.write("partial.txt", "staged\nunstaged\n")
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(
        path: "partial.txt", stagedState: .modified, unstagedState: .modified,
        bucket: .partiallyStaged)
    ])
    let service = GitChangesDiffService(renderPolicy: Self.policy)

    let staged = try await service.acquire(
      Self.request(repoRoot: repo.root.path, mode: .staged, status: status))
    let unstaged = try await service.acquire(
      Self.request(repoRoot: repo.root.path, mode: .workingTree, status: status))

    #expect(staged.document.files.map(\.lane) == [.staged])
    #expect(unstaged.document.files.map(\.lane) == [.unstaged])
    #expect(staged.document.files.allSatisfy { $0.fallback == nil })
    #expect(unstaged.document.files.allSatisfy { $0.fallback == nil })
  }

  func realRepositoryCancellationAndTimeoutAreTyped() async throws {
    let repo = try ChangesTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("partial.txt", "changed\n")
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(path: "partial.txt", unstagedState: .modified)
    ])
    let request = Self.request(repoRoot: repo.root.path, mode: .workingTree, status: status)

    let cancelled = Task {
      try await GitChangesDiffService(renderPolicy: Self.policy).acquire(request)
    }
    cancelled.cancel()
    await #expect(throws: GitChangesDiffError.cancelled) {
      try await cancelled.value
    }

    await #expect(throws: GitChangesDiffError.timeout) {
      try await GitChangesDiffService(timeout: 0, renderPolicy: Self.policy).acquire(request)
    }
  }

  func realRepositoryOutputBoundProducesFallbackWithoutParsingPrefix() async throws {
    let repo = try ChangesTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("partial.txt", String(repeating: "changed content\n", count: 100))
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(path: "partial.txt", unstagedState: .modified)
    ])
    let policy = Self.policy(hardSourceBytes: 128)

    let snapshot = try await GitChangesDiffService(renderPolicy: policy).acquire(
      Self.request(repoRoot: repo.root.path, mode: .workingTree, status: status))

    #expect(snapshot.document.files.first?.hunks == nil)
    #expect(snapshot.document.files.first?.fallback != nil)
    #expect(snapshot.document.fileRail?.rows.first?.contentState == .fallback)
  }

  func realRepositoryAggregateFileBoundProducesTypedFallback() async throws {
    let repo = try ChangesTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("two.txt", "initial\n")
    try repo.write("three.txt", "initial\n")
    try repo.git(["add", "."])
    try repo.git(["commit", "-m", "Add files"])
    for path in ["partial.txt", "two.txt", "three.txt"] {
      try repo.write(path, "changed\n")
    }
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(path: "partial.txt", unstagedState: .modified),
      GitChangedFile(path: "two.txt", unstagedState: .modified),
      GitChangedFile(path: "three.txt", unstagedState: .modified),
    ])

    let snapshot = try await GitChangesDiffService(
      renderPolicy: Self.policy(hardFileCount: 2)
    ).acquire(Self.request(repoRoot: repo.root.path, mode: .workingTree, status: status))

    #expect(snapshot.classification == .bounded([.fileCount]))
    #expect(snapshot.document.files.count == 1)
    #expect(snapshot.document.fileRail?.rows.count == 3)
    #expect(snapshot.fileActionsByID.count == 3)
  }

  func realRepositoryAggregateLineBoundProducesTypedFallback() async throws {
    let repo = try ChangesTemporaryGitRepository()
    defer { try? repo.remove() }
    let paths = ["partial.txt", "two.txt", "three.txt"]
    for path in paths {
      try repo.write(path, Self.lines(prefix: "old", count: 16))
    }
    try repo.git(["add", "."])
    try repo.git(["commit", "-m", "Add line fixtures"])
    for path in paths {
      try repo.write(path, Self.lines(prefix: "new", count: 16))
    }
    let status = GitWorkingTreeSnapshot(
      changedFiles: paths.map {
        GitChangedFile(path: $0, unstagedState: .modified)
      })

    let snapshot = try await GitChangesDiffService(
      renderPolicy: Self.policy(hardLineCount: 50)
    ).acquire(Self.request(repoRoot: repo.root.path, mode: .workingTree, status: status))

    #expect(snapshot.classification == .bounded([.lineCount]))
    #expect(snapshot.document.files.map(\.displayPath).sorted() == paths.sorted())
    #expect(snapshot.document.files.allSatisfy { $0.hunks == nil && $0.fallback != nil })
  }

  @Test
  func retainedRawFallbackBytesParticipateInAggregateSourceBound() async throws {
    let longMetadata = String(repeating: "x", count: 160)
    let patch = """
      diff --git a/image.bin b/image.bin
      index 1111111..2222222 100644
      Binary files a/image.bin and b/image.bin differ
      \(longMetadata)
      """
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(path: "image.bin", unstagedState: .modified)
    ])
    let runner = DiffRecordingRunner(results: [
      .succeeded(stdout: Data(patch.utf8), stderr: Data())
    ])
    let policy = Self.policy(hardSourceBytes: 96, boundedFallbackBytes: 512)

    let snapshot = try await GitChangesDiffService(
      commandRunner: runner, renderPolicy: policy
    ).acquire(Self.request(mode: .workingTree, status: status))

    #expect(snapshot.classification == .bounded([.sourceBytes]))
    #expect(snapshot.document.files.count == 1)
    #expect(snapshot.document.files.first?.displayPath == "image.bin")
    #expect(snapshot.document.files.first?.fallback == .metadataOnly(reason: "aggregate_bound"))
    #expect(snapshot.document.fileRail?.rows.first?.contentState == .fallback)
    #expect(snapshot.fileActionsByID.count == 1)
  }

  @Test
  func retainedRawFallbackLinesParticipateInAggregateMaximumLineBound() async throws {
    let longMetadata = String(repeating: "y", count: 80)
    let patch = """
      diff --git a/image.bin b/image.bin
      Binary files a/image.bin and b/image.bin differ
      \(longMetadata)
      """
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(path: "image.bin", unstagedState: .modified)
    ])
    let runner = DiffRecordingRunner(results: [
      .succeeded(stdout: Data(patch.utf8), stderr: Data())
    ])
    let policy = Self.policy(
      hardSourceBytes: 1_024, hardMaximumLineBytes: 32, boundedFallbackBytes: 512)

    let snapshot = try await GitChangesDiffService(
      commandRunner: runner, renderPolicy: policy
    ).acquire(Self.request(mode: .workingTree, status: status))

    #expect(snapshot.classification == .bounded([.maximumLineBytes]))
    #expect(snapshot.document.files.first?.displayPath == "image.bin")
    #expect(snapshot.document.files.first?.fallback == .metadataOnly(reason: "aggregate_bound"))
    #expect(snapshot.document.fileRail?.rows.first?.contentState == .fallback)
    #expect(snapshot.fileActionsByID.count == 1)
  }

  @Test
  func quotedUtf8PathReconcilesWithStatusWithoutDuplicateFallback() async throws {
    let patch = """
      diff --git \"a/\\303\\251.txt\" \"b/\\303\\251.txt\"
      --- \"a/\\303\\251.txt\"
      +++ \"b/\\303\\251.txt\"
      @@ -1 +1 @@
      -old
      +new
      """
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(path: "é.txt", unstagedState: .modified)
    ])
    let runner = DiffRecordingRunner(results: [
      .succeeded(stdout: Data(patch.utf8), stderr: Data())
    ])

    let snapshot = try await GitChangesDiffService(
      commandRunner: runner, renderPolicy: Self.policy
    ).acquire(Self.request(mode: .workingTree, status: status))

    #expect(snapshot.document.files.count == 1)
    #expect(snapshot.document.files.first?.displayPath == "é.txt")
    #expect(snapshot.document.files.first?.fallback == nil)
    #expect(snapshot.document.fileRail?.rows.first?.contentState == .current)
  }

  @Test
  func cancelledUntrackedLoadStopsBeforeFileRead() async {
    let task = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try GitUntrackedDiffLoader().load(
        repoRoot: "/repo",
        path: "file.txt",
        generation: 1,
        fileIndex: 0,
        renderPolicy: Self.policy
      )
    }

    await #expect(throws: GitChangesDiffError.cancelled) {
      try await task.value
    }
  }

  @Suite("Real repository acquisition", .serialized)
  struct RealRepositoryTests {
    private let subject = GitChangesDiffServiceSwiftPMTests()

    @Test func partialAndUntracked() async throws {
      try await subject.realRepositoryIncludesPartiallyStagedAndUntrackedFilesWithoutMergingLanes()
    }
    @Test func classifications() async throws {
      try await subject.realRepositoryPreservesRenameDeletionBinaryModeAndSubmoduleClassifications()
    }
    @Test func conflictAction() async throws {
      try await subject.realConflictUsesStatusTruthAndRetainsResolvedFileStageAction()
    }
    @Test func linkedWorktree() async throws {
      try await subject.realLinkedWorktreeUsesItsCapturedRoot()
    }
    @Test func unbornRepository() async throws {
      try await subject.unbornRepositoryUsesEmptyTreeBaseForStagedLane()
    }
    @Test func invalidUntrackedPath() async throws {
      try await subject.invalidOrEscapingUntrackedPathsProduceMetadataOnlyFallback()
    }
    @Test func emptyUntrackedFile() async throws {
      try await subject.emptyUntrackedFileHasNoSyntheticAddedLine()
    }
    @Test func largeUntrackedFile() async throws {
      try await subject.untrackedContentBetweenNormalAndHardLimitsIsLargeButStructured()
    }
    @Test func aggregateUntrackedLimits() async throws {
      try await subject.untrackedAggregateLimitsStopRetainingContentAndPreserveStatusActions()
    }
    @Test func untrackedFileAndLineLimits() async throws {
      try await subject.untrackedFileAndMaximumLineLimitsBoundBeforeBuildingContent()
    }
    @Test func untrackedSymlink() async throws {
      try await subject.untrackedSymlinkUsesFallbackInsteadOfFollowingTargetContent()
    }
    @Test func laneSpecificModes() async throws {
      try await subject.realRepositoryReturnsCleanLaneSpecificModesForPartialFile()
    }
    @Test func cancellationAndTimeout() async throws {
      try await subject.realRepositoryCancellationAndTimeoutAreTyped()
    }
    @Test func outputBound() async throws {
      try await subject.realRepositoryOutputBoundProducesFallbackWithoutParsingPrefix()
    }
    @Test func aggregateFileBound() async throws {
      try await subject.realRepositoryAggregateFileBoundProducesTypedFallback()
    }
    @Test func aggregateLineBound() async throws {
      try await subject.realRepositoryAggregateLineBoundProducesTypedFallback()
    }
  }

  private static func request(
    repoRoot: String = "/repo",
    mode: GitChangesDiffSourceMode,
    status: GitWorkingTreeSnapshot,
    statusIdentity: GitChangesStatusIdentity = GitChangesStatusIdentity("status"),
    pendingOperations: [GitChangesPendingFileOperation] = []
  ) -> GitChangesDiffRequest {
    GitChangesDiffRequest(
      repoRoot: repoRoot,
      paneContentID: PaneContentID("pane"),
      requestID: GitRequestID("request"),
      documentID: "document",
      generation: 4,
      sourceMode: mode,
      workingTree: status,
      statusIdentity: statusIdentity,
      pendingOperations: pendingOperations
    )
  }

  private static let stagedPatch = """
    diff --git a/partial.txt b/partial.txt
    --- a/partial.txt
    +++ b/partial.txt
    @@ -1 +1 @@
    -initial
    +staged
    """

  private static let unstagedPatch = """
    diff --git a/partial.txt b/partial.txt
    --- a/partial.txt
    +++ b/partial.txt
    @@ -1 +1,2 @@
     staged
    +unstaged
    """

  private static let policy = DiffRenderPolicy(
    budget: DiffRenderBudget(
      normalSourceBytes: 4_096,
      normalFileCount: 20,
      normalLineCount: 200,
      normalMaximumLineBytes: 512,
      highlightSourceBytes: 2_048,
      hardSourceBytes: 16_384,
      hardFileCount: 100,
      hardLineCount: 1_000,
      hardMaximumLineBytes: 2_048
    ),
    boundedFallbackBytes: 512
  )

  private static func policy(
    normalLineCount: Int = 200,
    hardSourceBytes: Int = 16_384,
    hardFileCount: Int = 100,
    hardLineCount: Int = 1_000,
    hardMaximumLineBytes: Int = 2_048,
    boundedFallbackBytes: Int = 512
  ) -> DiffRenderPolicy {
    DiffRenderPolicy(
      budget: DiffRenderBudget(
        normalSourceBytes: min(4_096, hardSourceBytes),
        normalFileCount: 20,
        normalLineCount: normalLineCount,
        normalMaximumLineBytes: 512,
        highlightSourceBytes: min(2_048, hardSourceBytes),
        hardSourceBytes: hardSourceBytes,
        hardFileCount: hardFileCount,
        hardLineCount: hardLineCount,
        hardMaximumLineBytes: hardMaximumLineBytes
      ),
      boundedFallbackBytes: boundedFallbackBytes
    )
  }

  private static func patch(path: String, additions: Int) -> String {
    let lines = (1...additions).map { "+line-\($0)" }.joined(separator: "\n")
    return "diff --git a/\(path) b/\(path)\n"
      + "new file mode 100644\n"
      + "--- /dev/null\n"
      + "+++ b/\(path)\n"
      + "@@ -0,0 +1,\(additions) @@\n"
      + lines
  }

  private static func lines(prefix: String, count: Int) -> String {
    (1...count).map { "\(prefix)-\($0)" }.joined(separator: "\n") + "\n"
  }
}

private actor DiffRecordingRunner: GitCommandRunning {
  private(set) var requests: [GitCommandRequest] = []
  private var results: [GitCommandResult]

  init(results: [GitCommandResult]) {
    self.results = results
  }

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    requests.append(request)
    return results.removeFirst()
  }
}

private struct ChangesTemporaryGitRepository {
  let root: URL

  init(commitInitial: Bool = true) throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-changes-diff-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try git(["init", "-b", "main"])
    try git(["config", "user.name", "Ibudo Test"])
    try git(["config", "user.email", "ibudo@example.com"])
    if commitInitial {
      try write("partial.txt", "initial\n")
      try git(["add", "partial.txt"])
      try git(["commit", "-m", "Initial"])
    }
  }

  func write(_ path: String, _ body: String) throws {
    let url = root.appendingPathComponent(path)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(body.utf8).write(to: url)
  }

  func writeData(_ path: String, _ data: Data) throws {
    try data.write(to: root.appendingPathComponent(path))
  }

  func git(_ arguments: [String]) throws {
    let status = try gitAllowingFailure(arguments)
    guard status == 0 else { throw ChangesGitFailure(message: "git exited \(status)") }
  }

  func gitAllowingFailure(_ arguments: [String]) throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["-C", root.path] + arguments
    process.standardOutput = FileHandle.nullDevice
    let stderr = Pipe()
    process.standardError = stderr
    try process.run()
    process.waitUntilExit()
    _ = stderr.fileHandleForReading.readDataToEndOfFile()
    return process.terminationStatus
  }

  func remove() throws {
    try FileManager.default.removeItem(at: root)
  }
}

private struct ChangesGitFailure: Error {
  let message: String
}
