import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitStashMutationServiceSwiftPMTests")
struct GitStashMutationServiceSwiftPMTests {
  @Test
  func createTrimsMessageAndReturnsStartedRefreshObligations() async throws {
    let repo = try StashTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("tracked.txt", "changed\n")
    let service = Self.service()

    let result = await service.create(
      GitStashCreateRequest(
        repoRoot: repo.root.path,
        target: .tracked,
        message: "  one message value  ",
        operationID: GitOperationID("create")
      ))

    #expect(result == .commandStarted(.succeeded, refreshDomains: [.branch, .status, .stash]))
    #expect(try repo.stashCount() == 1)
    #expect(try repo.gitString(["stash", "list", "--format=%gs"]).contains("one message value"))
    #expect(try repo.statusPorcelain().isEmpty)
  }

  @Test
  func emptyCreateMessageIsOmittedFromArgv() async throws {
    let runner = StashRecordingCommandRunner()
    let observer = StashFixedPreflightObserver(
      observation: GitStashPreflightObservation(
        workingTree: GitWorkingTreeSnapshot(statusBuckets: [.unstaged]),
        supportState: .supported,
        stateGeneration: 1
      ))
    let service = GitStashMutationService(
      commandRunner: runner,
      operationQueue: GitOperationQueue(),
      preflightObserver: observer
    )

    _ = await service.create(
      GitStashCreateRequest(
        repoRoot: "/repo",
        target: .tracked,
        message: " \n ",
        operationID: GitOperationID("empty-message")
      ))

    #expect(await runner.requests.map(\.arguments) == [["stash", "push"]])
  }

  @Test
  func unsupportedCreateRefusesBeforeCommandStarts() async {
    let runner = StashRecordingCommandRunner()
    let observer = StashFixedPreflightObserver(
      observation: GitStashPreflightObservation(
        workingTree: GitWorkingTreeSnapshot(statusBuckets: [.unstaged]),
        supportState: .unsupported,
        stateGeneration: 1
      ))
    let service = GitStashMutationService(
      commandRunner: runner,
      operationQueue: GitOperationQueue(),
      preflightObserver: observer
    )

    let result = await service.create(
      GitStashCreateRequest(
        repoRoot: "/repo",
        target: .tracked,
        operationID: GitOperationID("unsupported")
      ))

    guard case .refused(let error) = result else {
      Issue.record("Expected pre-command refusal")
      return
    }
    #expect(error.diagnosticCode == "git_stash_target_unsupported")
    #expect(await runner.requests.isEmpty)
    #expect(result.refreshDomains.isEmpty)
  }

  @Test(arguments: ["", "relative/repo"])
  func invalidCreateRootRefusesBeforeReadQueueOrMutation(repoRoot: String) async {
    let runner = StashRecordingCommandRunner()
    let store = GitRepositoryStore()
    let service = GitStashMutationService(
      commandRunner: runner,
      operationQueue: GitOperationQueue(repositoryStore: store)
    )

    let result = await service.create(
      GitStashCreateRequest(
        repoRoot: repoRoot,
        target: .tracked,
        operationID: GitOperationID("invalid-create-root")
      ))

    guard case .refused(let error) = result else {
      Issue.record("Expected invalid create root refusal")
      return
    }
    #expect(error.diagnosticCode == "git_repo_root_invalid")
    #expect(await runner.requests.isEmpty)
    #expect(await store.model(for: repoRoot) == nil)
  }

  @Test(arguments: ["", "relative/repo"])
  func invalidActionRootRefusesBeforeReadQueueOrMutation(repoRoot: String) async throws {
    let runner = StashRecordingCommandRunner()
    let store = GitRepositoryStore()
    let objectID = try GitObjectID(String(repeating: "a", count: 40))
    let service = GitStashMutationService(
      commandRunner: runner,
      operationQueue: GitOperationQueue(repositoryStore: store)
    )

    let result = await service.perform(
      GitStashActionRequest(
        repoRoot: repoRoot,
        action: .apply,
        selector: "stash@{0}",
        objectID: objectID,
        operationID: GitOperationID("invalid-action-root")
      ))

    guard case .refused(let error) = result else {
      Issue.record("Expected invalid action root refusal")
      return
    }
    #expect(error.diagnosticCode == "git_repo_root_invalid")
    #expect(await runner.requests.isEmpty)
    #expect(await store.model(for: repoRoot) == nil)
  }

