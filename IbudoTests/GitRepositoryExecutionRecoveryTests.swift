import Foundation
import IbudoCore
import IbudoServices
import XCTest
@testable import IbudoAppShell

@MainActor
final class GitRepositoryExecutionRecoveryTests: XCTestCase {
  func testClosedSourceRecoversThroughSameProfileInNewPane() async throws {
    let fixture = try RecoveryFixture()
    let original = try await fixture.capture()
    fixture.live = [fixture.context(pane: "replacement")]
    fixture.runtime.retain(tabs: ["tab"], panes: ["changes", "replacement"])
    let recovered = await fixture.runtime.resolveCapturedBundle(for: "changes")
    XCTAssertEqual(recovered?.repositoryID, original.repositoryID)
    XCTAssertEqual(recovered?.receipt?.terminalTarget.paneContentID, "replacement")
    XCTAssertTrue(fixture.runtime.capturedBundle(for: "changes") === recovered)
    XCTAssertFalse(fixture.runtime.isCurrent(original))
  }
  func testRestoredChangesCanBindAfterSSHBecomesAvailableAndRecordsOnlyOneRecovery() async throws {
    let fixture = try RecoveryFixture()
    fixture.live = []
    let context = fixture.changesContext
    XCTAssertNil(fixture.runtime.bindCapturedSource(for: context, paneID: "changes"))
    let unavailable = await fixture.runtime.resolveCapturedBundle(for: "changes")
    XCTAssertNil(unavailable)
    fixture.live = [fixture.context(pane: "replacement")]
    let restored = await fixture.runtime.resolveCapturedBundle(for: "changes")
    XCTAssertEqual(restored?.repositoryID, context.repositoryID)
    XCTAssertEqual(fixture.recoveries, ["replacement"])
    let repeated = await fixture.runtime.resolveCapturedBundle(for: "changes")
    XCTAssertTrue(restored === repeated)
    XCTAssertEqual(fixture.recoveries, ["replacement"])
    fixture.runtime.retain(tabs: [], panes: [])
    let removed = await fixture.runtime.resolveCapturedBundle(for: "changes")
    XCTAssertNil(removed)
  }

  func testMultipleConnectionsRecoverDeterministicallyAndOriginalSourceWinsWhenAvailable() async throws {
    let fixture = try RecoveryFixture()
    let original = try await fixture.capture()
    fixture.live = [fixture.context(pane: "other"), fixture.context(pane: "replacement")]
    let replacement = await fixture.runtime.resolveCapturedBundle(for: "changes")
    XCTAssertEqual(replacement?.receipt?.terminalTarget.paneContentID, "other")
    XCTAssertFalse(fixture.runtime.capturedBundle(for: "changes") === original)
    fixture.live = [fixture.context(pane: "source"), fixture.context(pane: "z-last")]
    let recovered = await fixture.runtime.resolveCapturedBundle(for: "changes")
    XCTAssertEqual(recovered?.receipt?.terminalTarget.paneContentID, "source")
    XCTAssertEqual(fixture.recoveries, ["other", "source"])
  }

  func testRecoveryBindsSavedRepositoryFromUnrelatedShellDirectory() async throws {
    let fixture = try RecoveryFixture()
    _ = try await fixture.capture()
    fixture.live = [fixture.context(pane: "replacement", cwd: "/unrelated")]
    let recovered = await fixture.runtime.resolveCapturedBundle(for: "changes")
    XCTAssertEqual(recovered?.repositoryID, fixture.changesContext.repositoryID)
    let cwd = await fixture.transport.lastDiscoveryCWD
    XCTAssertEqual(cwd, "/work/repo")
  }

  func testChangedProfileAndMissingRepositoryCannotReplaceCapturedExecution() async throws {
    let fixture = try RecoveryFixture()
    let original = try await fixture.capture()
    fixture.live = [fixture.context(pane: "replacement")]
    let otherProfile = try SSHProfileEditableDraft(displayName: "other", address: "recovery.invalid")
      .makeProfile(createdAt: .distantPast, updatedAt: .distantPast)
    fixture.captureEndpoint = .ssh(try SSHPaneLaunchIdentity(profile: otherProfile))
    let differentIdentity = await fixture.runtime.resolveCapturedBundle(for: "changes")
    XCTAssertNil(differentIdentity)
    fixture.captureEndpoint = fixture.endpoint
    fixture.live = [fixture.context(pane: "replacement")]
    await fixture.transport.setRoots(["/work/elsewhere"])
    let missingRepository = await fixture.runtime.resolveCapturedBundle(for: "changes")
    XCTAssertNil(missingRepository)
    XCTAssertTrue(fixture.runtime.capturedBundle(for: "changes") === original)
    XCTAssertTrue(fixture.recoveries.isEmpty)
  }

