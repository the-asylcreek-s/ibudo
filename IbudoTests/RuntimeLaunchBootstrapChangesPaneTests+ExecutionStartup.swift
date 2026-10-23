import IbudoCore
import IbudoServices
import XCTest

@MainActor
extension RuntimeLaunchBootstrapChangesPaneTests {
  func testExecutionStartupWaitsThenAcceptsSharedSuccess() async throws {
    let harness = ChangesPaneRuntimeHarness()
    var starting = true
    let model = harness.makeModel(repoRoot: "/remote/repo", repositoryID: try startupRepository(),
      sharedRefresh: true, isExecutionStarting: { _ in starting })
    defer { model.cancel(); harness.cancelAll() }
    model.setSharedVisibility(true)
    try deliverStartupOutcome(model, harness: harness, diagnostic: "git_execution_unavailable")
    XCTAssertEqual(model.presentationState, .loading)
    XCTAssertNil(model.inlineFailure)
    XCTAssertTrue(model.isWaitingForExecution)
    XCTAssertEqual(harness.acquisitionFailureCount, 0)
    starting = false
    model.prepareSharedAcquisition()
    XCTAssertFalse(model.isWaitingForExecution)
    try deliverStartupOutcome(model, harness: harness, diagnostic: nil)
    try await waitForStartup { harness.acquisitionContinuations.contains { $0 != nil } }
    harness.completeNext(with: harness.snapshot(generation: model.generation, paths: ["One.swift"]))
    try await waitForStartup { model.presentationState == .ready }
    XCTAssertNil(model.inlineFailure)
    XCTAssertFalse(model.isWaitingForExecution)
  }

  func testExecutionStartupStoppedAndRealGitFailuresRemainFailures() throws {
    for diagnostic in ["git_execution_unavailable", "git_status_command_failed"] {
      let harness = ChangesPaneRuntimeHarness()
      var starting = true
      let model = harness.makeModel(repoRoot: "/remote/repo", repositoryID: try startupRepository(),
        sharedRefresh: true, isExecutionStarting: { _ in starting })
      defer { model.cancel(); harness.cancelAll() }
      model.setSharedVisibility(true)
      if diagnostic == "git_execution_unavailable" {
        try deliverStartupOutcome(model, harness: harness, diagnostic: diagnostic)
        XCTAssertTrue(model.isWaitingForExecution)
        starting = false
        model.prepareSharedAcquisition()
      }
      try deliverStartupOutcome(model, harness: harness, diagnostic: diagnostic)
      XCTAssertEqual(model.presentationState, .failure)
      XCTAssertEqual(model.inlineFailure?.diagnosticCode, diagnostic)
      XCTAssertFalse(model.isWaitingForExecution)
    }
  }

  func testExecutionStartupPreservesRetainedContentWhileWaiting() async throws {
    let harness = ChangesPaneRuntimeHarness()
    var starting = false
    let model = harness.makeModel(repoRoot: "/remote/repo", repositoryID: try startupRepository(),
      sharedRefresh: true, isExecutionStarting: { _ in starting })
    defer { model.cancel(); harness.cancelAll() }
    model.setSharedVisibility(true)
    try deliverStartupOutcome(model, harness: harness, diagnostic: nil)
    try await waitForStartup { harness.acquisitionContinuations.contains { $0 != nil } }
    harness.completeNext(with: harness.snapshot(generation: model.generation, paths: ["One.swift"]))
    try await waitForStartup { model.presentationState == .ready }
    let retained = model.lastSafeDocument?.files
    starting = true
    model.prepareSharedAcquisition()
    try deliverStartupOutcome(model, harness: harness, diagnostic: "git_execution_unavailable")
    XCTAssertEqual(model.presentationState, .refreshing)
    XCTAssertEqual(model.lastSafeDocument?.files, retained)
    XCTAssertNil(model.inlineFailure)
    XCTAssertTrue(model.isWaitingForExecution)
    model.cancel()
    XCTAssertFalse(model.isWaitingForExecution)
  }

  func testExecutionStartupDirectUnavailableWaitsWithoutHidingGitFailure() async throws {
    for unavailable in [true, false] {
      let harness = ChangesPaneRuntimeHarness()
      let model = harness.makeModel(repoRoot: "/remote/repo", repositoryID: try startupRepository(),
        isExecutionStarting: { _ in true })
      defer { model.cancel(); harness.cancelAll() }
      harness.failNextRefresh(with: GitContractError(code: unavailable ? .remoteGitUnavailable : .commandFailed,
        diagnosticCode: unavailable ? "git_execution_unavailable" : "git_status_command_failed",
        retrySuitability: .retryable, message: "Fixture failure"))
      model.load()
      await model.refreshTask?.value
      XCTAssertEqual(model.presentationState, unavailable ? .loading : .failure)
      XCTAssertEqual(model.isWaitingForExecution, unavailable)
      if unavailable { XCTAssertNil(model.inlineFailure) }
      else { XCTAssertNotNil(model.inlineFailure) }
    }
  }