  @Test
  func everyCreateTargetPreservesItsExactRepositoryState() async throws {
    try await Self.verifyTrackedTarget()
    try await Self.verifyKeepIndexTarget(.trackedKeepingIndex)
    try await Self.verifyIncludeUntrackedTarget()
    try await Self.verifyStagedTarget()
    try await Self.verifyKeepIndexTarget(.validatedUnstaged)
  }

  @Test
  func trackedKeepingIndexCapturesStagedOnlyPatchAndPreservesIndex() async throws {
    let repo = try StashTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("tracked.txt", "staged-only\n")
    try repo.git(["add", "tracked.txt"])

    let result = await Self.service().create(
      GitStashCreateRequest(
        repoRoot: repo.root.path,
        target: .trackedKeepingIndex,
        operationID: GitOperationID("staged-only-keep-index")
      ))

    #expect(result.commandStarted)
    #expect(try repo.stashCount() == 1)
    #expect(try repo.cachedNames() == ["tracked.txt"])
    #expect(try repo.read("tracked.txt") == "staged-only\n")
    let patch = try repo.gitString(["stash", "show", "-p", "stash@{0}"])
    #expect(patch.contains("-initial"))
    #expect(patch.contains("+staged-only"))
  }

  @Test
  func validatedUnstagedStoresOnlyUnstagedDeltaForPartiallyStagedFile() async throws {
    let repo = try StashTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("tracked.txt", "ONE\ntwo\nthree\n")
    try repo.git(["add", "tracked.txt"])
    try repo.write("tracked.txt", "ONE\ntwo\nTHREE\n")
    let service = Self.service()

    let result = await service.create(
      GitStashCreateRequest(
        repoRoot: repo.root.path,
        target: .validatedUnstaged,
        operationID: GitOperationID("partial-validated")
      ))

    #expect(result.commandStarted)
    #expect(try repo.read("tracked.txt") == "ONE\ntwo\nthree\n")
    #expect(try repo.gitString(["show", ":tracked.txt"]) == "ONE\ntwo\nthree\n")
    let patch = try repo.gitString(["stash", "show", "-p", "stash@{0}"])
    #expect(patch.contains("-three"))
    #expect(patch.contains("+THREE"))
    #expect(!patch.contains("-one"))
    #expect(!patch.contains("+ONE"))

    try repo.git(["stash", "apply", "stash@{0}"])
    #expect(try repo.read("tracked.txt") == "ONE\ntwo\nTHREE\n")
    #expect(try repo.gitString(["show", ":tracked.txt"]) == "ONE\ntwo\nthree\n")
  }

  @Test
  func cleanApplyRetainsStashAndPopRemovesIt() async throws {
    let repo = try StashTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("tracked.txt", "stashed\n")
    try repo.git(["stash", "push", "-m", "target"])
    let entry = try repo.stashEntry()
    let service = Self.service()

    let apply = await service.perform(
      GitStashActionRequest(
        repoRoot: repo.root.path,
        action: .apply,
        selector: entry.ref,
        objectID: entry.objectID,
        operationID: GitOperationID("apply")
      ))

    #expect(apply == .commandStarted(.succeeded, refreshDomains: [.branch, .status, .stash]))
    #expect(try repo.stashCount() == 1)
    #expect(try repo.read("tracked.txt") == "stashed\n")

    try repo.git(["reset", "--hard", "HEAD"])
    let pop = await service.perform(
      GitStashActionRequest(
        repoRoot: repo.root.path,
        action: .pop,
        selector: entry.ref,
        objectID: entry.objectID,
        operationID: GitOperationID("pop")
      ))

    #expect(pop == .commandStarted(.succeeded, refreshDomains: [.branch, .status, .stash]))
    #expect(try repo.stashCount() == 0)
    #expect(try repo.read("tracked.txt") == "stashed\n")
  }

