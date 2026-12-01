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
    let lines = InMemoryTraceLineSink()
    let recorder = RuntimeTraceRecorder(lineSink: lines.enqueue)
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
      traceRecorder: recorder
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
    _ = try parseTraceObject(
      from: lines.lines,
      named: "file.preview.stale_result_discarded"
    )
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
    let store = FilePreviewRuntimeStore(traceRecorder: nil)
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

  private func parseTraceObject(
    from lines: [String],
    named name: String
  ) throws -> [String: Any] {
    guard let line = lines.first(where: { $0.contains("\"name\":\"\(name)\"") }) else {
      throw RuntimeTraceParseError.missingTraceLine(name: name)
    }
    return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
  }

  private enum RuntimeTraceParseError: Error {
    case missingTraceLine(name: String)
  }

  private final class InMemoryTraceLineSink: @unchecked Sendable {
    private(set) var lines: [String] = []

    func enqueue(_ line: String) {
      lines.append(line)
    }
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
