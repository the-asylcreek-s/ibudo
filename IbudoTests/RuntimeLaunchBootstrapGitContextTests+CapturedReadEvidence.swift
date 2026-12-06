import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapGitContextTests {
  func testLatestCommitOpensCapturedPaneFromChangesWithoutHistoryAndRejectsReplacedTarget() async throws {
    let objectID = try GitObjectID(String(repeating: "4", count: 40))
    let commit = GitHistoryEntry(objectID: objectID, authorName: "Author", subject: "Latest")
    let setup = try await makeCapturedStashRuntime(latestCommit: commit)
    defer { try? FileManager.default.removeItem(at: setup.repo) }
    let model = try focusedGitModel(in: setup.runtime)
    XCTAssertEqual(model.selectedPanelTab, .diff)
    XCTAssertTrue(model.nativeHistoryTargets.isEmpty)
    let target = try XCTUnwrap(model.nativeLatestCommitTarget)
    XCTAssertEqual(model.nativeHistoryTarget(id: target.id)?.source, .commit(objectID: objectID))
    let result = await setup.runtime.openServedNativeGitDiff(actionContext: setup.runtime.currentActionContext(),
      targetID: target.id, stash: false)
    guard case .succeeded = result else { return XCTFail("Expected commit pane: \(result)") }
    XCTAssertEqual(setup.runtime.workspaceTabStore.selectedTab?.paneContents
      .first(where: { $0.diffContext != nil })?.diffContext?.capturedSource, .commit(objectID: objectID))
    let replacement = GitHistoryEntry(objectID: try GitObjectID(String(repeating: "5", count: 40)),
      authorName: "Author", subject: "New HEAD")
    let snapshot = try XCTUnwrap(model.state.resolvedContext?.snapshot)
    model.reconcileNativePresentation(with: GitRepositorySnapshot(repositoryID: snapshot.repositoryID,
      displayName: snapshot.displayName, branch: GitBranchSnapshot(latestCommit: replacement),
      availability: snapshot.availability))
    XCTAssertNil(model.nativeHistoryTarget(id: target.id))
    XCTAssertEqual(model.nativeLatestCommitTarget?.source, .commit(objectID: replacement.objectID))
  }

  func testNativeCommitReadRecordsSuccessOnlyAfterExactAcquisition() async throws {
    let probe = CapturedDiffAcquisitionProbe()
    let objectID = try GitObjectID("4040404040404040404040404040404040404040")
    let setup = try await makeCapturedStashRuntime(
      history: [
        GitHistoryEntry(
          objectID: objectID,
          authorName: "Author",
          subject: "Sensitive commit subject"
        )
      ],
      capturedDiffAcquisition: probe.acquire
    )
    defer {
      try? FileManager.default.removeItem(at: setup.repo)
      probe.cancelAll()
    }
    let target = try await presentedHistoryTarget(in: setup.runtime)
    let actionContext = setup.runtime.currentActionContext()

    let result = await setup.runtime.openServedNativeGitDiff(
      actionContext: actionContext,
      targetID: target.id,
      stash: false
    )
    guard case .succeeded = result else {
      return XCTFail("Expected commit pane creation: \(result)")
    }
    XCTAssertEqual(readEvents(in: setup.runtime, actionID: "git.open_commit_diff"), [])

    let render = try renderCapturedPane(in: setup.runtime)
    render()
    try await probe.waitForCount(1)
    XCTAssertEqual(readEvents(in: setup.runtime, actionID: "git.open_commit_diff"), [])
    probe.completeNext(with: probe.snapshot(generation: 1, paths: ["Exact.swift"]))
    let recorded = await waitUntilGitContext {
      self.readEvents(in: setup.runtime, actionID: "git.open_commit_diff").count == 1
    }
    XCTAssertTrue(recorded)
    XCTAssertEqual(
      readEvents(in: setup.runtime, actionID: "git.open_commit_diff").first?.status,
      .succeeded
    )

    _ = render()
    try? await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(readEvents(in: setup.runtime, actionID: "git.open_commit_diff").count, 1)

    // Opening the pane focused it; the next request comes from the terminal's repository again.
    try refocusLastTerminal(in: setup.runtime)
    await setup.runtime.reconcileGitFocusedRepoRuntime()
    let focusedExisting = await setup.runtime.openServedNativeGitDiff(
      actionContext: setup.runtime.currentActionContext(),
      targetID: target.id,
      stash: false
    )
    guard case .succeeded = focusedExisting else {
      return XCTFail("Expected existing commit pane focus: \(focusedExisting)")
    }
    try? await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(probe.requests.count, 1)
    XCTAssertEqual(readEvents(in: setup.runtime, actionID: "git.open_commit_diff").count, 1)
  }

  func testNativeStashReadFailureHasNoSuccessAndKeepsEvidencePrivate() async throws {
    let traceLines = InMemoryTraceLineSink()
    let probe = CapturedDiffAcquisitionProbe()
    let setup = try await makeCapturedStashRuntime(
      realStash: true,
      stashSubject: "sensitive-stash-subject",
      lineSink: traceLines.enqueue,
      capturedDiffAcquisition: probe.acquire
    )
    defer {
      try? FileManager.default.removeItem(at: setup.repo)
      probe.cancelAll()
    }
    let target = try await presentedStashTarget(in: setup.runtime)

    let result = await setup.runtime.openServedNativeGitDiff(
      actionContext: setup.runtime.currentActionContext(),
      targetID: target.id,
      stash: true
    )
    guard case .succeeded = result else {
      return XCTFail("Expected stash pane creation: \(result)")
    }
    XCTAssertEqual(readEvents(in: setup.runtime, actionID: "git.open_stash_diff"), [])

    _ = try renderCapturedPane(in: setup.runtime)()
    try await probe.waitForCount(1)
    probe.failNext(with: .commandFailure)
    let recorded = await waitUntilGitContext {
      self.readEvents(in: setup.runtime, actionID: "git.open_stash_diff").count == 1
    }
    XCTAssertTrue(recorded)
    let events = readEvents(in: setup.runtime, actionID: "git.open_stash_diff")
    XCTAssertEqual(events.map(\.status), [.failed])
    XCTAssertEqual(events.first?.diagnosticCode, "git_captured_diff_command_failed")

    let capturedReadTraceLines = traceLines.lines.filter {
      $0.contains("\"name\":\"git.captured_read.")
    }
    let evidence =
      String(describing: events)
      + capturedReadTraceLines.joined(separator: "\n")
    XCTAssertEqual(capturedReadTraceLines.count, 1)
    XCTAssertTrue(capturedReadTraceLines[0].contains("\"name\":\"git.captured_read.failed\""))
    for forbidden in [
      setup.repo.path,
      target.entry.ref,
      target.entry.objectID.rawValue,
      target.entry.subject,
    ] {
      XCTAssertFalse(evidence.contains(forbidden))
    }
  }

  func testManualCapturedCommitRefreshRecordsFreshPrivateSuccessEvidence() async throws {
    let traceLines = InMemoryTraceLineSink()
    let probe = CapturedDiffAcquisitionProbe()
    let objectID = try GitObjectID("4545454545454545454545454545454545454545")
    let subject = "private commit subject"
    let setup = try await makeCapturedStashRuntime(
      history: [
        GitHistoryEntry(objectID: objectID, authorName: "Private Author", subject: subject)
      ],
      lineSink: traceLines.enqueue,
      capturedDiffAcquisition: probe.acquire
    )
    defer {
      try? FileManager.default.removeItem(at: setup.repo)
      probe.cancelAll()
    }
    let target = try await presentedHistoryTarget(in: setup.runtime)
    guard
      case .succeeded = await setup.runtime.openServedNativeGitDiff(
        actionContext: setup.runtime.currentActionContext(),
        targetID: target.id,
        stash: false
      )
    else {
      return XCTFail("Expected commit pane creation")
    }
    let pane = try XCTUnwrap(
      setup.runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .diff }
    )

    _ = try renderCapturedPane(in: setup.runtime)()
    try await probe.waitForCount(1)
    var request = try XCTUnwrap(probe.requests.last)
    probe.completeNext(
      with: probe.snapshot(generation: request.generation, paths: ["InitialPrivate.swift"])
    )
    let initialRecorded = await waitUntilGitContext {
      self.readEvents(in: setup.runtime, actionID: "git.open_commit_diff").count == 1
    }
    XCTAssertTrue(initialRecorded)

    setup.runtime.diffRuntimeCoordinator.refreshDiffPane(for: pane.id)
    try await probe.waitForCount(2)
    request = try XCTUnwrap(probe.requests.last)
    probe.completeNext(
      with: probe.snapshot(generation: request.generation, paths: ["ManualPrivate.swift"])
    )
    let refreshRecorded = await waitUntilGitContext {
      self.readEvents(in: setup.runtime, actionID: "git.open_commit_diff").count == 2
    }
    XCTAssertTrue(refreshRecorded)

    let events = readEvents(in: setup.runtime, actionID: "git.open_commit_diff")
    XCTAssertEqual(events.map(\.status), [.succeeded, .succeeded])
    XCTAssertEqual(
      events.map { $0.metadata["source_kind"] }, [.string("commit"), .string("commit")])
    XCTAssertNotEqual(events.first?.metadata["request_id"], events.last?.metadata["request_id"])
    let traces = traceLines.lines.filter {
      $0.contains("\"name\":\"git.captured_read.succeeded\"")
    }
    XCTAssertEqual(traces.count, 2)
    XCTAssertTrue(traces.allSatisfy { $0.contains("\"source.kind\":\"commit\"") })
    let evidence = String(describing: events) + traces.joined(separator: "\n")
    for forbidden in [
      setup.repo.path,
      objectID.rawValue,
      target.id,
      subject,
      "Private Author",
      "InitialPrivate.swift",
      "ManualPrivate.swift",
      "private message",
      "private patch",
    ] {
      XCTAssertFalse(evidence.contains(forbidden))
    }
  }

  func testClosingNativeCommitReadRecordsCancelledTraceWithoutFailureActivity() async throws {
    let traceLines = InMemoryTraceLineSink()
    let probe = CapturedDiffAcquisitionProbe()
    let objectID = try GitObjectID("5050505050505050505050505050505050505050")
    let setup = try await makeCapturedStashRuntime(
      history: [GitHistoryEntry(objectID: objectID, authorName: "Author", subject: "Private")],
      lineSink: traceLines.enqueue,
      capturedDiffAcquisition: probe.acquire
    )
    defer {
      try? FileManager.default.removeItem(at: setup.repo)
      probe.cancelAll()
    }
    let target = try await presentedHistoryTarget(in: setup.runtime)

    guard
      case .succeeded = await setup.runtime.openServedNativeGitDiff(
        actionContext: setup.runtime.currentActionContext(),
        targetID: target.id,
        stash: false
      )
    else {
      return XCTFail("Expected commit pane creation")
    }
    _ = try renderCapturedPane(in: setup.runtime)()
    try await probe.waitForCount(1)
    let pane = try XCTUnwrap(
      setup.runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .diff }
    )
    guard
      case .closed = setup.runtime.workspaceTabStore.closePaneContent(
        pane.id,
        in: setup.runtime.workspaceTabStore.selectedTabID
      )
    else {
      return XCTFail("Expected commit pane close")
    }
    setup.runtime.diffRuntimeCoordinator.scheduleReconcile()
    probe.cancelAll()
    let traced = await waitUntilGitContext {
      traceLines.lines.contains {
        $0.contains("\"name\":\"git.captured_read.cancelled\"")
      }
    }
    XCTAssertTrue(traced)
    XCTAssertEqual(readEvents(in: setup.runtime, actionID: "git.open_commit_diff"), [])
  }

  func testCapturedCommitLoadsAndRefreshesAfterSourceTerminalCloses() async throws {
    let probe = CapturedDiffAcquisitionProbe()
    let objectID = try GitObjectID("6060606060606060606060606060606060606060")
    let setup = try await makeCapturedStashRuntime(
      history: [GitHistoryEntry(objectID: objectID, authorName: "Author", subject: "Private")],
      capturedDiffAcquisition: probe.acquire
    )
    defer {
      try? FileManager.default.removeItem(at: setup.repo)
      probe.cancelAll()
    }
    let target = try await presentedHistoryTarget(in: setup.runtime)
    guard
      case .succeeded = await setup.runtime.openServedNativeGitDiff(
        actionContext: setup.runtime.currentActionContext(),
        targetID: target.id,
        stash: false
      )
    else {
      return XCTFail("Expected commit pane creation")
    }
    let diffPane = try XCTUnwrap(
      setup.runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .diff }
    )
    let sourcePaneID = try XCTUnwrap(diffPane.diffContext?.sourcePaneContentID)
    guard
      case .closed = setup.runtime.workspaceTabStore.closePaneContent(
        sourcePaneID,
        in: setup.runtime.workspaceTabStore.selectedTabID
      )
    else {
      return XCTFail("Expected source terminal close")
    }

    let render = try renderCapturedPane(in: setup.runtime)
    _ = render()
    try await probe.waitForCount(1)
    XCTAssertEqual(probe.requests.last?.source, .commit(objectID: objectID))
    let request = try XCTUnwrap(probe.requests.last)
    probe.completeNext(
      with: probe.snapshot(generation: request.generation, paths: ["Closed.swift"])
    )
    let recorded = await waitUntilGitContext {
      self.readEvents(in: setup.runtime, actionID: "git.open_commit_diff").count == 1
    }
    XCTAssertTrue(recorded)
    XCTAssertEqual(
      setup.runtime.workspaceTabStore.selectedTab?.paneContents
        .first { $0.id == diffPane.id }?.diffContext?.capturedSource,
      .commit(objectID: objectID)
    )

    setup.runtime.diffRuntimeCoordinator.refreshDiffPane(for: diffPane.id)
    try await probe.waitForCount(2)
    XCTAssertEqual(
      probe.requests.map(\.source),
      [
        .commit(objectID: objectID),
        .commit(objectID: objectID),
      ])
  }

  func testCapturedCommitLoadsAgainstCapturedRepositoryAfterSourceTerminalCWDChanges()
    async throws
  {
    let probe = CapturedDiffAcquisitionProbe()
    let objectID = try GitObjectID("7070707070707070707070707070707070707070")
    let setup = try await makeCapturedStashRuntime(
      history: [GitHistoryEntry(objectID: objectID, authorName: "Author", subject: "Private")],
      capturedDiffAcquisition: probe.acquire
    )
    let otherRepo = try makeGitRepository()
    defer {
      try? FileManager.default.removeItem(at: setup.repo)
      try? FileManager.default.removeItem(at: otherRepo)
      probe.cancelAll()
    }
    let target = try await presentedHistoryTarget(in: setup.runtime)
    guard
      case .succeeded = await setup.runtime.openServedNativeGitDiff(
        actionContext: setup.runtime.currentActionContext(),
        targetID: target.id,
        stash: false
      )
    else {
      return XCTFail("Expected commit pane creation")
    }
    let tabID = setup.runtime.workspaceTabStore.selectedTabID
    let diffPane = try XCTUnwrap(
      setup.runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .diff }
    )
    let sourcePaneID = try XCTUnwrap(diffPane.diffContext?.sourcePaneContentID)
    let sourcePane = try XCTUnwrap(
      setup.runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.id == sourcePaneID }
    )
    let movedTerminal = PaneContentRecord(
      id: sourcePane.id,
      displayIndex: sourcePane.displayIndex,
      kind: .terminal,
      terminalContext: TerminalPaneContext(requestedCWD: otherRepo.path),
      fallbackTitle: "Terminal"
    )
    guard
      case .replaced = setup.runtime.workspaceTabStore.replacePaneContent(
        sourcePaneID,
        with: movedTerminal,
        in: tabID
      )
    else {
      return XCTFail("Expected source terminal CWD replacement")
    }

    _ = try renderCapturedPane(in: setup.runtime)()
    try await probe.waitForCount(1)
    let request = try XCTUnwrap(probe.requests.last)
    XCTAssertEqual(request.repoRoot, canonicalPath(setup.repo))
    XCTAssertEqual(request.source, .commit(objectID: objectID))
    probe.completeNext(with: probe.snapshot(generation: request.generation, paths: ["Moved.swift"]))
    let recorded = await waitUntilGitContext {
      self.readEvents(in: setup.runtime, actionID: "git.open_commit_diff").count == 1
    }
    XCTAssertTrue(recorded)
    XCTAssertEqual(
      setup.runtime.workspaceTabStore.selectedTab?.paneContents
        .first { $0.id == diffPane.id }?.diffContext?.capturedSource,
      .commit(objectID: objectID)
    )
    setup.runtime.diffRuntimeCoordinator.refreshDiffPane(for: diffPane.id)
    try await probe.waitForCount(2)
    XCTAssertEqual(
      probe.requests.map(\.source),
      [
        .commit(objectID: objectID),
        .commit(objectID: objectID),
      ])
  }

  private func presentedHistoryTarget(
    in runtime: IbudoRuntime
  ) async throws -> GitFocusedRepoHistoryActionTarget {
    XCTAssertEqual(
      runtime.gitFocusedRepoRuntimeStore.selectPanelTab(
        .history,
        context: runtime.currentActionContext()
      ),
      .succeeded
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    let presented = await waitUntilGitContext {
      runtime.gitFocusedRepoRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID)?
        .nativeHistoryTargets.isEmpty == false
    }
    XCTAssertTrue(presented)
    return try XCTUnwrap(try focusedGitModel(in: runtime).nativeHistoryTargets.first)
  }

  private func presentedStashTarget(
    in runtime: IbudoRuntime
  ) async throws -> GitFocusedRepoStashActionTarget {
    XCTAssertEqual(
      runtime.gitFocusedRepoRuntimeStore.selectPanelTab(
        .history,
        context: runtime.currentActionContext()
      ),
      .succeeded
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    let presented = await waitUntilGitContext {
      runtime.gitFocusedRepoRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID)?
        .nativeStashTargets.isEmpty == false
    }
    XCTAssertTrue(presented)
    return try XCTUnwrap(try focusedGitModel(in: runtime).nativeStashTargets.first)
  }

  private func renderCapturedPane(in runtime: IbudoRuntime) throws -> () -> Void {
    let pane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .diff }
    )
    let render = runtime.diffRuntimeCoordinator.paneContentRenderer(claimPaneFocus: { _ in true })
    return {
      _ = render(
        PaneContentRenderRequest(
          workspaceTabID: runtime.workspaceTabStore.selectedTabID,
          paneContentID: pane.id,
          displayIndex: pane.displayIndex,
          title: pane.fallbackTitle,
          kind: .diff,
          paneContent: pane,
          isVisible: true,
          isKeyboardFocused: true
        )
      )
    }
  }

  private func readEvents(
    in runtime: IbudoRuntime,
    actionID: ActionID
  ) -> [ActivityEventDraft] {
    (try? runtime.activityEventStore.recent(limit: 50))?
      .map(\.draft)
      .filter { $0.actionID == actionID } ?? []
  }
}