  @Test
  func dirtyApplyRequiresExactOneUseConfirmation() async throws {
    let repo = try StashTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("stash-only.txt", "stash\n")
    try repo.git(["add", "stash-only.txt"])
    try repo.git(["stash", "push", "-m", "target"])
    try repo.write("dirty.txt", "dirty\n")
    let entry = try repo.stashEntry()
    let service = Self.service()
    let request = GitStashActionRequest(
      repoRoot: repo.root.path,
      action: .apply,
      selector: entry.ref,
      objectID: entry.objectID,
      operationID: GitOperationID("dirty-apply")
    )

    let refused = await service.perform(request)
    guard case .refused(let missing) = refused else {
      Issue.record("Expected missing confirmation refusal")
      return
    }
    #expect(missing.diagnosticCode == "git_stash_confirmation_required")

    let preflight = try await service.prepare(request)
    let confirmationID = try #require(preflight.confirmationID)
    let applied = await service.perform(request, confirmationID: confirmationID)
    #expect(applied.commandStarted)
    #expect(try repo.read("stash-only.txt") == "stash\n")
    #expect(try repo.read("dirty.txt") == "dirty\n")

    let replayed = await service.perform(request, confirmationID: confirmationID)
    guard case .refused(let replayError) = replayed else {
      Issue.record("Expected replay refusal")
      return
    }
    #expect(replayError.diagnosticCode == "git_stash_confirmation_replayed")

    try repo.git(["reset", "--hard", "HEAD"])
    let popRequest = GitStashActionRequest(
      repoRoot: repo.root.path,
      action: .pop,
      selector: entry.ref,
      objectID: entry.objectID,
      operationID: GitOperationID("dirty-pop")
    )
    let popConfirmation = try #require(try await service.prepare(popRequest).confirmationID)
    let popped = await service.perform(popRequest, confirmationID: popConfirmation)
    #expect(popped.commandStarted)
    #expect(try repo.stashCount() == 0)
    #expect(try repo.read("dirty.txt") == "dirty\n")
  }

  @Test
  func unconfirmedDirtyActionCreatesNoQueuedOperationOwnership() async throws {
    let store = GitRepositoryStore()
    let observer = StashFixedPreflightObserver(
      observation: GitStashPreflightObservation(
        workingTree: GitWorkingTreeSnapshot(statusBuckets: [.unstaged]),
        supportState: .supported,
        stateGeneration: 1
      ))
    let objectID = try GitObjectID(String(repeating: "a", count: 40))
    let service = GitStashMutationService(
      commandRunner: StashRecordingCommandRunner(),
      operationQueue: GitOperationQueue(repositoryStore: store),
      preflightObserver: observer,
      objectResolver: StashFixedObjectResolver(objectID: objectID)
    )

    let result = await service.perform(
      GitStashActionRequest(
        repoRoot: "/repo",
        action: .apply,
        selector: "stash@{0}",
        objectID: objectID,
        operationID: GitOperationID("unconfirmed")
      ))

    #expect(result.commandStarted == false)
    #expect(await store.model(for: "/repo") == nil)
  }

  @Test
  func finalConfirmationPreflightRunsAfterEarlierQueuedWork() async throws {
    let first = GitStashPreflightObservation(
      workingTree: GitWorkingTreeSnapshot(statusBuckets: [.unstaged]),
      supportState: .supported,
      stateGeneration: 1
    )
    let second = GitStashPreflightObservation(
      workingTree: GitWorkingTreeSnapshot(statusBuckets: [.unstaged]),
      supportState: .supported,
      stateGeneration: 2
    )
    let observer = StashSequencedPreflightObserver(observations: [first, second])
    let objectID = try GitObjectID(String(repeating: "a", count: 40))
    let runner = StashRecordingCommandRunner()
    let store = GitRepositoryStore()
    let queue = GitOperationQueue(repositoryStore: store)
    let service = GitStashMutationService(
      commandRunner: runner,
      operationQueue: queue,
      preflightObserver: observer,
      objectResolver: StashFixedObjectResolver(objectID: objectID)
    )
    let request = GitStashActionRequest(
      repoRoot: "/repo",
      action: .apply,
      selector: "stash@{0}",
      objectID: objectID,
      operationID: GitOperationID("after-wait")
    )
    let confirmationID = try #require(try await service.prepare(request).confirmationID)
    let gate = StashAsyncGate()
    let readiness = StashReadiness()

    async let blocker = queue.enqueue(
      GitOperationRequest(
        operationID: GitOperationID("blocker"),
        family: .stash,
        repoRoot: "/repo"
      )
    ) { _ in
      await readiness.signal()
      await gate.wait()
      return GitOperationCompletion()
    }
    await readiness.wait()
    let mutation = Task {
      await service.perform(request, confirmationID: confirmationID)
    }
    try await Self.waitForPendingCount(2, queue: queue)
    #expect(await observer.observationCount == 1)

    await gate.open()
    _ = try await blocker
    let result = await mutation.value

    guard case .refused(let error) = result else {
      Issue.record("Expected stale confirmation refusal")
      return
    }
    #expect(error.diagnosticCode == "git_stash_confirmation_stale")
    #expect(await observer.observationCount == 2)
    #expect(await runner.requests.isEmpty)
    #expect(await queue.pendingOperations(repoRoot: "/repo").isEmpty)
  }