  func testSharedStatusFromAnotherConnectionUsesSavedRepositoryForReadsOnly() async throws {
    let fixture = try RecoveryFixture()
    let bundle = try await fixture.capture()
    let context = fixture.changesContext
    let deps = ChangesPaneRuntimeDependencies(
      executionIsCurrent: { fixture.runtime.isCurrent($0) },
      operationExecution: { fixture.runtime.operationBundle(for: $0) },
      resolveExecution: { await fixture.runtime.resolveCapturedBundle(for: $0) },
      bindExecution: { pane, _ in fixture.runtime.capturedBundle(for: pane) },
      refreshStatus: { _, _ in throw GitRemoteTransportError.unavailable },
      acquireDiff: { _ in throw GitRemoteTransportError.unavailable },
      mutateFile: { _, _, _ in throw GitRemoteTransportError.unavailable })
      .bindingExecution(for: "changes", context: context)
    let other = fixture.context(pane: "other", cwd: "/elsewhere")
    let receipt = try XCTUnwrap(GitRemoteExecutionReceipt(endpoint: fixture.endpoint,
      terminalTarget: other.contextTarget, repositoryRoot: context.repoRoot))
    let request = GitChangesDiffRequest(repoRoot: context.repoRoot, repositoryID: context.repositoryID,
      paneContentID: "changes", requestID: GitRequestID("metadata"), documentID: "document", generation: 1,
      sourceMode: .workingTree, workingTree: GitWorkingTreeSnapshot(), statusIdentity: GitChangesStatusIdentity("accepted"))
    let read = try XCTUnwrap(deps.bindRefreshExecution?(nil, receipt))
    _ = try await read.acquireDiff(request)
    fixture.runtime.bindOperation(GitOperationID("mutation"), bundle: bundle)
    let mutation = try XCTUnwrap(deps.bindRefreshExecution?(GitOperationID("mutation"), receipt))
    do {
      _ = try await mutation.acquireDiff(request)
      XCTFail("Mutation readback must stay bound to its original execution")
    } catch { XCTAssertEqual(error as? GitRemoteTransportError, .staleContext) }
    let foreign = try XCTUnwrap(GitRemoteExecutionReceipt(endpoint: fixture.endpoint,
      terminalTarget: other.contextTarget, repositoryRoot: "/different"))
    let wrong = try XCTUnwrap(deps.bindRefreshExecution?(nil, foreign))
    do {
      _ = try await wrong.acquireDiff(request)
      XCTFail("Another repository cannot authorize a captured read")
    } catch { XCTAssertEqual(error as? GitRemoteTransportError, .staleContext) }
  }

  func testClosingChangesWhileRootVerificationIsPendingDiscardsRecovery() async throws {
    let fixture = try RecoveryFixture()
    _ = try await fixture.capture()
    fixture.live = [fixture.context(pane: "source", cwd: "/unrelated")]
    await fixture.transport.holdNextDiscovery()
    let task = Task { await fixture.runtime.resolveCapturedBundle(for: "changes") }
    await fixture.transport.waitForHeldDiscovery()
    fixture.runtime.retain(tabs: ["tab"], panes: ["source"])
    await fixture.transport.releaseDiscovery()
    let recovered = await task.value
    XCTAssertNil(recovered)
    XCTAssertNotNil(fixture.runtime.capturedBundle(for: "changes"))
    XCTAssertTrue(fixture.recoveries.isEmpty)
  }

  func testRecoveryDoesNotRetargetInFlightOperation() async throws {
    let fixture = try RecoveryFixture()
    let original = try await fixture.capture()
    fixture.runtime.bindOperation(GitOperationID("in-flight"), bundle: original)
    fixture.live = [fixture.context(pane: "replacement")]
    let recovered = await fixture.runtime.resolveCapturedBundle(for: "changes")
    XCTAssertNotNil(recovered)
    XCTAssertTrue(fixture.runtime.operationBundle(for: GitOperationID("in-flight")) === original)
    XCTAssertFalse(fixture.runtime.isCurrent(original))
  }

}

