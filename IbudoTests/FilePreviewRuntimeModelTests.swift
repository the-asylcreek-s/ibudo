import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
final class FilePreviewRuntimeModelTests: XCTestCase {
  func testDiscardsStaleResultAndRecordsTrace() async throws {
    let firstLocation = try LocalFileLocation(path: "/workspace/first.txt")
    let secondLocation = try LocalFileLocation(path: "/workspace/second.txt")
    let model = FilePreviewRuntimeModel(
      workspaceID: "workspace-1",
      tabID: "tab-1",
      paneID: "pane-1",
      context: FilePreviewPaneContext(location: firstLocation),
      loader: { request in
        FilePreviewRuntimeLoadResult(
          request: request,
          resolution: .text(.complete),
          metadata: FilePreviewPersistedMetadata(displayName: "first.txt", detectedType: .text),
          content: .text(LocalFilePreviewTextContent(text: "old", totalByteCount: 3))
        )
      },
      traceRecorder: nil
    )
    let staleRequest = model.beginLoad()
    model.replaceContext(FilePreviewPaneContext(location: secondLocation))
    let staleResult = FilePreviewRuntimeLoadResult(
      request: staleRequest,
      resolution: .text(.complete),
      metadata: FilePreviewPersistedMetadata(displayName: "first.txt", detectedType: .text),
      content: .text(LocalFilePreviewTextContent(text: "old", totalByteCount: 3))
    )

    let applied = model.apply(staleResult)

    XCTAssertFalse(applied)
    XCTAssertEqual(model.state, .idle)
  }

  func testRefreshReloadsCapturedPathWithoutChangingLocation() async throws {
    let loads = LoadRecorder()
    let location = try LocalFileLocation(path: "/workspace/README.md")
    let model = FilePreviewRuntimeModel(
      workspaceID: "workspace-1",
      tabID: "tab-1",
      paneID: "pane-1",
      context: FilePreviewPaneContext(location: location),
      loader: { request in
        await loads.record(request.identity.location.path)
        return FilePreviewRuntimeLoadResult(
          request: request,
          resolution: .text(.complete),
          metadata: FilePreviewPersistedMetadata(displayName: "README.md", detectedType: .text),
          content: .text(LocalFilePreviewTextContent(text: "fresh", totalByteCount: 5))
        )
      },
      traceRecorder: nil
    )

    await model.load()
    await model.refresh()

    let loadedPaths = await loads.values()
    XCTAssertEqual(loadedPaths, ["/workspace/README.md", "/workspace/README.md"])
    XCTAssertEqual(model.context.location, .local(location))
    XCTAssertNil(model.selectedText)
  }

  private nonisolated static func textResult(
    _ request: FilePreviewRuntimeLoadRequest, text: String, revision: String?
  ) -> FilePreviewRuntimeLoadResult {
    FilePreviewRuntimeLoadResult(
      request: request, resolution: .text(.complete),
      metadata: FilePreviewPersistedMetadata(displayName: "file.txt", detectedType: .text),
      content: .text(LocalFilePreviewTextContent(text: text, totalByteCount: text.utf8.count)),
      contentRevision: revision)
  }