  @Test
  func trackedContentChangeWithSameStatusShapeRejectsConfirmation() async throws {
    let repo = try StashTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("stash-only.txt", "stash\n")
    try repo.git(["add", "stash-only.txt"])
    try repo.git(["stash", "push", "-m", "target"])
    try repo.write("tracked.txt", "dirty-a\n")
    let entry = try repo.stashEntry()
    let service = Self.service()
    let request = GitStashActionRequest(
      repoRoot: repo.root.path,
      action: .apply,
      selector: entry.ref,
      objectID: entry.objectID,
      operationID: GitOperationID("tracked-content-stale")
    )
    let confirmationID = try #require(try await service.prepare(request).confirmationID)
    try repo.write("tracked.txt", "dirty-b\n")

    let result = await service.perform(request, confirmationID: confirmationID)

    guard case .refused(let error) = result else {
      Issue.record("Expected tracked-content confirmation refusal")
      return
    }
    #expect(error.diagnosticCode == "git_stash_confirmation_stale")
    #expect(try repo.fileExists("stash-only.txt") == false)
    #expect(try repo.stashCount() == 1)
  }

  @Test
  func untrackedContentChangeWithSameStatusShapeRejectsConfirmation() async throws {
    let repo = try StashTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("stash-only.txt", "stash\n")
    try repo.git(["add", "stash-only.txt"])
    try repo.git(["stash", "push", "-m", "target"])
    try repo.write("dirty.txt", "dirty-a\n")
    let entry = try repo.stashEntry()
    let service = Self.service()
    let request = GitStashActionRequest(
      repoRoot: repo.root.path,
      action: .pop,
      selector: entry.ref,
      objectID: entry.objectID,
      operationID: GitOperationID("untracked-content-stale")
    )
    let confirmationID = try #require(try await service.prepare(request).confirmationID)
    try repo.write("dirty.txt", "dirty-b\n")

    let result = await service.perform(request, confirmationID: confirmationID)

    guard case .refused(let error) = result else {
      Issue.record("Expected untracked-content confirmation refusal")
      return
    }
    #expect(error.diagnosticCode == "git_stash_confirmation_stale")
    #expect(try repo.fileExists("stash-only.txt") == false)
    #expect(try repo.stashCount() == 1)
  }

  @Test
  func staleSelectorObjectRefusesBeforeMutation() async throws {
    let repo = try StashTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("tracked.txt", "old\n")
    try repo.git(["stash", "push", "-m", "old"])
    let old = try repo.stashEntry()
    try repo.write("tracked.txt", "new\n")
    try repo.git(["stash", "push", "-m", "new"])
    let service = Self.service()

    let result = await service.perform(
      GitStashActionRequest(
        repoRoot: repo.root.path,
        action: .apply,
        selector: "stash@{0}",
        objectID: old.objectID,
        operationID: GitOperationID("stale")
      ))

    guard case .refused(let error) = result else {
      Issue.record("Expected stale selector refusal")
      return
    }
    #expect(error.diagnosticCode == "git_stash_selector_stale")
    #expect(try repo.stashCount() == 2)
    #expect(try repo.statusPorcelain().isEmpty)
  }