  func testExecutionStartupSettlementRejectsLateUnavailableAndResumesOnlyOnce() throws {
    let harness = ChangesPaneRuntimeHarness()
    var starting = true
    let model = harness.makeModel(repoRoot: "/remote/repo", repositoryID: try startupRepository(),
      sharedRefresh: true, isExecutionStarting: { _ in starting })
    defer { model.cancel(); harness.cancelAll() }
    let probe = StartupResumeProbe { model.prepareSharedAcquisition() }
    model.dependencies.sharedRefreshBridge?.bind(probe)
    model.setSharedVisibility(true)
    XCTAssertTrue(model.isWaitingForExecution)
    let demand = try XCTUnwrap(model.sharedRefreshDemand)
    guard case .changesPane(let oldReceipt) = demand.source else { return XCTFail("Missing receipt") }
    starting = false
    model.resumeAfterExecutionStartup()
    model.resumeAfterExecutionStartup()
    XCTAssertEqual(probe.requests, 1)
    XCTAssertFalse(model.isWaitingForExecution)
    try deliverStartupOutcome(model, harness: harness, diagnostic: "git_execution_unavailable", receipt: oldReceipt)
    XCTAssertNil(model.inlineFailure)
    XCTAssertEqual(model.presentationState, .loading)
    starting = true
    model.prepareSharedAcquisition()
    model.setSharedVisibility(false)
    XCTAssertFalse(model.isWaitingForExecution)
  }

  func testDirectExecutionStartupResumesOnceWhenVisibilityWasAssigned() async throws {
    for hideWhileStarting in [false, true] {
      let harness = ChangesPaneRuntimeHarness()
      var starting = true
      let model = harness.makeModel(repoRoot: "/remote/repo", repositoryID: try startupRepository(),
        isExecutionStarting: { _ in starting })
      defer { model.cancel(); harness.cancelAll() }
      model.setSharedVisibility(true)
      XCTAssertTrue(model.isVisible)
      harness.failNextRefresh(with: GitContractError(code: .remoteGitUnavailable,
        diagnosticCode: "git_execution_unavailable", retrySuitability: .retryable, message: "Starting"))
      model.load()
      await model.refreshTask?.value
      XCTAssertTrue(model.isWaitingForExecution)
      if hideWhileStarting {
        model.setSharedVisibility(false)
        XCTAssertFalse(model.isWaitingForExecution)
      }
      starting = false
      harness.failNextRefresh(with: GitContractError(code: .commandFailed,
        diagnosticCode: "git_status_command_failed", retrySuitability: .retryable, message: "Real failure"))
      if hideWhileStarting { model.setSharedVisibility(true) }
      model.resumeAfterExecutionStartup()
      model.resumeAfterExecutionStartup()
      await model.refreshTask?.value
      XCTAssertEqual(harness.refreshedRepoRoots.count, 2)
      XCTAssertEqual(model.presentationState, .failure)
      XCTAssertFalse(model.isWaitingForExecution)
      model.setSharedVisibility(false)
      XCTAssertFalse(model.isVisible)
    }
  }

  private func waitForStartup(_ condition: @MainActor () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while !condition(), ContinuousClock.now < deadline { await Task.yield() }
    guard condition() else { throw NSError(domain: "ExecutionStartupTestTimeout", code: 1) }
  }

  private func startupRepository() throws -> GitRepositoryID {
    let profile = try SSHProfileEditableDraft(displayName: "startup", address: "startup.invalid")
      .makeProfile(createdAt: .distantPast, updatedAt: .distantPast)
    return GitRepositoryID(root: "/remote/repo", endpoint: .ssh(try SSHPaneLaunchIdentity(profile: profile)))
  }

  private func deliverStartupOutcome(_ model: ChangesPaneRuntimeModel,
    harness: ChangesPaneRuntimeHarness, diagnostic: String?, receipt suppliedReceipt: GitChangesPaneRefreshReceipt? = nil) throws {
    let demand = try XCTUnwrap(model.sharedRefreshDemand)
    guard case .changesPane(let receipt) = demand.source else { return XCTFail("Missing receipt") }
    let error = diagnostic.map {
      GitContractError(code: $0 == "git_execution_unavailable" ? .remoteGitUnavailable : .commandFailed,
        diagnosticCode: $0, retrySuitability: .retryable, message: "Fixture failure")
    }
    model.acceptSharedRefresh(GitRepositoryRefreshOutcome(
      request: GitRefreshRequest(repoRoot: "/remote/repo", requestID: GitRequestID("startup-\(model.generation)"),
        refreshGeneration: model.generation),
      snapshot: error == nil ? GitRepositorySnapshot(repositoryID: model.capturedRepositoryID,
        displayName: "remote", workingTree: GitWorkingTreeSnapshot(changedFiles: [GitChangedFile(path: "One.swift")]),
        availability: GitRepositoryAvailability(state: .available)) : nil,
      model: nil, error: error),
      receipt: suppliedReceipt ?? receipt, slices: [.workingTree], trigger: .context)
  }
}

@MainActor
private final class StartupResumeProbe: ChangesPaneSharedRefreshRuntime {
  func reconcileSharedChangesDemands() {}
  var requests = 0
  let prepare: () -> Void
  init(prepare: @escaping () -> Void) { self.prepare = prepare }
  func requestSharedRefresh(for paneID: PaneContentID, trigger: GitRepositoryRefreshTrigger) -> Task<Void, Never>? {
    requests += 1
    prepare()
    return nil
  }
  func prepareForSharedMutation(repositoryID: GitRepositoryID, effect: GitRepositoryRefreshEffect) async -> Set<GitChangesPaneRefreshReceipt> { [] }
  func publishSharedRefresh(_ result: GitCoalescedRefreshResult, receipts: Set<GitRefreshConsumerReceipt>) {}
}
