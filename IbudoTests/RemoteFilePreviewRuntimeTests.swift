import Foundation
import IbudoCommands
import IbudoPaneRuntime
import XCTest

@testable import IbudoAppShell
@testable import IbudoCore

@MainActor
final class RemoteFilePreviewRuntimeTests: XCTestCase {
  func testRemoteFailuresNameCapturedSourceAndGiveCauseSpecificGuidance() throws {
    let adapter = FilePreviewRuntimePaneStateAdapter(
      runtimeStore: FilePreviewRuntimeStore(traceRecorder: nil))
    let location = try request().identity.location
    XCTAssertEqual(
      adapter.failureMessage(for: .remoteUnavailable, location: location),
      "This file was opened from book. Reconnect its SSH pane, then retry the preview.")
    XCTAssertEqual(
      adapter.failureMessage(for: .missing, location: location),
      "This file could not be found on book. Check whether it was moved or deleted.")
    XCTAssertEqual(
      adapter.failureMessage(for: .unreadable, location: location),
      "This file could not be read on book. Check its access permissions.")
  }

  func testRemoteReadUsesCapturedLocationAndBoundedBytes() async throws {
    let request = try request()
    var paths: [String] = []
    let runtime = RemoteFilePreviewRuntime(
      capture: { _, _ in
        .init(
          reader: { _, rpc in
            paths.append(rpc.path)
            XCTAssertEqual(rpc.maxBytes, SSHRemoteFilesLimits.maximumReadBytes)
            return .read(
              .init(
                kind: .file, size: 5, offset: 0, text: "hello",
                isBinary: false, hasMore: false, data: Data("hello".utf8),
                revision: String(repeating: "a", count: 64)))
          }, isCurrent: { true })
      }, restoredShellTarget: { _ in nil })
    try runtime.capture(XCTUnwrap(request.identity.location.remote), target: target())
    let result = await runtime.load(request)
    XCTAssertEqual(result.resolution, .text(.complete))
    XCTAssertEqual(paths, ["/project/file.txt"])
    XCTAssertEqual(result.request.identity.location, request.identity.location)
  }

  func testRestoreUnavailableDoesNotCallLocalLoaderOrCapture() async throws {
    let request = try request()
    var captured = false
    let runtime = RemoteFilePreviewRuntime(
      capture: { _, _ in
        captured = true
        throw SSHRemoteFilesError.unavailable
      }, restoredShellTarget: { _ in nil })
    let result = await runtime.load(request)
    XCTAssertEqual(result.resolution, .remoteUnavailable)
    XCTAssertFalse(captured)
    let localResult = await LocalFilePreviewService().load(request)
    XCTAssertEqual(localResult.resolution, .unsupported)
    XCTAssertEqual(localResult.content, .empty)
  }

  func testReopeningSameFileCapturesReplacementHelperSession() async throws {
    let request = try request()
    let location = try XCTUnwrap(request.identity.location.remote)
    var currentSession = "helper"
    var readSessions: [String] = []
    let runtime = RemoteFilePreviewRuntime(
      capture: { _, target in
        let session = try XCTUnwrap(target.remoteCapabilitySessionID)
        return .init(
          reader: { _, _ in
            readSessions.append(session)
            return .read(
              .init(
                kind: .file, size: 2, offset: 0, text: nil, isBinary: false, hasMore: false,
                data: Data("ok".utf8), revision: String(repeating: "a", count: 64)))
          }, isCurrent: { session == currentSession })
      }, restoredShellTarget: { _ in nil })
    try runtime.capture(location, target: target())
    let initial = await runtime.load(request)
    XCTAssertEqual(initial.resolution, .text(.complete))

    currentSession = "reconnected"
    try runtime.capture(location, target: target(sessionID: currentSession))
    let reopened = await runtime.load(request)
    XCTAssertEqual(reopened.resolution, .text(.complete))
    XCTAssertEqual(readSessions, ["helper", "reconnected"])
  }

  func testRestoreAcceptsOnlyShellAtCapturedRoot() async throws {
    let request = try request()
    var captured = false
    let tool = target(source: .nvimPlugin)
    let runtime = RemoteFilePreviewRuntime(
      capture: { _, _ in
        captured = true
        throw SSHRemoteFilesError.unavailable
      }, restoredShellTarget: { _ in tool })
    let result = await runtime.load(request)
    XCTAssertEqual(result.resolution, .remoteUnavailable)
    XCTAssertFalse(captured)
  }