  @Test
  func selectorPreflightPreservesFailureClassification() async throws {
    let objectID = try GitObjectID(String(repeating: "a", count: 40))
    let cases: [(GitCapturedDiffError, GitErrorCode, String)] = [
      (.timeout, .timeout, "git_stash_selector_timeout"),
      (.cancelled, .cancelled, "git_stash_selector_cancelled"),
      (.gitUnavailable, .gitUnavailable, "git_unavailable"),
      (.outputBound, .commandFailed, "git_stash_selector_output_bound"),
      (.commandFailure, .commandFailed, "git_stash_selector_failed"),
      (.objectUnavailable, .commandFailed, "git_stash_selector_stale"),
    ]

    for (failure, code, diagnosticCode) in cases {
      let service = GitStashMutationService(
        commandRunner: StashRecordingCommandRunner(),
        operationQueue: GitOperationQueue(),
        preflightObserver: StashFixedPreflightObserver(
          observation: GitStashPreflightObservation(
            workingTree: GitWorkingTreeSnapshot(),
            supportState: .supported,
            stateGeneration: 1
          )),
        objectResolver: StashThrowingObjectResolver(error: failure)
      )

      let result = await service.perform(
        Self.cleanApplyRequest(objectID: objectID, operationID: diagnosticCode))

      guard case .refused(let error) = result else {
        Issue.record("Expected selector preflight refusal for \(diagnosticCode)")
        continue
      }
      #expect(error.code == code)
      #expect(error.diagnosticCode == diagnosticCode)
      #expect(result.refreshDomains.isEmpty)
    }
  }

  @Test
  func dirtyFingerprintReadPreservesFailureClassification() async throws {
    let objectID = try GitObjectID(String(repeating: "a", count: 40))
    let cases: [(GitCommandResult, GitErrorCode, String)] = [
      (
        GitCommandResult(
          stdout: Data(), stderr: Data(), exitCode: 1, commandSummary: "git diff",
          timedOut: true),
        .timeout, "git_stash_preflight_timeout"
      ),
      (
        GitCommandResult(
          stdout: Data(), stderr: Data(), exitCode: 1, commandSummary: "git diff",
          cancelled: true),
        .cancelled, "git_stash_preflight_cancelled"
      ),
      (
        GitCommandResult(
          stdout: Data(), stderr: Data(), exitCode: 127, commandSummary: "git diff",
          didStart: false),
        .gitUnavailable, "git_unavailable"
      ),
      (
        GitCommandResult(
          stdout: Data(), stderr: Data(), exitCode: 0, commandSummary: "git diff",
          stdoutTruncated: true),
        .commandFailed, "git_stash_preflight_output_bound"
      ),
      (
        GitCommandResult(
          stdout: Data(), stderr: Data(), exitCode: 1, commandSummary: "git diff"),
        .commandFailed, "git_stash_preflight_failed"
      ),
    ]

    for (failure, code, diagnosticCode) in cases {
      let runner = StashSequencedCommandRunner(results: [
        GitCommandResult.succeeded(stdout: Data(), stderr: Data()),
        failure,
      ])
      let service = GitStashMutationService(
        commandRunner: runner,
        operationQueue: GitOperationQueue(),
        objectResolver: StashFixedObjectResolver(objectID: objectID)
      )

      let result = await service.perform(
        Self.cleanApplyRequest(objectID: objectID, operationID: diagnosticCode))

      guard case .refused(let error) = result else {
        Issue.record("Expected fingerprint preflight refusal for \(diagnosticCode)")
        continue
      }
      #expect(error.code == code)
      #expect(error.diagnosticCode == diagnosticCode)
      #expect(result.refreshDomains.isEmpty)
    }
  }

  @Test
  func dropAlwaysRequiresConfirmationAndRemovesExactStash() async throws {
    let repo = try StashTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("tracked.txt", "drop\n")
    try repo.git(["stash", "push", "-m", "drop"])
    let entry = try repo.stashEntry()
    let service = Self.service()
    let request = GitStashActionRequest(
      repoRoot: repo.root.path,
      action: .drop,
      selector: entry.ref,
      objectID: entry.objectID,
      operationID: GitOperationID("drop")
    )

    #expect((await service.perform(request)).commandStarted == false)
    let confirmationID = try #require(try await service.prepare(request).confirmationID)
    let result = await service.perform(request, confirmationID: confirmationID)

    #expect(result.commandStarted)
    #expect(try repo.stashCount() == 0)
  }