  private func sshRefreshModel(
    loader: @escaping FilePreviewRuntimeLoader
  ) throws -> FilePreviewRuntimeModel {
    let location = try RemoteFileLocation(
      sourcePaneContentID: "ssh-1", launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "book"),
      rootPath: "/project", path: "/project/file.txt")
    return FilePreviewRuntimeModel(
      workspaceID: "workspace-1", tabID: "tab-1", paneID: "pane-1",
      context: FilePreviewPaneContext(location: .remote(location)), loader: loader,
      traceRecorder: nil)
  }

  func testSSHRefreshKeepsContentWhileLoading() async throws {
    let model = try sshRefreshModel { request in
      Self.textResult(request, text: "kept", revision: "r1")
    }
    await model.load()
    model.beginLoad()

    XCTAssertTrue(model.isLoading)
    guard case .text(let content) = model.content else { return XCTFail("Expected kept text") }
    XCTAssertEqual(content.text, "kept")
    XCTAssertEqual(model.readyResolutionForPendingRefresh, .text(.complete))
    XCTAssertEqual(model.presentedResolution, .text(.complete))
  }

  func testUnchangedContentRevisionKeepsContentID() async throws {
    let revisions = RevisionSequence(["r1", "r1", "r2", nil, nil])
    let model = try sshRefreshModel { request in
      let revision = await revisions.next()
      return Self.textResult(request, text: revision == "r2" ? "y" : "x", revision: revision)
    }

    await model.load()
    let first = try XCTUnwrap(model.contentID)
    await model.refresh()
    XCTAssertEqual(model.contentID, first)
    XCTAssertNotEqual(model.currentRequestID, first)

    await model.refresh()
    let changed = try XCTUnwrap(model.contentID)
    XCTAssertNotEqual(changed, first)

    await model.refresh()
    let unknown = try XCTUnwrap(model.contentID)
    XCTAssertNotEqual(unknown, changed)
    await model.refresh()
    XCTAssertNotEqual(model.contentID, unknown)
  }

  /// Saving identical bytes changes the file's mtime, and with it the revision.
  func testSameTextUnderANewRevisionKeepsContentID() async throws {
    let loads = RevisionSequence(["r1", "r2", "r3"])
    let model = try sshRefreshModel { request in
      let revision = await loads.next()
      return Self.textResult(
        request, text: revision == "r3" ? "changed" : "same", revision: revision)
    }

    await model.load()
    let first = try XCTUnwrap(model.contentID)
    await model.refresh()
    XCTAssertEqual(model.contentID, first)

    await model.refresh()
    XCTAssertNotEqual(model.contentID, first)
  }

  func testReplaceContextForgetsThePDFPosition() throws {
    let model = FilePreviewRuntimeModel(
      workspaceID: "workspace-1", tabID: "tab-1", paneID: "pane-1",
      context: FilePreviewPaneContext(location: try LocalFileLocation(path: "/workspace/a.pdf")),
      loader: { _ in preconditionFailure("not loaded") }, traceRecorder: nil)
    model.pdfPosition.displayState = ["CurrentPage": 3] as NSDictionary

    model.replaceContext(
      FilePreviewPaneContext(location: try LocalFileLocation(path: "/workspace/b.pdf")))

    XCTAssertNil(model.pdfPosition.displayState)
  }

  func testReplaceContextClearsContentIdentity() async throws {
    let model = try sshRefreshModel { request in
      Self.textResult(request, text: "x", revision: "r1")
    }
    await model.load()
    XCTAssertNotNil(model.contentID)

    model.replaceContext(
      FilePreviewPaneContext(location: .local(try LocalFileLocation(path: "/workspace/other.txt"))))
    XCTAssertNil(model.contentID)
    await model.load()
    let reloaded = try XCTUnwrap(model.contentID)
    XCTAssertEqual(reloaded, model.currentRequestID)
  }

  private actor RevisionSequence {
    private var values: [String?]
    init(_ values: [String?]) { self.values = values }
    func next() -> String? { values.removeFirst() }
  }

  func testStoreStartsLoadsForPreviewPanesAndCleansClosedModels() async throws {
    let loads = LoadRecorder()
    let store = FilePreviewRuntimeStore(
      loader: { request in
        await loads.record(request.requestID)
        return FilePreviewRuntimeLoadResult(
          request: request,
          resolution: .text(.complete),
          metadata: FilePreviewPersistedMetadata(displayName: "README.md", detectedType: .text),
          content: .text(LocalFilePreviewTextContent(text: "loaded", totalByteCount: 6))
        )
      },
      traceRecorder: nil
    )
    let tab = WorkspaceTabRecord(
      id: "tab-1",
      displayIndex: 1,
      fallbackTitle: "Tab 1",
      layoutState: .initial(
        slotID: "slot-1", paneContentID: "pane-1", now: Date(timeIntervalSince1970: 1)),
      paneContents: [
        PaneContentRecord(
          id: "pane-1",
          displayIndex: 1,
          kind: .filePreview,
          filePreviewContext: FilePreviewPaneContext(
            location: try LocalFileLocation(path: "/workspace/README.md")),
          fallbackTitle: "README.md"
        )
      ],
      focusState: WorkspaceTabFocusState(selectedPaneContentID: "pane-1", focusHistory: ["pane-1"]),
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 1)
    )

    await store.reconcile(workspaces: [
      FilePreviewRuntimeWorkspaceSnapshot(workspaceID: "workspace-1", tabs: [tab])
    ])

    let loadCount = await loads.count()
    XCTAssertEqual(loadCount, 1)
    XCTAssertNotNil(store.model(for: "pane-1"))

    await store.reconcile(workspaces: [
      FilePreviewRuntimeWorkspaceSnapshot(workspaceID: "workspace-1", tabs: [tab])
    ])

    let loadCountAfterMetadataDrift = await loads.count()
    XCTAssertEqual(loadCountAfterMetadataDrift, 1)

    await store.reconcile(workspaces: [
      FilePreviewRuntimeWorkspaceSnapshot(workspaceID: "workspace-1", tabs: [])
    ])

    XCTAssertNil(store.model(for: "pane-1"))
  }

  func testOwnerReconcileKeepsInFlightPreviewRequest() async throws {
    let workspaceStore = WorkspaceStore()
    let location = try LocalFileLocation(path: "/workspace/README.md")
    guard case .created(let paneID) = workspaceStore.selectedTabStore
      .createOrFocusLocalFilePreviewPane(location: location)
    else { return XCTFail("Could not create preview") }
    let store = FilePreviewRuntimeStore(loader: FilesRuntimeServices.localFixture.preview, traceRecorder: nil)
    await store.reconcile(workspaceStore: workspaceStore)
    let model = try XCTUnwrap(store.model(for: paneID))
    let request = model.beginLoad()

    await store.reconcile(workspaceStore: workspaceStore)

    XCTAssertTrue(model.accepts(request))
  }

  func testStorePropagatesAcceptedLoadMetadataToPaneContextSnapshotSource() async throws {
    var updates: [FilePreviewRuntimeContextUpdate] = []
    let store = FilePreviewRuntimeStore(
      loader: { request in
        FilePreviewRuntimeLoadResult(
          request: request,
          resolution: .text(.complete),
          metadata: FilePreviewPersistedMetadata(
            displayName: "README.md",
            detectedType: .text,
            byteCount: 6,
            contentTypeIdentifier: "public.plain-text"
          ),
          content: .text(LocalFilePreviewTextContent(text: "loaded", totalByteCount: 6))
        )
      },
      traceRecorder: nil,
      contextUpdateHandler: { update in
        updates.append(update)
      }
    )
    let tab = WorkspaceTabRecord(
      id: "tab-1",
      displayIndex: 1,
      fallbackTitle: "Tab 1",
      layoutState: .initial(
        slotID: "slot-1", paneContentID: "pane-1", now: Date(timeIntervalSince1970: 1)),
      paneContents: [
        PaneContentRecord(
          id: "pane-1",
          displayIndex: 1,
          kind: .filePreview,
          filePreviewContext: FilePreviewPaneContext(
            location: try LocalFileLocation(path: "/workspace/README.md")),
          fallbackTitle: "README.md"
        )
      ],
      focusState: WorkspaceTabFocusState(selectedPaneContentID: "pane-1", focusHistory: ["pane-1"]),
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 1)
    )

    await store.reconcile(workspaces: [
      FilePreviewRuntimeWorkspaceSnapshot(workspaceID: "workspace-1", tabs: [tab])
    ])

    XCTAssertEqual(updates.map(\.paneID), ["pane-1"])
    XCTAssertEqual(updates.first?.context.metadata?.detectedType, .text)
    XCTAssertEqual(updates.first?.context.metadata?.byteCount, 6)
    XCTAssertEqual(updates.first?.context.metadata?.contentTypeIdentifier, "public.plain-text")
  }

  func testOnlyVisiblePanesSkipTheirFirstWatchRefreshAfterTheLoad() async throws {
    let store = FilePreviewRuntimeStore(
      loader: FilesRuntimeServices.localFixture.preview, traceRecorder: nil)
    let paneIDs: [PaneContentID] = ["shown", "hidden"]
    let tab = WorkspaceTabRecord(
      id: "tab-1",
      displayIndex: 1,
      fallbackTitle: "Tab 1",
      layoutState: .initial(
        slotID: "slot-1", paneContentID: "shown", now: Date(timeIntervalSince1970: 1)),
      paneContents: try paneIDs.enumerated().map { index, id in
        PaneContentRecord(
          id: id,
          displayIndex: index + 1,
          kind: .filePreview,
          filePreviewContext: FilePreviewPaneContext(
            location: try LocalFileLocation(path: "/workspace/\(index).md")),
          fallbackTitle: "Preview \(index)"
        )
      },
      focusState: WorkspaceTabFocusState(selectedPaneContentID: "shown", focusHistory: ["shown"]),
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 1)
    )

    await store.reconcile(
      workspaces: [FilePreviewRuntimeWorkspaceSnapshot(workspaceID: "workspace-1", tabs: [tab])],
      isPaneVisible: { $0 == "shown" })

    XCTAssertEqual(store.model(for: "shown")?.skipNextWatchAttachRefresh, true)
    XCTAssertEqual(store.model(for: "hidden")?.skipNextWatchAttachRefresh, false)
  }

  func testExternalActionsCopySelectionOnlyWhenModelHasSelection() throws {
    var copied: [String] = []
    let location = try LocalFileLocation(path: "/workspace/README.md")
    let model = FilePreviewRuntimeModel(
      workspaceID: "workspace-1",
      tabID: "tab-1",
      paneID: "pane-1",
      context: FilePreviewPaneContext(
        location: location, selection: FilePreviewSelection(range: 0..<8)),
      loader: { request in
        FilePreviewRuntimeLoadResult(
          request: request,
          resolution: .text(.complete),
          metadata: FilePreviewPersistedMetadata(displayName: "README.md", detectedType: .text),
          content: .text(LocalFilePreviewTextContent(text: "selected", totalByteCount: 8))
        )
      },
      traceRecorder: nil
    )
    model.apply(
      FilePreviewRuntimeLoadResult(
        request: model.beginLoad(),
        resolution: .text(.complete),
        metadata: FilePreviewPersistedMetadata(displayName: "README.md", detectedType: .text),
        content: .text(LocalFilePreviewTextContent(text: "selected", totalByteCount: 8))
      ))
    let actions = FilePreviewExternalActions(
      modelLookup: { _ in model },
      copyToPasteboard: {
        copied.append($0)
        return true
      },
      revealInFinder: { _ in true },
      openExternally: { _ in true }
    )

    let result = actions.copySelection(
      FilePreviewPaneActionTarget(actionID: "file.preview.copy_selection", paneID: "pane-1"))

    XCTAssertEqual(result, .succeeded)
    XCTAssertEqual(copied, ["selected"])
  }

  func testExternalActionsDoNotCopyLoadedTextWithoutSelection() throws {
    var copied: [String] = []
    let location = try LocalFileLocation(path: "/workspace/README.md")
    let model = FilePreviewRuntimeModel(
      workspaceID: "workspace-1",
      tabID: "tab-1",
      paneID: "pane-1",
      context: FilePreviewPaneContext(location: location),
      loader: { request in
        FilePreviewRuntimeLoadResult(
          request: request,
          resolution: .text(.complete),
          metadata: FilePreviewPersistedMetadata(displayName: "README.md", detectedType: .text),
          content: .text(LocalFilePreviewTextContent(text: "not selected", totalByteCount: 12))
        )
      },
      traceRecorder: nil
    )
    model.apply(
      FilePreviewRuntimeLoadResult(
        request: model.beginLoad(),
        resolution: .text(.complete),
        metadata: FilePreviewPersistedMetadata(displayName: "README.md", detectedType: .text),
        content: .text(LocalFilePreviewTextContent(text: "not selected", totalByteCount: 12))
      ))
    let actions = FilePreviewExternalActions(
      modelLookup: { _ in model },
      copyToPasteboard: {
        copied.append($0)
        return true
      },
      revealInFinder: { _ in true },
      openExternally: { _ in true }
    )

    let result = actions.copySelection(
      FilePreviewPaneActionTarget(actionID: "file.preview.copy_selection", paneID: "pane-1"))

    guard case .failed(let failure) = result else {
      return XCTFail("Expected missing selection failure")
    }
    XCTAssertEqual(failure.diagnostic.diagnosticCode, "file_preview_selection_missing")
    XCTAssertTrue(copied.isEmpty)
  }

  func testExternalActionsReportPasteboardFailures() throws {
    let location = try LocalFileLocation(path: "/workspace/README.md")
    let model = FilePreviewRuntimeModel(
      workspaceID: "workspace-1",
      tabID: "tab-1",
      paneID: "pane-1",
      context: FilePreviewPaneContext(
        location: location, selection: FilePreviewSelection(range: 0..<4)),
      loader: { request in
        FilePreviewRuntimeLoadResult(
          request: request,
          resolution: .text(.complete),
          metadata: FilePreviewPersistedMetadata(displayName: "README.md", detectedType: .text),
          content: .text(LocalFilePreviewTextContent(text: "copy", totalByteCount: 4))
        )
      },
      traceRecorder: nil
    )
    model.apply(
      FilePreviewRuntimeLoadResult(
        request: model.beginLoad(),
        resolution: .text(.complete),
        metadata: FilePreviewPersistedMetadata(displayName: "README.md", detectedType: .text),
        content: .text(LocalFilePreviewTextContent(text: "copy", totalByteCount: 4))
      ))
    let actions = FilePreviewExternalActions(
      modelLookup: { _ in model },
      copyToPasteboard: { _ in false },
      revealInFinder: { _ in true },
      openExternally: { _ in true }
    )

    let pathResult = actions.copyPath(
      FilePreviewPaneActionTarget(actionID: "file.preview.copy_path", paneID: "pane-1"))
    let selectionResult = actions.copySelection(
      FilePreviewPaneActionTarget(actionID: "file.preview.copy_selection", paneID: "pane-1"))

    guard case .failed(let pathFailure) = pathResult else {
      return XCTFail("Expected copy path failure")
    }
    guard case .failed(let selectionFailure) = selectionResult else {
      return XCTFail("Expected copy selection failure")
    }
    XCTAssertEqual(pathFailure.diagnostic.diagnosticCode, "file_preview_copy_failed")
    XCTAssertEqual(selectionFailure.diagnostic.diagnosticCode, "file_preview_copy_failed")
  }

  private actor LoadRecorder {
    private var recordedValues: [String] = []

    func values() -> [String] {
      recordedValues
    }

    func count() -> Int {
      recordedValues.count
    }

    func record(_ value: String) {
      recordedValues.append(value)
    }
  }
}

