import AppKit
import IbudoCore
import IbudoDiffRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapDiffPaneTests {
  func testRendererDeliveryFailureRemainsDegradedWithoutGitRefreshFailure() async throws {
    let harness = DiffPaneRuntimeHarness()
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
          && $0.diagnosticCode == "git_diff_refresh_failed"
      })
  }
}

@MainActor
final class DiffPaneRuntimeSessionFactory: DiffRendererRuntimeSessionCreating {
  private(set) var sessions: [DiffPaneRuntimeSession] = []
  var suspendNextCreatedSessionRender = false
  var failNextCreatedSessionRender = false

  func makeSession(paneID _: String) -> any DiffRendererRuntimeSession {
    let session = DiffPaneRuntimeSession()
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
final class DiffPaneRuntimeSession: DiffRendererRuntimeSession {
  let hostView = NSView()
  private(set) var renderedDocuments: [DiffDocument] = []
  private(set) var renderedIdentities: [DiffRendererIdentity] = []
  private(set) var diffPaneUpdates: [DiffDocument] = []
  private(set) var replacedFiles: [DiffFile] = []
  private(set) var activatedFileIDs: [String] = []
  private(set) var restoredHints: [DiffRestoreHints] = []
  private var shouldSuspendRender = false
  private var shouldFailRender = false
  private var shouldFailFileReplacement = false
  private var renderContinuation: CheckedContinuation<Void, Error>?
  private var shouldSuspendFileReplacement = false
  private var fileReplacementContinuation: CheckedContinuation<Void, Never>?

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

  func updateDiffPane(_ document: DiffDocument) async throws {
    diffPaneUpdates.append(document)
  }

  func replaceFile(_ file: DiffFile, in _: DiffDocument) async throws {
    if shouldSuspendFileReplacement {
      shouldSuspendFileReplacement = false
      await withCheckedContinuation { fileReplacementContinuation = $0 }
    }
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
  func resumeSuspendedRender() {
    renderContinuation?.resume()
    renderContinuation = nil
  }
  func suspendNextFileReplacement() { shouldSuspendFileReplacement = true }
  func waitUntilFileReplacementSuspends() async {
    while fileReplacementContinuation == nil { await Task.yield() }
  }
  func resumeFileReplacement() {
    fileReplacementContinuation?.resume()
    fileReplacementContinuation = nil
  }
  func setVisible(_: Bool) {}
  func focus() -> DiffRendererFocusOutcome { .focused }
  func release() async {}
}
