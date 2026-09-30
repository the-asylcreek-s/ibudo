import AppKit
import IbudoCore
import IbudoDiffRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapChangesPaneTests {
  func testRendererDeliveryFailureRemainsDegradedWithoutGitRefreshFailure() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo")
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    await harness.waitForAcquisitionCount(1)
    await harness.sessionFactory.waitForSessionCount(1)
    await harness.waitUntil {
      harness.sessionFactory.sessions.first?.renderedDocuments.isEmpty == false
    }
    harness.sessionFactory.sessions[0].failNextRender()
    harness.completeNext(with: harness.snapshot(generation: 1, paths: ["One.swift"]))
    await harness.waitUntil {
      model.presentationState == .degraded
        && model.inlineFailure?.diagnosticCode == "renderer_failed"
    }

    XCTAssertEqual(model.handle.state, .degraded(.rendererFailed))
    XCTAssertEqual(model.inlineFailure?.diagnosticCode, "renderer_failed")
    XCTAssertNil(model.lastSafeDocument)
    XCTAssertEqual(harness.acquisitionFailureCount, 0)
    XCTAssertFalse(
      harness.diagnostics.contains {
        $0.phase == .acquisition && $0.result == .failed
          && $0.diagnosticCode == "git_changes_refresh_failed"
      })
  }

  func testContentTerminationDuringRenderAcceptsRecoveredSnapshotAuthority() async throws {
    let harness = ChangesPaneRuntimeHarness()
    harness.sessionFactory.suspendNextCreatedSessionRender = true
    let model = harness.makeModel(repoRoot: "/captured/repo", selectedFile: "One.swift")
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    await harness.waitForAcquisitionCount(1)
    let snapshot = harness.snapshot(
      generation: 1, paths: ["One.swift"], includeStageAction: true)
    harness.completeNext(with: snapshot)
    await harness.sessionFactory.waitForSessionCount(1)
    let originalSession = try XCTUnwrap(harness.sessionFactory.sessions.first)
    await originalSession.waitUntilRenderSuspends()

    originalSession.terminateContentProcess()
    await harness.sessionFactory.waitForSessionCount(2)
    let recoveredSession = harness.sessionFactory.sessions[1]
    while recoveredSession.renderedDocuments.isEmpty { await Task.yield() }
    originalSession.failSuspendedRender(DiffRendererBridgeError.superseded)
    await harness.waitUntil { model.presentationState == .ready }

    XCTAssertEqual(model.lastSafeDocument?.documentID, snapshot.document.documentID)
    XCTAssertEqual(model.lastSafeDocument?.generation, snapshot.document.generation)
    XCTAssertEqual(
      model.lastSafeDocument?.fileRail?.selectedPath,
      try XCTUnwrap(RepositoryRelativePath("One.swift")))
    XCTAssertNotNil(
      model.fileAction(try XCTUnwrap(snapshot.document.fileRail?.rows[0].stageActionID)))
  }
}

@MainActor
final class ChangesPaneRuntimeSessionFactory: DiffRendererRuntimeSessionCreating {
  private(set) var sessions: [ChangesPaneRuntimeSession] = []
  var suspendNextCreatedSessionRender = false
  var failNextCreatedSessionRender = false

  func makeSession(paneID _: String) -> any DiffRendererRuntimeSession {
    let session = ChangesPaneRuntimeSession()
    if suspendNextCreatedSessionRender {
      suspendNextCreatedSessionRender = false
      session.suspendNextRender()
    }
    if failNextCreatedSessionRender {
      failNextCreatedSessionRender = false
      session.failNextRender()
    }
    sessions.append(session)
    return session
  }

  func waitForSessionCount(_ count: Int) async {
    while sessions.count < count { await Task.yield() }
  }
}

@MainActor
final class ChangesPaneRuntimeSession: DiffRendererRuntimeSession {
  let hostView = NSView()
  var contentProcessTerminationHandler: (@MainActor () -> Void)?
  private(set) var renderedDocuments: [DiffDocument] = []
  private(set) var renderedIdentities: [DiffRendererIdentity] = []
  private(set) var changesPaneUpdates: [DiffDocument] = []
  private(set) var replacedFiles: [DiffFile] = []
  private(set) var activatedFileIDs: [String] = []
  private(set) var restoredHints: [DiffRestoreHints] = []
  private var shouldSuspendRender = false
  private var shouldFailRender = false
  private var shouldFailFileReplacement = false
  private var renderContinuation: CheckedContinuation<Void, Error>?
  private var shouldSuspendChangesPaneUpdate = false
  private var changesPaneUpdateContinuation: CheckedContinuation<Void, Never>?

  func render(_ document: DiffDocument, identity: DiffRendererIdentity) async throws {
    renderedDocuments.append(document)
    renderedIdentities.append(identity)
    if shouldFailRender {
      shouldFailRender = false
      throw DiffRendererBridgeError.unavailableDocument
    }
    if shouldSuspendRender {
      shouldSuspendRender = false
      try await withCheckedThrowingContinuation { renderContinuation = $0 }
    }
  }

  func restore(_ hints: DiffRestoreHints) async throws {
    restoredHints.append(hints)
  }

  func updateChangesPane(_ document: DiffDocument) async throws {
    changesPaneUpdates.append(document)
    if shouldSuspendChangesPaneUpdate {
      shouldSuspendChangesPaneUpdate = false
      await withCheckedContinuation { changesPaneUpdateContinuation = $0 }
    }
  }

  func replaceFile(_ file: DiffFile, in _: DiffDocument) async throws {
    try Task.checkCancellation()
    if shouldFailFileReplacement {
      shouldFailFileReplacement = false
      throw DiffRendererBridgeError.unavailableDocument
    }
    replacedFiles.append(file)
  }

  func activateFile(_ fileID: String) async throws {
    activatedFileIDs.append(fileID)
  }

  func suspendNextRender() { shouldSuspendRender = true }
  func failNextRender() { shouldFailRender = true }
  func failNextFileReplacement() { shouldFailFileReplacement = true }
  func waitUntilRenderSuspends() async {
    while renderContinuation == nil { await Task.yield() }
  }
  func failSuspendedRender(_ error: Error) {
    renderContinuation?.resume(throwing: error)
    renderContinuation = nil
  }
  func resumeSuspendedRender() {
    renderContinuation?.resume()
    renderContinuation = nil
  }
  func suspendNextChangesPaneUpdate() { shouldSuspendChangesPaneUpdate = true }
  func waitUntilChangesPaneUpdateSuspends() async {
    while changesPaneUpdateContinuation == nil { await Task.yield() }
  }
  func resumeChangesPaneUpdate() {
    changesPaneUpdateContinuation?.resume()
    changesPaneUpdateContinuation = nil
  }
  func terminateContentProcess() { contentProcessTerminationHandler?() }
  func setVisible(_: Bool) {}
  func focus() -> DiffRendererFocusOutcome { .focused }
  func release() async {}
}
