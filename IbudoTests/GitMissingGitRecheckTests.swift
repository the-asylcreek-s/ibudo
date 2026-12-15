import Foundation
import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
final class GitMissingGitRecheckTests: XCTestCase {
  func testMissingGitIsRecheckableAndResolvesOnceGitIsInstalled() async throws {
    let fixture = try Fixture(behavior: .missingGit)
    defer { fixture.model.close() }
    _ = await fixture.model.retargetAndResolve(fixture.target)
    guard case .unavailable(let unavailable) = fixture.model.state else {
      return XCTFail("\(fixture.model.state)")
    }
    XCTAssertEqual(unavailable.reason, .gitUnavailable)
    XCTAssertTrue(fixture.model.showsRecheckableUnavailable)

    await fixture.transport.set(.installed)
    XCTAssertTrue(fixture.model.requestRepositoryRecheck())
    _ = await fixture.model.retargetAndResolve(fixture.target)
    XCTAssertEqual(fixture.model.state.resolvedContext?.repositoryID.root, "/work/repo")
    XCTAssertFalse(fixture.model.showsRecheckableUnavailable)
  }

  func testTransportFailureStaysRemoteGitUnavailableAndIsNotRechecked() async throws {
    let fixture = try Fixture(behavior: .unavailable)
    defer { fixture.model.close() }
    _ = await fixture.model.retargetAndResolve(fixture.target)
    guard case .unavailable(let unavailable) = fixture.model.state else {
      return XCTFail("\(fixture.model.state)")
    }
    XCTAssertEqual(unavailable.reason, .remoteGitUnavailable)
    XCTAssertFalse(fixture.model.showsRecheckableUnavailable)
    XCTAssertFalse(fixture.model.requestRepositoryRecheck())
  }
}

@MainActor
private struct Fixture {
  let transport: DiscoveryTransport
  let model: GitFocusedRepoRuntimeModel
  let target: GitFocusedRepoTarget

  init(behavior: DiscoveryTransport.Behavior) throws {
    let profile = try SSHProfileEditableDraft(
      displayName: "fixture", address: "missing-git.invalid"
    )
    .makeProfile(createdAt: .distantPast, updatedAt: .distantPast)
    let endpoint = GitRepositoryEndpoint.ssh(try SSHPaneLaunchIdentity(profile: profile))
    let context = ResolvedTerminalContextSnapshot(
      workspaceID: "workspace", workspaceTabID: "tab", paneContentID: "pane",
      paneKind: .sshTerminal,
      resolvedAt: Date(), remoteConnectionGeneration: .init(),
      remoteCapabilitySessionID: UUID().uuidString,
      remoteCWD: RemoteLocation(
        authority: "missing-git.invalid", path: "/work/repo", trust: .reported),
      cwdSource: .sshRemote)
    let receipt = try XCTUnwrap(
      GitRemoteExecutionReceipt(endpoint: endpoint, terminalTarget: context.contextTarget))
    let transport = DiscoveryTransport(behavior)
    let store = GitRepositoryStore()
    let runtime = GitRepositoryExecutionRuntime(
      repositoryStore: store, operationQueue: GitOperationQueue(repositoryStore: store),
      captureRemote: { _ in .init(receipt: receipt, transport: transport, isCurrent: { true }) })
    let source = try runtime.remoteSource(for: context)
    let completion = GitOperationCompletion(refreshDomains: [])
    let model = GitFocusedRepoRuntimeModel(
      workspaceID: "workspace", workspaceTabID: "tab", resolver: { _, _ in fatalError() },
      cacheLookup: { await store.model(for: $0) }, refresher: { _ in fatalError() },
      coordinatedRefresh: { _, _, _, _ in .init(accepted: true, diagnosticCode: nil) },
      stageFile: { _ in completion }, unstageFile: { _ in completion },
      stageFiles: { _ in completion }, unstageFiles: { _ in completion },
      stageAll: { _ in completion }, unstageAll: { _ in completion },
      commit: { _ in completion }, traceRecorder: nil, recordActivity: nil)
    model.executionRuntime = runtime
    self.transport = transport
    self.model = model
    target = GitFocusedRepoTarget(
      workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: "pane",
      sourcePaneTitle: "", sourcePaneIndex: 0, localCWD: "/work/repo", cwdSource: .sshRemote,
      terminalProviderGeneration: context.providerGeneration, endpoint: source.1,
      executionID: source.0)
  }
}

private actor DiscoveryTransport: GitRemoteTransporting {
  enum Behavior { case missingGit, unavailable, installed }
  private var behavior: Behavior
  init(_ behavior: Behavior) { self.behavior = behavior }
  func set(_ behavior: Behavior) { self.behavior = behavior }

  func performGit(
    _ request: GitRemoteRequest, receipt: GitRemoteExecutionReceipt, input: Data,
    onStart: @escaping @Sendable () -> Void
  ) async throws -> GitRemoteResponse {
    switch behavior {
    case .missingGit: throw GitRemoteTransportError.missingGit
    case .unavailable: throw GitRemoteTransportError.unavailable
    case .installed:
      let result: [String: Any] = [
        "repositories": [["root": "/work/repo", "token": "repository"]],
        "exitCode": 0, "didStart": false, "timedOut": false, "cancelled": false,
        "stdoutTruncated": false, "stderrTruncated": false,
      ]
      return GitRemoteResponse(
        result: try JSONDecoder().decode(
          GitRemoteResult.self, from: JSONSerialization.data(withJSONObject: result)),
        stdout: Data())
    }
  }
}