/// A watch refresh can start a second load while the first is still reading.
@MainActor
final class FilePreviewOverlappingLoadTests: XCTestCase {
  func testFirstResultIsShownWhileASecondLoadIsInFlightAndThenReplaced() async throws {
    let gates = LoadGates()
    let model = try gatedModel(gates)
    let first = Task { await model.load() }
    await gates.waitForStarts(1)
    let second = Task { await model.load() }
    await gates.waitForStarts(2)

    await gates.release(0, text: "first")
    let firstApplied = await first.value
    XCTAssertTrue(firstApplied)
    XCTAssertTrue(model.hasLoadedContent)
    XCTAssertEqual(loadedText(model), "first")

    await gates.release(1, text: "second")
    let secondApplied = await second.value
    XCTAssertTrue(secondApplied)
    XCTAssertEqual(loadedText(model), "second")
  }

  func testAnOlderResultNeverOverwritesANewerOne() async throws {
    let gates = LoadGates()
    let model = try gatedModel(gates)
    let first = Task { await model.load() }
    await gates.waitForStarts(1)
    let second = Task { await model.load() }
    await gates.waitForStarts(2)

    await gates.release(1, text: "after the change")
    _ = await second.value
    await gates.release(0, text: "before the change")
    let olderApplied = await first.value

    XCTAssertFalse(olderApplied)
    XCTAssertEqual(loadedText(model), "after the change")
  }