  func testStaleBindingRecoveryRequiresFreshShellAndKeepsLocation() async throws {
    let request = try request()
    var generation = 1
    var captures = 0
    let shell = target()
    let runtime = RemoteFilePreviewRuntime(
      capture: { _, _ in
        captures += 1
        let capturedGeneration = generation
        return .init(
          reader: { _, _ in
            .read(
              .init(
                kind: .file, size: 2, offset: 0, text: nil, isBinary: false, hasMore: false,
                data: Data("ok".utf8), revision: String(repeating: "a", count: 64)))
          }, isCurrent: { capturedGeneration == generation })
      }, restoredShellTarget: { _ in shell })
    let location = try XCTUnwrap(request.identity.location.remote)
    try runtime.capture(location, target: shell)
    generation = 2
    XCTAssertFalse(runtime.isCurrent(location))
    runtime.prepareRecovery(location)
    let result = await runtime.load(request)
    XCTAssertEqual(captures, 2)
    XCTAssertEqual(result.request.identity.location, .remote(location))
  }

  func testClosedLocationCanCaptureNewToolButOpenLocationKeepsOriginalBinding() async throws {
    let request = try request()
    let location = try XCTUnwrap(request.identity.location.remote)
    var captures: [TerminalContextCWDSource] = []
    let runtime = RemoteFilePreviewRuntime(
      capture: { _, target in
        captures.append(target.cwdSource)
        return .init(
          reader: { _, _ in
            .read(
              .init(
                kind: .file, size: 2, offset: 0, text: nil, isBinary: false, hasMore: false,
                data: Data("ok".utf8), revision: String(repeating: "a", count: 64)))
          }, isCurrent: { true })
      }, restoredShellTarget: { _ in nil })
    try runtime.capture(location, target: target())
    runtime.retainLocations([location])
    try runtime.capture(location, target: target(source: .nvimPlugin))
    XCTAssertEqual(captures, [.sshRemote])
    runtime.retainLocations([])
    try runtime.capture(location, target: target(source: .nvimPlugin))
    XCTAssertEqual(captures, [.sshRemote, .nvimPlugin])
    let result = await runtime.load(request)
    XCTAssertEqual(result.resolution, .text(.complete))
  }

  func testOversizedAndTransportFailureAreExplicit() async throws {
    let request = try request(path: "/project/file.png")
    let shell = target()
    let runtime = RemoteFilePreviewRuntime(
      capture: { _, _ in
        .init(
          reader: { _, _ in
            .read(
              .init(
                kind: .file, size: 33 * 1_024 * 1_024, offset: 0, text: nil,
                isBinary: false, hasMore: true, data: Data([0x89, 0x50, 0x4e, 0x47]),
                revision: String(repeating: "a", count: 64)))
          }, isCurrent: { true })
      }, restoredShellTarget: { _ in shell })
    let oversized = await runtime.load(request)
    XCTAssertEqual(
      oversized.resolution, .oversized(byteCount: 33 * 1_024 * 1_024, limit: 32 * 1_024 * 1_024))
    let failed = RemoteFilePreviewRuntime(
      capture: { _, _ in
        .init(reader: { _, _ in throw SSHRemoteFilesError.deadline }, isCurrent: { true })
      }, restoredShellTarget: { _ in shell })
    let failure = await failed.load(request)
    XCTAssertEqual(failure.resolution, .remoteError)
  }

  func testRemoteTextIsCappedAtTwentyThousandLines() async throws {
    let request = try request()
    let shell = target()
    let text = String(repeating: "x\n", count: 25_000)
    let runtime = RemoteFilePreviewRuntime(
      capture: { _, _ in
        .init(
          reader: { _, _ in
            .read(
              .init(
                kind: .file, size: Int64(text.utf8.count), offset: 0, text: text,
                isBinary: false, hasMore: false, data: Data(text.utf8),
                revision: String(repeating: "a", count: 64)))
          }, isCurrent: { true })
      }, restoredShellTarget: { _ in shell })
    let result = await runtime.load(request)
    guard case .text(let content) = result.content else { return XCTFail("Expected text") }
    XCTAssertEqual(content.lines.count, 20_000)
    XCTAssertTrue(content.isLineTruncated)
    XCTAssertEqual(
      result.resolution,
      .text(.truncated(availableBytes: text.utf8.count, totalBytes: text.utf8.count)))
  }

