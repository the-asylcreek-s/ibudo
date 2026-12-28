import AppKit
import Foundation
import IbudoCommands
import IbudoPaneRuntime
import XCTest

@testable import IbudoAppShell
@testable import IbudoCore

@MainActor
final class RemoteFilePreviewRuntimeTests: XCTestCase {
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
    let localResult = await FilesRuntimeServices.localFixture.preview(request)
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
      loader: { await FilesRuntimeServices.localFixture.preview($0) }, traceRecorder: nil)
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

  private func markdownView(
    location: FilePreviewLocation, allowsViewerPaths: Bool = true
  ) -> FilePreviewPaneView {
    let pane = PaneContentRecord(
      id: "p", displayIndex: 1, kind: .filePreview,
      filePreviewContext: FilePreviewPaneContext(location: location), fallbackTitle: "Preview")
    return FilePreviewPaneView(
      request: PaneContentRenderRequest(
        paneContentID: pane.id, displayIndex: 1,
        title: "README.md", kind: .filePreview, paneContent: pane, isKeyboardFocused: true),
      allowsViewerPaths: allowsViewerPaths,
      state: .ready(.text(IbudoAppShell.FilePreviewTextContent(text: "# Title"))),
      textPresentationMode: .renderedMarkdown,
      dispatch: { .succeeded(ActionDispatchReceipt(actionID: $0.id)) })
  }

  func testRemoteViewRendersMarkdownFromItsOwnHostButHidesLocalActionsAndComments() throws {
    let location = try XCTUnwrap(request(path: "/project/README.md").identity.location)
    let view = markdownView(location: location)
    XCTAssertFalse(view.localFileActionsAvailable)
    XCTAssertFalse(view.sourceCommentsAreEligibleForTesting(mode: .source))
    XCTAssertEqual(
      view.textPresentation.source,
      FilePreviewMarkdownSource(location: location, isOnViewerDisk: false))
    XCTAssertEqual(view.textPresentation.capabilities, [.wrappedSource, .renderedMarkdown])
    XCTAssertEqual(view.presentation, .renderedMarkdown(title: "README.md", text: "# Title"))
  }

  func testRemoteNonMarkdownFileStaysSourceOnly() throws {
    let view = markdownView(location: try request(path: "/project/notes.txt").identity.location)
    XCTAssertEqual(view.textPresentation.capabilities, [.wrappedSource])
    XCTAssertEqual(view.presentation, .text(title: "README.md", text: "# Title"))
  }

  func testOwnerHostedMarkdownIsNotOnTheViewersDisk() throws {
    let location = FilePreviewLocation.local(
      try LocalFileLocation(path: "/project/README.md", rootPath: "/project"))
    let forwarded = markdownView(location: location, allowsViewerPaths: false)
    XCTAssertEqual(
      forwarded.textPresentation.source,
      FilePreviewMarkdownSource(location: location, isOnViewerDisk: false))
    XCTAssertEqual(forwarded.presentation, .renderedMarkdown(title: "README.md", text: "# Title"))

    let own = markdownView(location: location)
    XCTAssertEqual(
      own.textPresentation.source,
      FilePreviewMarkdownSource(location: location, isOnViewerDisk: true))
  }

  func testRemoteModelKeepsReadyContentWhileItsFileCannotBeReached() async throws {
    let request = try request()
    let loaded = LocalFilePreviewContent.text(
      LocalFilePreviewTextContent(text: "data", totalByteCount: 4))
    let metadata = FilePreviewPersistedMetadata(displayName: "file", detectedType: .text)
    let model = FilePreviewRuntimeModel(
      workspaceID: "w", tabID: "t", paneID: "p",
      context: FilePreviewPaneContext(location: request.identity.location),
      loader: { request in
        FilePreviewRuntimeLoadResult(
          request: request, resolution: .text(.complete), metadata: metadata, content: loaded)
      }, traceRecorder: nil)
    await model.load()
    let contentID = model.contentID
    func assertKept(line: UInt = #line) {
      XCTAssertTrue(model.hasLoadedContent, line: line)
      XCTAssertEqual(model.content, loaded, line: line)
      XCTAssertEqual(model.contentID, contentID, line: line)
    }

    let stale = model.beginLoad()
    model.invalidateRemoteContext()
    assertKept()
    XCTAssertFalse(model.refreshFailed, "Only a failed read is marked")
    XCTAssertFalse(
      model.apply(
        .init(
          request: stale, resolution: .text(.complete), metadata: metadata, content: .empty)))
    for resolution in [FilePreviewResolution.remoteError, .remoteUnavailable] {
      let refresh = model.beginLoad()
      XCTAssertFalse(
        model.apply(
          .init(request: refresh, resolution: resolution, metadata: metadata, content: .empty)))
      assertKept()
      XCTAssertTrue(model.refreshFailed)
    }

    let refresh = model.beginLoad()
    XCTAssertTrue(
      model.apply(
        .init(request: refresh, resolution: .missing, metadata: metadata, content: .empty)))
    XCTAssertEqual(model.state, .failed(.missing, try XCTUnwrap(model.currentIdentity)))
    XCTAssertEqual(model.content, .empty)

    model.invalidateRemoteContext()
    XCTAssertEqual(model.state, .failed(.remoteUnavailable, try XCTUnwrap(model.currentIdentity)))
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
      loader: { await FilesRuntimeServices.localFixture.preview($0) },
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
    XCTAssertTrue(model.hasLoadedContent)
    XCTAssertEqual(model.content, ready.content)
    XCTAssertFalse(
      model.apply(
        .init(
          request: stale, resolution: ready.resolution,
          metadata: ready.metadata, content: ready.content)))
  }

  // MARK: - Linked markdown images

  private static let pngData: Data = {
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 3, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    return bitmap.representation(using: .png, properties: [:])!
  }()

  private final class LoaderLog: @unchecked Sendable {
    private let lock = NSLock()
    private var locations: [FilePreviewLocation] = []
    var entries: [FilePreviewLocation] { lock.withLock { locations } }
    func record(_ location: FilePreviewLocation) { lock.withLock { locations.append(location) } }
  }

  @MainActor
  private final class PreviewRefresher {
    var store: FilePreviewRuntimeStore?
    private(set) var refreshed: Bool?
    func refresh() async { refreshed = await store?.refresh(paneID: "preview-1") }
  }

  private struct LinkedImageReads {
    var paths: [String] = []
    var roots: [String] = []
    var requestIDs: [String] = []
  }

  private func linkedImageRuntime(
    data: Data = pngData, reportedSize: Int64? = nil,
    isCurrent: @escaping @MainActor () -> Bool = { true }, cacheRoot: URL, reads: @escaping @MainActor (LinkedImageReads) -> Void
  ) -> RemoteFilePreviewRuntime {
    var recorded = LinkedImageReads()
    return RemoteFilePreviewRuntime(
      capture: { _, _ in
        .init(
          reader: { request, rpc in
            recorded.paths.append(rpc.path)
            recorded.roots.append(rpc.root)
            recorded.requestIDs.append(request.requestID)
            reads(recorded)
            let chunk = data.dropFirst(Int(rpc.offset ?? 0)).prefix(rpc.maxBytes ?? data.count)
            return .read(
              .init(
                kind: .file, size: reportedSize ?? Int64(data.count), offset: rpc.offset ?? 0,
                text: nil, isBinary: true,
                hasMore: Int64(rpc.offset ?? 0) + Int64(chunk.count) < (reportedSize ?? Int64(data.count)),
                data: Data(chunk), revision: String(repeating: "a", count: 64)))
          }, isCurrent: isCurrent)
      }, restoredShellTarget: { _ in nil }, cacheRoot: cacheRoot)
  }

  private func temporaryCacheRoot() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      "ibd402-\(UUID().uuidString)", isDirectory: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    return url
  }

  func testLinkedImageReadsSiblingThroughMarkdownBindingAndRequest() async throws {
    let markdown = try request(path: "/project/docs/readme.md")
    var last = LinkedImageReads()
    let cache = temporaryCacheRoot()
    let runtime = linkedImageRuntime(cacheRoot: cache) { last = $0 }
    try runtime.capture(XCTUnwrap(markdown.identity.location.remote), target: target())

    let image = await runtime.loadLinkedImage(path: "/project/img/a.png", for: markdown)

    XCTAssertEqual(image?.size, NSSize(width: 3, height: 2))
    XCTAssertEqual(last.paths, ["/project/img/a.png"])
    XCTAssertEqual(last.roots, ["/project"])
    XCTAssertEqual(last.requestIDs, ["request"])
    // The temp file behind the image is released as soon as it is decoded.
    let leftovers = try FileManager.default.contentsOfDirectory(atPath: cache.path)
    XCTAssertEqual(leftovers, [])
  }

  func testLinkedImageOutsideRootNeverReads() async throws {
    let markdown = try request(path: "/project/docs/readme.md")
    var reads = 0
    let runtime = linkedImageRuntime(cacheRoot: temporaryCacheRoot()) { _ in reads += 1 }
    try runtime.capture(XCTUnwrap(markdown.identity.location.remote), target: target())

    for path in ["/etc/passwd", "/project/../etc/passwd", "relative.png", "/projectx/a.png"] {
      let image = await runtime.loadLinkedImage(path: path, for: markdown)
      XCTAssertNil(image, path)
    }
    XCTAssertEqual(reads, 0)
  }

  func testLinkedImageNeedsCurrentCapturedBinding() async throws {
    let markdown = try request(path: "/project/docs/readme.md")
    var current = true
    var reads = 0
    let runtime = linkedImageRuntime(isCurrent: { current }, cacheRoot: temporaryCacheRoot()) { _ in
      reads += 1
    }
    let uncaptured = await runtime.loadLinkedImage(path: "/project/a.png", for: markdown)
    XCTAssertNil(uncaptured)

    try runtime.capture(XCTUnwrap(markdown.identity.location.remote), target: target())
    current = false
    let stale = await runtime.loadLinkedImage(path: "/project/a.png", for: markdown)
    XCTAssertNil(stale)
    XCTAssertEqual(reads, 0)
  }

  func testLinkedNonImageReturnsNil() async throws {
    let markdown = try request(path: "/project/docs/readme.md")
    let runtime = linkedImageRuntime(data: Data("not an image".utf8), cacheRoot: temporaryCacheRoot()) {
      _ in
    }
    try runtime.capture(XCTUnwrap(markdown.identity.location.remote), target: target())

    let image = await runtime.loadLinkedImage(path: "/project/docs/notes.txt", for: markdown)
    XCTAssertNil(image)
  }

  func testLinkedImageAboveTheImageLimitIsRefusedAfterTheFirstChunk() async throws {
    let markdown = try request(path: "/project/docs/readme.md")
    var reads = 0
    let cache = temporaryCacheRoot()
    let runtime = linkedImageRuntime(
      reportedSize: Int64(LocalFilePreviewLimits().imageByteLimit) + 1, cacheRoot: cache
    ) { _ in reads += 1 }
    try runtime.capture(XCTUnwrap(markdown.identity.location.remote), target: target())

    let image = await runtime.loadLinkedImage(path: "/project/img/huge.png", for: markdown)

    XCTAssertNil(image)
    XCTAssertEqual(reads, 1)
    // Nothing was written: refused before any temp file was created.
    XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
  }

  // MARK: - Linked images through the store

  private func storeWithPreview(
    location: FilePreviewLocation, remoteRuntime: RemoteFilePreviewRuntime? = nil,
    loader: @escaping FilePreviewRuntimeLoader
  ) async -> FilePreviewRuntimeStore {
    let store = FilePreviewRuntimeStore(loader: loader, traceRecorder: nil)
    store.remoteRuntime = remoteRuntime
    let pane = PaneContentRecord(
      id: "preview-1", displayIndex: 1, kind: .filePreview,
      filePreviewContext: FilePreviewPaneContext(location: location), fallbackTitle: "readme.md")
    let tab = WorkspaceTabRecord(
      id: "tab-1", displayIndex: 1, fallbackTitle: "Tab 1",
      layoutState: .initial(slotID: "slot-1", paneContentID: "preview-1", now: .distantPast),
      paneContents: [pane],
      focusState: WorkspaceTabFocusState(
        selectedPaneContentID: "preview-1", focusHistory: ["preview-1"]),
      createdAt: .distantPast, updatedAt: .distantPast)
    await store.reconcile(workspaces: [
      FilePreviewRuntimeWorkspaceSnapshot(workspaceID: "workspace-1", tabs: [tab])
    ])
    return store
  }

  func testStoreLoadsOwnerLocalLinkedImagesThroughItsLoaderOnlyWhenViewerPathsAreOff() async throws {
    let markdown = try LocalFileLocation(path: "/project/docs/readme.md", rootPath: "/project")
    let imageFile = temporaryCacheRoot().appendingPathComponent("a.png")
    try FileManager.default.createDirectory(
      at: imageFile.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Self.pngData.write(to: imageFile)
    let log = LoaderLog()
    let store = await storeWithPreview(location: .local(markdown)) { request in
      log.record(request.identity.location)
      let isMarkdown = request.identity.location == .local(markdown)
      return FilePreviewRuntimeLoadResult(
        request: request, resolution: isMarkdown ? .text(.complete) : .image(.png),
        metadata: FilePreviewPersistedMetadata(displayName: "x", detectedType: .text),
        content: isMarkdown
          ? .text(LocalFilePreviewTextContent(text: "![a](../a.png)", totalByteCount: 14))
          : .image(.init(url: imageFile, kind: .png)))
    }
    let paneID = PaneContentID("preview-1")

    let viewerPaths = await store.loadLinkedImage(
      path: "/project/a.png", paneID: paneID, allowsViewerPaths: true)
    XCTAssertNil(viewerPaths)
    XCTAssertEqual(log.entries, [.local(markdown)])

    let outside = await store.loadLinkedImage(
      path: "/etc/a.png", paneID: paneID, allowsViewerPaths: false)
    XCTAssertNil(outside)
    XCTAssertEqual(log.entries, [.local(markdown)])

    let image = await store.loadLinkedImage(
      path: "/project/a.png", paneID: paneID, allowsViewerPaths: false)
    XCTAssertEqual(image?.size, NSSize(width: 3, height: 2))
    XCTAssertEqual(
      log.entries,
      [.local(markdown), .local(try LocalFileLocation(path: "/project/a.png", rootPath: "/project"))])
  }

  /// The view asks for each image only once, so one dropped by a refresh would stay missing.
  func testStoreKeepsALinkedImageThatLoadsWhileThePreviewRefreshes() async throws {
    let markdown = try LocalFileLocation(path: "/project/docs/readme.md", rootPath: "/project")
    let imageFile = temporaryCacheRoot().appendingPathComponent("a.png")
    try FileManager.default.createDirectory(
      at: imageFile.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Self.pngData.write(to: imageFile)
    let refresher = PreviewRefresher()
    let store = await storeWithPreview(location: .local(markdown)) { request in
      let isMarkdown = request.identity.location == .local(markdown)
      if !isMarkdown { await refresher.refresh() }
      return FilePreviewRuntimeLoadResult(
        request: request, resolution: isMarkdown ? .text(.complete) : .image(.png),
        metadata: FilePreviewPersistedMetadata(displayName: "x", detectedType: .text),
        content: isMarkdown
          ? .text(LocalFilePreviewTextContent(text: "![a](../a.png)", totalByteCount: 14))
          : .image(.init(url: imageFile, kind: .png)))
    }
    refresher.store = store

    let image = await store.loadLinkedImage(
      path: "/project/a.png", paneID: "preview-1", allowsViewerPaths: false)

    XCTAssertEqual(refresher.refreshed, true)
    XCTAssertEqual(image?.size, NSSize(width: 3, height: 2))
  }

  func testStoreOnlyReadsImageExtensionsSoNothingLargerThanTheImageLimitStreams() async throws {
    let markdown = try request(path: "/project/docs/readme.md")
    let location = try XCTUnwrap(markdown.identity.location.remote)
    let log = LoaderLog()
    var reads = 0
    let remote = linkedImageRuntime(cacheRoot: temporaryCacheRoot()) { _ in reads += 1 }
    try remote.capture(location, target: target())
    let store = await storeWithPreview(
      location: .remote(location), remoteRuntime: remote
    ) { request in
      log.record(request.identity.location)
      return FilePreviewRuntimeLoadResult(
        request: request, resolution: .unreadable,
        metadata: FilePreviewPersistedMetadata(displayName: "x", detectedType: .unsupported),
        content: .empty)
    }
    let owner = await storeWithPreview(
      location: .local(try LocalFileLocation(path: "/project/docs/readme.md", rootPath: "/project"))
    ) { request in
      log.record(request.identity.location)
      return FilePreviewRuntimeLoadResult(
        request: request, resolution: .unreadable,
        metadata: FilePreviewPersistedMetadata(displayName: "x", detectedType: .unsupported),
        content: .empty)
    }
    let readsAfterMarkdown = reads
    let loadsAfterMarkdown = log.entries.count

    // Archives, documents, logs, no extension, and image types the loaders do not cap as images.
    for path in [
      "/project/spec.pdf", "/project/build.zip", "/project/notes.log", "/project/noext",
      "/project/a.webp", "/project/a.svg", "/project/a.png.pdf",
    ] {
      let viaRemote = await store.loadLinkedImage(path: path, paneID: "preview-1", allowsViewerPaths: false)
      let viaOwner = await owner.loadLinkedImage(path: path, paneID: "preview-1", allowsViewerPaths: false)
      XCTAssertNil(viaRemote, path)
      XCTAssertNil(viaOwner, path)
    }

    XCTAssertEqual(reads, readsAfterMarkdown)
    XCTAssertEqual(log.entries.count, loadsAfterMarkdown)
  }

  func testStoreRoutesRemoteLinkedImagesToRemoteRuntimeNotLoader() async throws {
    let markdown = try request(path: "/project/docs/readme.md")
    let location = try XCTUnwrap(markdown.identity.location.remote)
    let log = LoaderLog()
    var paths: [String] = []
    let remote = linkedImageRuntime(cacheRoot: temporaryCacheRoot()) { paths = $0.paths }
    try remote.capture(location, target: target())
    let store = FilePreviewRuntimeStore(
      loader: { request in
        log.record(request.identity.location)
        return FilePreviewRuntimeLoadResult(
          request: request, resolution: .unreadable,
          metadata: FilePreviewPersistedMetadata(displayName: "x", detectedType: .unsupported),
          content: .empty)
      }, traceRecorder: nil)
    store.remoteRuntime = remote
    let pane = PaneContentRecord(
      id: "preview-1", displayIndex: 1, kind: .filePreview,
      filePreviewContext: FilePreviewPaneContext(location: .remote(location)),
      fallbackTitle: "readme.md")
    let tab = WorkspaceTabRecord(
      id: "tab-1", displayIndex: 1, fallbackTitle: "Tab 1",
      layoutState: .initial(slotID: "slot-1", paneContentID: "preview-1", now: .distantPast),
      paneContents: [pane],
      focusState: WorkspaceTabFocusState(
        selectedPaneContentID: "preview-1", focusHistory: ["preview-1"]),
      createdAt: .distantPast, updatedAt: .distantPast)
    await store.reconcile(workspaces: [
      FilePreviewRuntimeWorkspaceSnapshot(workspaceID: "workspace-1", tabs: [tab])
    ])
    let markdownReads = paths.count

    let image = await store.loadLinkedImage(
      path: "/project/img/a.png", paneID: "preview-1", allowsViewerPaths: false)

    XCTAssertNotNil(image)
    XCTAssertEqual(Array(paths.dropFirst(markdownReads)), ["/project/img/a.png"])
    XCTAssertEqual(log.entries, [])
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
      registrationGeneration: nil)
  }
}