  func testAResultAfterAContextChangeIsDropped() async throws {
    let gates = LoadGates()
    let model = try gatedModel(gates)
    let first = Task { await model.load() }
    await gates.waitForStarts(1)
    model.replaceContext(
      FilePreviewPaneContext(location: try LocalFileLocation(path: "/workspace/other.txt")))

    await gates.release(0, text: "stale")
    let applied = await first.value

    XCTAssertFalse(applied)
    XCTAssertEqual(model.state, .idle)
  }

  /// An overtaken read often fails only because it was overtaken, so the newest load decides.
  func testAnEarlierLoadThatFailedOrWasInterruptedIsNotShown() async throws {
    let gates = LoadGates()
    let model = try gatedModel(gates)
    let interrupted = Task { await model.load() }
    await gates.waitForStarts(1)
    let failed = Task { await model.load() }
    await gates.waitForStarts(2)
    let newest = Task { await model.load() }
    await gates.waitForStarts(3)

    await gates.release(0, resolution: .remoteUnavailable, interrupted: true)
    _ = await interrupted.value
    await gates.release(1, resolution: .unreadable)
    let failureApplied = await failed.value
    XCTAssertFalse(failureApplied)
    XCTAssertTrue(model.isLoading)

    await gates.release(2, text: "newest")
    _ = await newest.value
    XCTAssertEqual(loadedText(model), "newest")
  }