  @Test
  func popConflictRetainsStashAndExposesConflictTruth() async throws {
    let repo = try StashTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("tracked.txt", "stash side\n")
    try repo.git(["stash", "push", "-m", "conflict"])
    let entry = try repo.stashEntry()
    try repo.write("tracked.txt", "head side\n")
    try repo.git(["add", "tracked.txt"])
    try repo.git(["commit", "-m", "conflicting head"])
    let service = Self.service()

    let result = await service.perform(
      GitStashActionRequest(
        repoRoot: repo.root.path,
        action: .pop,
        selector: entry.ref,
        objectID: entry.objectID,
        operationID: GitOperationID("conflict-pop")
      ))

    guard case .commandStarted(.failed(let error), let domains) = result else {
      Issue.record("Expected command-started conflict")
      return
    }
    #expect(error.diagnosticCode == "git_stash_conflicts")
    #expect(error.message == "Applied with conflicts. The stash was kept.")
    #expect(domains == [.branch, .status, .stash])
    #expect(try repo.stashCount() == 1)
    #expect(try repo.statusPorcelain().contains("UU tracked.txt"))
  }

  @Test
  func commandFailureStillCarriesMandatoryRefresh() async {
    let runner = StashRecordingCommandRunner(
      result: GitCommandResult(
        stdout: Data(),
        stderr: Data("conflict".utf8),
        exitCode: 1,
        commandSummary: "git stash apply repo=repo",
        stderrPreview: "conflict"
      ))
    let service = GitStashMutationService(
      commandRunner: runner,
      operationQueue: GitOperationQueue(),
      preflightObserver: StashFixedPreflightObserver(
        observation: GitStashPreflightObservation(
          workingTree: GitWorkingTreeSnapshot(),
          supportState: .supported,
          stateGeneration: 1
        )),
      objectResolver: StashFixedObjectResolver(
        objectID: try! GitObjectID(String(repeating: "a", count: 40)))
    )
    let objectID = try! GitObjectID(String(repeating: "a", count: 40))

    let result = await service.perform(
      GitStashActionRequest(
        repoRoot: "/repo",
        action: .apply,
        selector: "stash@{0}",
        objectID: objectID,
        operationID: GitOperationID("failed")
      ))

    guard case .commandStarted(.failed(let error), let domains) = result else {
      Issue.record("Expected command-started failure")
      return
    }
    #expect(error.diagnosticCode == "git_stash_failed")
    #expect(domains == [.branch, .status, .stash])
  }

  @Test
  func commandFailureCarriesGitsRedactedReason() async {
    let stderr = "error: could not restore untracked files: token=hunter2"
    let runner = StashRecordingCommandRunner(
      result: GitCommandResult(
        stdout: Data(),
        stderr: Data(stderr.utf8),
        exitCode: 1,
        commandSummary: "git stash apply repo=repo",
        stderrPreview: stderr
      ))
    let objectID = try! GitObjectID(String(repeating: "a", count: 40))
    let service = GitStashMutationService(
      commandRunner: runner,
      operationQueue: GitOperationQueue(),
      preflightObserver: StashFixedPreflightObserver(
        observation: GitStashPreflightObservation(
          workingTree: GitWorkingTreeSnapshot(),
          supportState: .supported,
          stateGeneration: 1
        )),
      objectResolver: StashFixedObjectResolver(objectID: objectID)
    )

    let result = await service.perform(
      Self.cleanApplyRequest(objectID: objectID, operationID: "private-failure"))

    guard case .commandStarted(.failed(let error), _) = result else {
      Issue.record("Expected command-started failure")
      return
    }
    #expect(error.message.hasPrefix("error: could not restore untracked files: token="))
    #expect(!error.message.contains("hunter2"))
    #expect(error.redactedCommandSummary == "git stash apply repo=repo")
  }

  @Test
  func prelaunchFailureHasNoMutationRefreshObligation() async {
    let objectID = try! GitObjectID(String(repeating: "a", count: 40))
    let result = await Self.boundaryService(
      result: GitCommandResult(
        stdout: Data(),
        stderr: Data("unavailable".utf8),
        exitCode: 127,
        commandSummary: "git stash apply repo=repo",
        didStart: false,
        stderrPreview: "unavailable"
      ),
      objectID: objectID
    ).perform(Self.cleanApplyRequest(objectID: objectID, operationID: "prelaunch"))

    guard case .refused(let error) = result else {
      Issue.record("Expected prelaunch refusal")
      return
    }
    #expect(error.code == .gitUnavailable)
    #expect(result.refreshDomains.isEmpty)
  }