  func testLocalExternalActionsRejectRemoteBeforePathValidation() throws {
    let request = try request()
    let model = FilePreviewRuntimeModel(
      workspaceID: "w", tabID: "t", paneID: "p",
      context: FilePreviewPaneContext(location: request.identity.location),
      loader: { await LocalFilePreviewService().load($0) }, traceRecorder: nil)
    var localCalls = 0
    let actions = FilePreviewExternalActions(
      modelLookup: { _ in model },
      revealInFinder: { _ in
        localCalls += 1
        return true
      },
      openExternally: { _ in
        localCalls += 1
        return true
      },
      pathIsAllowed: { _ in
        localCalls += 1
        return true
      })
    let target = FilePreviewPaneActionTarget(actionID: "file_preview.open_externally", paneID: "p")
    guard case .unavailable = actions.reveal(target), case .unavailable = actions.open(target)
    else {
      return XCTFail("Remote local actions must be unavailable")
    }
    XCTAssertEqual(localCalls, 0)
  }

  func testRemoteViewHidesLocalActionsCommentsAndRenderedMarkdown() throws {
    let context = FilePreviewPaneContext(location: try request().identity.location)
    let pane = PaneContentRecord(
      id: "p", displayIndex: 1, kind: .filePreview,
      filePreviewContext: context, fallbackTitle: "Preview")
    let request = PaneContentRenderRequest(
      paneContentID: pane.id, displayIndex: 1,
      title: "README.md", kind: .filePreview, paneContent: pane, isKeyboardFocused: true)
    let view = FilePreviewPaneView(
      request: request,
      state: .ready(.text(IbudoAppShell.FilePreviewTextContent(text: "# Title"))),
      textPresentationMode: .renderedMarkdown,
      dispatch: { .succeeded(ActionDispatchReceipt(actionID: $0.id)) })
    XCTAssertFalse(view.localFileActionsAvailable)
    XCTAssertFalse(view.sourceCommentsAreEligibleForTesting(mode: .source))
    XCTAssertNil(view.textPresentation.sourceLocation)
    XCTAssertEqual(view.textPresentation.capabilities, [.wrappedSource])
    XCTAssertEqual(view.presentation, .text(title: "README.md", text: "# Title"))
  }

  func testRemoteModelInvalidationClearsReadyContentAndRejectsInflightResult() async throws {
    let request = try request()
    let model = FilePreviewRuntimeModel(
      workspaceID: "w", tabID: "t", paneID: "p",
      context: FilePreviewPaneContext(location: request.identity.location),
      loader: { request in
        FilePreviewRuntimeLoadResult(
          request: request, resolution: .text(.complete),
          metadata: .init(displayName: "file", detectedType: .text),
          content: .text(LocalFilePreviewTextContent(text: "data", totalByteCount: 4)))
      }, traceRecorder: nil)
    await model.load()
    let stale = model.beginLoad()
    model.invalidateRemoteContext()
    XCTAssertEqual(model.content, .empty)
    XCTAssertEqual(model.state, .failed(.remoteUnavailable, try XCTUnwrap(model.currentIdentity)))
    XCTAssertFalse(
      model.apply(
        .init(
          request: stale, resolution: .text(.complete),
          metadata: .init(displayName: "file", detectedType: .text), content: .empty)))
  }