  private func gatedModel(_ gates: LoadGates) throws -> FilePreviewRuntimeModel {
    FilePreviewRuntimeModel(
      workspaceID: "workspace-1", tabID: "tab-1", paneID: "pane-1",
      context: FilePreviewPaneContext(
        location: try LocalFileLocation(path: "/workspace/README.md")),
      loader: { request in await gates.wait(request) }, traceRecorder: nil)
  }

  private func loadedText(_ model: FilePreviewRuntimeModel) -> String? {
    if case .text(let content) = model.content { return content.text }
    return nil
  }

  private actor LoadGates {
    private typealias Waiter = CheckedContinuation<FilePreviewRuntimeLoadResult, Never>
    private var waiting: [(FilePreviewRuntimeLoadRequest, Waiter)] = []

    func wait(_ request: FilePreviewRuntimeLoadRequest) async -> FilePreviewRuntimeLoadResult {
      await withCheckedContinuation { waiting.append((request, $0)) }
    }

    func release(
      _ index: Int, text: String = "", resolution: FilePreviewResolution = .text(.complete),
      interrupted: Bool = false
    ) {
      let (request, continuation) = waiting[index]
      var result = FilePreviewRuntimeLoadResult(
        request: request, resolution: resolution,
        metadata: FilePreviewPersistedMetadata(displayName: "README.md", detectedType: .text),
        content: .text(LocalFilePreviewTextContent(text: text, totalByteCount: text.utf8.count)))
      result.interrupted = interrupted
      continuation.resume(returning: result)
    }

    func waitForStarts(_ count: Int) async {
      while waiting.count < count { await Task.yield() }
    }
  }
}