  @Test
  func startedExit127RetainsMutationRefreshObligation() async {
    let objectID = try! GitObjectID(String(repeating: "a", count: 40))
    let result = await Self.boundaryService(
      result: GitCommandResult(
        stdout: Data(),
        stderr: Data("exit 127".utf8),
        exitCode: 127,
        commandSummary: "git stash apply repo=repo",
        didStart: true,
        stderrPreview: "exit 127"
      ),
      objectID: objectID
    ).perform(Self.cleanApplyRequest(objectID: objectID, operationID: "started-127"))

    guard case .commandStarted(.failed(let error), let domains) = result else {
      Issue.record("Expected started exit-127 failure")
      return
    }
    #expect(error.code == .gitUnavailable)
    #expect(domains == [.branch, .status, .stash])
  }

  @Test
  func validatedUnstagedRefreshBeginsOnlyAtStartedUpdateRefBoundary() async {
    let cases: [(ValidatedBoundaryMode, Bool)] = [
      (.updatePrelaunchFailure, false),
      (.updateStartedFailure, true),
      (.postUpdateApplyPrelaunchFailure, true),
      (.postUpdateApplyUncertain, true),
    ]

    for (mode, expectsRefresh) in cases {
      let runner = StashValidatedBoundaryRunner(mode: mode)
      let service = GitStashMutationService(
        commandRunner: runner,
        operationQueue: GitOperationQueue(),
        preflightObserver: StashFixedPreflightObserver(
          observation: GitStashPreflightObservation(
            workingTree: GitWorkingTreeSnapshot(statusBuckets: [.unstaged]),
            supportState: .supported,
            stateGeneration: 1
          ))
      )

      let result = await service.create(
        GitStashCreateRequest(
          repoRoot: "/repo",
          target: .validatedUnstaged,
          operationID: GitOperationID("boundary-\(mode)")
        ))

      #expect(result.commandStarted == expectsRefresh)
      #expect(result.refreshDomains == (expectsRefresh ? [.branch, .status, .stash] : []))
      switch result {
      case .refused(let error), .commandStarted(.failed(let error), _), .possiblyDispatched(.failed(let error), _):
        #expect(error.code == .gitUnavailable || error.code == .commandFailed)
      case .commandStarted(.succeeded, _), .possiblyDispatched(.succeeded, _):
        Issue.record("Expected boundary failure for \(mode)")
      }
    }
  }