  func testTreeReadReusesCapturedPreviewAndRejectsLocalOrChangedSource() async throws {
    let preview = try request()
    let location = try XCTUnwrap(preview.identity.location.remote)
    let capturedTarget = target()
    let list = try SSHRemoteFilesRequest(
      method: .list, root: location.rootPath, path: location.rootPath)
    var reads = 0
    var current = true
    let runtime = RemoteFilePreviewRuntime(
      capture: { _, _ in
        .init(
          reader: { request, rpc in
            XCTAssertEqual(request.identity.paneID, preview.identity.paneID)
            XCTAssertEqual(rpc.method, .list)
            reads += 1
            return .list([])
          }, isCurrent: { current })
      }, restoredShellTarget: { _ in nil })
    try runtime.capture(location, target: capturedTarget)
    let response = try await runtime.readForTree(
      target: capturedTarget,
      request: list, previewRequest: preview)
    XCTAssertEqual(response, .list([]))
    var local = preview
    local.identity = local.identity.withLocation(try LocalFileLocation(path: location.path))
    for candidate in [local, preview] {
      if candidate == preview { current = false }
      do {
        _ = try await runtime.readForTree(
          target: capturedTarget, request: list, previewRequest: candidate)
        XCTFail("Invalid preview must not authorize listing")
      } catch { XCTAssertEqual(error as? SSHRemoteFilesError, .staleContext) }
    }
    current = true
    do {
      _ = try await runtime.readForTree(
        target: target(source: .nvimPlugin),
        request: list, previewRequest: preview)
      XCTFail("Different source identity must not authorize listing")
    } catch { XCTAssertEqual(error as? SSHRemoteFilesError, .staleContext) }
    XCTAssertEqual(reads, 1)
  }

  func testRecoveryReconcilePreservesUncapturedLoadButRejectsKnownStaleBinding() async throws {
    let request = try request()
    let location = try XCTUnwrap(request.identity.location.remote)
    let remote = RemoteFilePreviewRuntime(
      capture: { _, _ in
        .init(reader: { _, _ in throw SSHRemoteFilesError.staleContext }, isCurrent: { false })
      }, restoredShellTarget: { _ in nil })
    let store = FilePreviewRuntimeStore(
      loader: { await LocalFilePreviewService().load($0) },
      traceRecorder: nil)
    store.remoteRuntime = remote
    let pane = PaneContentRecord(
      id: "p", displayIndex: 1, kind: .filePreview,
      filePreviewContext: .init(location: request.identity.location), fallbackTitle: "Preview")
    let snapshot = FilePreviewRuntimeWorkspaceSnapshot(
      workspaceID: "w",
      tabs: [
        WorkspaceTabRecord(
          id: "t", displayIndex: 1, fallbackTitle: "Tab",
          layoutState: .initial(slotID: "s", paneContentID: "p", now: Date()), paneContents: [pane],
          focusState: WorkspaceTabFocusState(selectedPaneContentID: "p", focusHistory: ["p"]),
          createdAt: Date(), updatedAt: Date())
      ])
    await store.reconcile(workspaces: [snapshot])
    let model = try XCTUnwrap(store.model(for: "p"))
    let recovery = model.beginLoad()
    await store.reconcile(workspaces: [snapshot])
    XCTAssertEqual(model.state, .loading(recovery.identity))
    let ready = FilePreviewRuntimeLoadResult(
      request: recovery, resolution: .text(.complete),
      metadata: .init(displayName: "file", detectedType: .text),
      content: .text(LocalFilePreviewTextContent(text: "ok", totalByteCount: 2)))
    XCTAssertTrue(model.apply(ready))

    try remote.capture(location, target: target())
    let stale = model.beginLoad()
    await store.reconcile(workspaces: [snapshot])
    XCTAssertEqual(model.state, .failed(.remoteUnavailable, try XCTUnwrap(model.currentIdentity)))
    XCTAssertFalse(
      model.apply(
        .init(
          request: stale, resolution: ready.resolution,
          metadata: ready.metadata, content: ready.content)))
  }

  private func request(path: String = "/project/file.txt") throws -> FilePreviewRuntimeLoadRequest {
    let location = try RemoteFileLocation(
      sourcePaneContentID: "ssh",
      launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "book"), rootPath: "/project",
      path: path)
    return FilePreviewRuntimeLoadRequest(
      requestID: "request",
      identity: .init(
        workspaceID: "w", tabID: "t", paneID: "p", location: .remote(location), generation: .initial
      ))
  }

  private func target(
    source: TerminalContextCWDSource = .sshRemote, sessionID: String = "helper"
  ) -> TerminalContextTarget {
    TerminalContextTarget(
      locality: .remote, paneContentID: "ssh", cwdSource: source,
      path: "/project", remoteConnectionGeneration: SSHCapabilityConnectionGeneration(),
      remoteCapabilitySessionID: sessionID, remoteSession: nil, remoteTool: nil,
      registrationGeneration: nil, localToolInstanceID: nil)
  }
}