func makeCapturedStashObjectID(in repository: URL) throws -> GitObjectID {
  let file = repository.appending(path: "Captured.swift")
  try Data("initial\n".utf8).write(to: file)
  try runCapturedGit(["config", "user.email", "tests@ibudo.local"], in: repository)
  try runCapturedGit(["config", "user.name", "Ibudo Tests"], in: repository)
  try runCapturedGit(["add", "Captured.swift"], in: repository)
  try runCapturedGit(["commit", "-m", "initial"], in: repository)
  try Data("stashed\n".utf8).write(to: file)
  try runCapturedGit(["stash", "push", "-m", "captured"], in: repository)
  let output = try capturedGitOutput(["rev-parse", "stash@{0}"], in: repository)
  return try GitObjectID(output.trimmingCharacters(in: .whitespacesAndNewlines))
}

private func capturedGitOutput(_ arguments: [String], in repository: URL) throws -> String {
  let process = Process()
  let output = Pipe()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  process.arguments = ["git"] + arguments
  process.currentDirectoryURL = repository
  process.standardOutput = output
  process.standardError = output
  try process.run()
  process.waitUntilExit()
  let data = output.fileHandleForReading.readDataToEndOfFile()
  guard process.terminationStatus == 0 else {
    throw NSError(
      domain: "RuntimeLaunchBootstrapGitContextTests",
      code: Int(process.terminationStatus),
      userInfo: [NSLocalizedDescriptionKey: String(decoding: data, as: UTF8.self)]
    )
  }
  return String(decoding: data, as: UTF8.self)
}
