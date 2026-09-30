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

  func testAmbiguousReplacementDoesNotRebindAndOriginalSourceWinsWhenAvailable() async throws {
    let fixture = try RecoveryFixture()
    let original = try await fixture.capture()
    fixture.live = [fixture.context(pane: "other"), fixture.context(pane: "replacement")]
    let ambiguous = await fixture.runtime.resolveCapturedBundle(for: "changes")
    XCTAssertNil(ambiguous)
    XCTAssertTrue(fixture.runtime.capturedBundle(for: "changes") === original)
    fixture.live.append(fixture.context(pane: "source"))
    let recovered = await fixture.runtime.resolveCapturedBundle(for: "changes")
    XCTAssertEqual(recovered?.receipt?.terminalTarget.paneContentID, "source")
    XCTAssertEqual(fixture.recoveries, ["source"])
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
  func context(pane: PaneContentID) -> ResolvedTerminalContextSnapshot {
    ResolvedTerminalContextSnapshot(workspaceID: "workspace", workspaceTabID: "tab", paneContentID: pane,
      paneKind: .sshTerminal, resolvedAt: Date(), remoteConnectionGeneration: .init(),
      remoteCapabilitySessionID: UUID().uuidString,
      remoteCWD: RemoteLocation(authority: "recovery.invalid", path: "/work", trust: .reported), cwdSource: .sshRemote)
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
  func setRoots(_ roots: [String]) { self.roots = roots }
  func performGit(_ request: GitRemoteRequest, receipt: GitRemoteExecutionReceipt, input: Data,
    onStart: @escaping @Sendable () -> Void) async throws -> GitRemoteResponse {
    let result: [String: Any] = ["repositories": roots.map { ["root": $0, "token": $0] },
      "exitCode": 0, "didStart": false, "timedOut": false, "cancelled": false,
      "stdoutTruncated": false, "stderrTruncated": false]
    return GitRemoteResponse(result: try JSONDecoder().decode(GitRemoteResult.self,
      from: JSONSerialization.data(withJSONObject: result)), stdout: Data())
  }
}