  @Test
  func cancellationAfterRealProcessStartRetainsRefreshAndReleasesOwnership() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-stash-cancel-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let marker = directory.appendingPathComponent("started")
    let executable = directory.appendingPathComponent("git")
    try Data("#!/bin/sh\ntouch \"\(marker.path)\"\nexec sleep 30\n".utf8)
      .write(to: executable)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o700],
      ofItemAtPath: executable.path
    )
    let objectID = try GitObjectID(String(repeating: "a", count: 40))
    let queue = GitOperationQueue()
    let service = GitStashMutationService(
      commandRunner: GitProcessCommandRunner(gitExecutableURL: executable),
      operationQueue: queue,
      preflightObserver: StashFixedPreflightObserver(
        observation: GitStashPreflightObservation(
          workingTree: GitWorkingTreeSnapshot(),
          supportState: .supported,
          stateGeneration: 1
        )),
      objectResolver: StashFixedObjectResolver(objectID: objectID)
    )

    let task = Task {
      await service.perform(
        Self.cleanApplyRequest(objectID: objectID, operationID: "real-cancel"))
    }
    try await Self.waitForFile(marker)
    task.cancel()
    let result = await task.value

    guard case .commandStarted(.failed(let error), let domains) = result else {
      Issue.record("Expected started cancellation")
      return
    }
    #expect(error.code == .cancelled)
    #expect(domains == [.branch, .status, .stash])
    #expect(await queue.pendingOperations(repoRoot: "/repo").isEmpty)
  }

  private static func service() -> GitStashMutationService {
    let runner = StashSynchronousGitCommandRunner()
    return GitStashMutationService(
      commandRunner: runner,
      operationQueue: GitOperationQueue()
    )
  }

  private static func boundaryService(
    result: GitCommandResult,
    objectID: GitObjectID
  ) -> GitStashMutationService {
    GitStashMutationService(
      commandRunner: StashRecordingCommandRunner(result: result),
      operationQueue: GitOperationQueue(),
      preflightObserver: StashFixedPreflightObserver(
        observation: GitStashPreflightObservation(
          workingTree: GitWorkingTreeSnapshot(),
          supportState: .supported,
          stateGeneration: 1
        )),
      objectResolver: StashFixedObjectResolver(objectID: objectID)
    )
  }

  private static func cleanApplyRequest(
    objectID: GitObjectID,
    operationID: String
  ) -> GitStashActionRequest {
    GitStashActionRequest(
      repoRoot: "/repo",
      action: .apply,
      selector: "stash@{0}",
      objectID: objectID,
      operationID: GitOperationID(operationID)
    )
  }

  private static func verifyTrackedTarget() async throws {
    let repo = try StashTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.installIgnoredFixture()
    try repo.write("tracked.txt", "unstaged\n")
    try repo.write("staged.txt", "staged\n")
    try repo.git(["add", "staged.txt"])
    try repo.write("untracked.txt", "untracked\n")

    let result = await service().create(
      GitStashCreateRequest(
        repoRoot: repo.root.path,
        target: .tracked,
        operationID: GitOperationID("tracked")
      ))

    #expect(result.commandStarted)
    #expect(try repo.statusPorcelain().contains("?? untracked.txt"))
    #expect(try repo.fileExists("ignored.txt"))
    #expect(try repo.cachedNames().isEmpty)
    #expect(try repo.read("tracked.txt") == "initial\n")
  }

  private static func verifyKeepIndexTarget(_ target: GitStashCreateTarget) async throws {
    let repo = try StashTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.installIgnoredFixture()
    try repo.write("tracked.txt", "unstaged\n")
    try repo.write("staged.txt", "staged\n")
    try repo.git(["add", "staged.txt"])
    try repo.write("untracked.txt", "untracked\n")

    let result = await service().create(
      GitStashCreateRequest(
        repoRoot: repo.root.path,
        target: target,
        operationID: GitOperationID(target.rawValue)
      ))

    #expect(result.commandStarted)
    #expect(try repo.cachedNames() == ["staged.txt"])
    #expect(try repo.read("staged.txt") == "staged\n")
    #expect(try repo.read("tracked.txt") == "initial\n")
    #expect(try repo.statusPorcelain().contains("?? untracked.txt"))
    #expect(try repo.fileExists("ignored.txt"))
  }

  private static func verifyIncludeUntrackedTarget() async throws {
    let repo = try StashTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.installIgnoredFixture()
    try repo.write("tracked.txt", "unstaged\n")
    try repo.write("untracked.txt", "untracked\n")

    let result = await service().create(
      GitStashCreateRequest(
        repoRoot: repo.root.path,
        target: .includeUntracked,
        operationID: GitOperationID("include-untracked")
      ))

    #expect(result.commandStarted)
    #expect(try repo.statusPorcelain().isEmpty)
    #expect(try repo.fileExists("untracked.txt") == false)
    #expect(try repo.fileExists("ignored.txt"))
  }

  private static func verifyStagedTarget() async throws {
    let repo = try StashTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.installIgnoredFixture()
    try repo.write("tracked.txt", "unstaged\n")
    try repo.write("staged.txt", "staged\n")
    try repo.git(["add", "staged.txt"])
    try repo.write("untracked.txt", "untracked\n")

    let result = await service().create(
      GitStashCreateRequest(
        repoRoot: repo.root.path,
        target: .staged,
        operationID: GitOperationID("staged")
      ))

    #expect(result.commandStarted)
    #expect(try repo.cachedNames().isEmpty)
    #expect(try repo.fileExists("staged.txt") == false)
    #expect(try repo.read("tracked.txt") == "unstaged\n")
    #expect(try repo.statusPorcelain().contains("?? untracked.txt"))
    #expect(try repo.fileExists("ignored.txt"))
  }

  private static func waitForPendingCount(
    _ count: Int,
    queue: GitOperationQueue,
    timeout: Duration = .seconds(10)
  ) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while await queue.pendingOperations(repoRoot: "/repo").count < count {
      guard clock.now < deadline else {
        throw StashTestFailure(description: "Timed out waiting for queued stash operations.")
      }
      await Task.yield()
    }
  }

  private static func waitForFile(
    _ url: URL,
    timeout: Duration = .seconds(10)
  ) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while !FileManager.default.fileExists(atPath: url.path) {
      guard clock.now < deadline else {
        throw StashTestFailure(description: "Timed out waiting for Git process start.")
      }
      try await Task.sleep(for: .milliseconds(10))
    }
  }
}