@MainActor
private final class RecoveryFixture {
  let endpoint: GitRepositoryEndpoint
  let store = GitRepositoryStore()
  let transport = RecoveryTransport()
  var captureEndpoint: GitRepositoryEndpoint?
  var recoveries: [PaneContentID] = []
  var live: [ResolvedTerminalContextSnapshot] = []
  lazy var runtime: GitRepositoryExecutionRuntime = {
    let runtime = GitRepositoryExecutionRuntime(repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store), captureRemote: { [unowned self] context in
        let receipt = try XCTUnwrap(GitRemoteExecutionReceipt(endpoint: captureEndpoint ?? endpoint, terminalTarget: context.contextTarget))
        return .init(receipt: receipt, transport: transport,
          isCurrent: { [unowned self] in live.contains { $0.contextTarget == receipt.terminalTarget } })
      })
    runtime.currentRemoteContext = { [unowned self] pane in live.first { $0.paneContentID == pane } }
    runtime.remoteRecoveryContexts = { [unowned self] _ in live }
    runtime.didRecoverCapturedSource = { [unowned self] _, _, source in recoveries.append(source) }
    return runtime
  }()
  init() throws {
    let profile = try SSHProfileEditableDraft(displayName: "fixture", address: "recovery.invalid")
      .makeProfile(createdAt: .distantPast, updatedAt: .distantPast)
    endpoint = .ssh(try SSHPaneLaunchIdentity(profile: profile))
    live = [context(pane: "source")]
  }
  func context(pane: PaneContentID, cwd: String = "/work") -> ResolvedTerminalContextSnapshot {
    ResolvedTerminalContextSnapshot(workspaceID: "workspace", workspaceTabID: "tab", paneContentID: pane,
      paneKind: .sshTerminal, resolvedAt: Date(), remoteConnectionGeneration: .init(),
      remoteCapabilitySessionID: UUID().uuidString,
      remoteCWD: RemoteLocation(authority: "recovery.invalid", path: cwd, trust: .reported), cwdSource: .sshRemote)
  }
  var changesContext: ChangesPaneContext {
    ChangesPaneContext(repoRoot: "/work/repo", repositoryID: GitRepositoryID(root: "/work/repo", endpoint: endpoint),
      sourceWorkspaceID: "workspace", sourceWorkspaceTabID: "tab", sourcePaneContentID: "source")
  }
  func capture() async throws -> GitRepositoryServiceBundle {
    let context = try XCTUnwrap(live.first)
    let source = try runtime.remoteSource(for: context)
    let target = GitFocusedRepoTarget(workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: context.paneContentID,
      sourcePaneTitle: "", sourcePaneIndex: 0, localCWD: "/work", cwdSource: .sshRemote,
      terminalProviderGeneration: context.providerGeneration, endpoint: source.1, executionID: source.0)
    let execution = try await runtime.resolve(target, requestID: GitRequestID("initial"))
    let bundle = try XCTUnwrap(execution.bundle)
    runtime.capture(bundle, paneID: "changes")
    return bundle
  }
}

private actor RecoveryTransport: GitRemoteTransporting {
  var roots = ["/work/repo"]
  var lastDiscoveryCWD: String?
  var holdNext = false
  var continuation: CheckedContinuation<Void, Never>?
  func holdNextDiscovery() { holdNext = true }
  func waitForHeldDiscovery() async { while continuation == nil { await Task.yield() } }
  func releaseDiscovery() { continuation?.resume(); continuation = nil }
  func setRoots(_ roots: [String]) { self.roots = roots }
  func performGit(_ request: GitRemoteRequest, receipt: GitRemoteExecutionReceipt, input: Data,
    onStart: @escaping @Sendable () -> Void) async throws -> GitRemoteResponse {
    if holdNext {
      holdNext = false
      await withCheckedContinuation { continuation = $0 }
    }
    lastDiscoveryCWD = request.cwd
    let visible = request.cwd == "/work" || request.cwd == "/work/repo" ? roots : []
    let result: [String: Any] = ["repositories": visible.map { ["root": $0, "token": $0] },
      "exitCode": 0, "didStart": false, "timedOut": false, "cancelled": false,
      "stdoutTruncated": false, "stderrTruncated": false]
    return GitRemoteResponse(result: try JSONDecoder().decode(GitRemoteResult.self,
      from: JSONSerialization.data(withJSONObject: result)), stdout: Data())
  }
}
