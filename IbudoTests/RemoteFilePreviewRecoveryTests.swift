import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoServices

@MainActor
final class RemoteFilePreviewRecoveryTests: XCTestCase {
  func testRecoveryPreservesSavedRootWithMultipleConnectionsAtUnrelatedCWD() throws {
    let original = try RemoteFileLocation(
      sourcePaneContentID: "closed", launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "book"),
      rootPath: "/saved/project", path: "/saved/project/file.txt")
    let candidates = try ["b", "a"].map { pane -> RemoteFilePreviewRuntime.RecoveryCandidate in
      let location = try XCTUnwrap(original.reconnecting(
        sourcePaneContentID: PaneContentID(pane), launchIdentity: original.launchIdentity,
        rootPath: original.rootPath))
      let target = ResolvedTerminalContextSnapshot(
        workspaceID: "w", workspaceTabID: "t", paneContentID: PaneContentID(pane),
        paneKind: .sshTerminal, resolvedAt: Date(),
        remoteCWD: .init(authority: "book", path: "/unrelated", trust: .reported), cwdSource: .sshRemote).contextTarget
      return .init(location: location, target: target)
    }
    let runtime = RemoteFilePreviewRuntime(capture: { location, _ in
      XCTAssertEqual(location.rootPath, original.rootPath)
      return .init(reader: { _, _ in throw SSHRemoteFilesError.unavailable }, isCurrent: { true })
    }, restoredShellTarget: { _ in nil }, recoveryCandidates: { _ in candidates })
    guard case .matched(let recovered) = runtime.prepareRecovery(original) else {
      return XCTFail("Saved file must recover without a matching shell CWD")
    }
    XCTAssertEqual(recovered.sourcePaneContentID, "a")
    XCTAssertEqual(recovered.rootPath, original.rootPath)
    XCTAssertEqual(recovered.path, original.path)
  }

  func testRecoveryReusesCurrentBindingAndKeepsOldReaderStaleAfterReplacement() async throws {
    let original = try RemoteFileLocation(
      sourcePaneContentID: "closed", launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "book"),
      rootPath: "/home", path: "/home/file.txt")
    let recovered = try XCTUnwrap(
      original.reconnecting(
        sourcePaneContentID: "new", launchIdentity: original.launchIdentity, rootPath: "/home"))
    let target = ResolvedTerminalContextSnapshot(
      workspaceID: "w", workspaceTabID: "t", paneContentID: "new", paneKind: .sshTerminal,
      resolvedAt: Date(), remoteCWD: .init(authority: "book", path: "/home", trust: .reported),
      cwdSource: .sshRemote
    ).contextTarget
    var generation = 1
    var readers: [RemoteFilePreviewRuntime.Reader] = []
    let runtime = RemoteFilePreviewRuntime(
      capture: { _, _ in
        let captured = generation
        let reader: RemoteFilePreviewRuntime.Reader = { _, _ in
          guard captured == generation else { throw SSHRemoteFilesError.staleContext }
          return .read(
            .init(
              kind: .file, size: 0, offset: 0, text: nil, isBinary: false,
              hasMore: false, data: Data(), revision: String(repeating: "a", count: 64)))
        }
        readers.append(reader)
        return .init(reader: reader, isCurrent: { captured == generation })
      }, restoredShellTarget: { _ in nil },
      recoveryCandidates: { _ in [.init(location: recovered, target: target)] })
    try runtime.capture(recovered, target: target)
    _ = runtime.prepareRecovery(original)
    XCTAssertEqual(readers.count, 1)
    generation = 2
    _ = runtime.prepareRecovery(original)
    XCTAssertEqual(readers.count, 2)
    let request = FilePreviewRuntimeLoadRequest(
      requestID: "old",
      identity: .init(
        workspaceID: "w", tabID: "t", paneID: "preview",
        location: .remote(recovered), generation: .initial))
    let rpc = try SSHRemoteFilesRequest(
      method: .read, root: "/home", path: recovered.path,
      offset: 0, maxBytes: 10, encoding: .base64)
    do {
      _ = try await readers[0](request, rpc)
      XCTFail("Old captured reader must retain its rejected source generation")
    } catch { XCTAssertEqual(error as? SSHRemoteFilesError, .staleContext) }
  }

  func testRecoverySelectsMatchingConnectionsAndRejectsStaleAndToolTargets() throws {
    let original = try RemoteFileLocation(
      sourcePaneContentID: "old", launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "book"),
      rootPath: "/home/project", path: "/home/project/file.txt")
    for scenario in ["ambiguous", "stale", "tool", "original"] {
      let first = try XCTUnwrap(
        original.reconnecting(
          sourcePaneContentID: scenario == "original" ? "old" : "new",
          launchIdentity: original.launchIdentity, rootPath: original.rootPath))
      let second = try XCTUnwrap(
        original.reconnecting(
          sourcePaneContentID: "second", launchIdentity: original.launchIdentity, rootPath: original.rootPath)
      )
      let candidates = [first, second].map { location in
        RemoteFilePreviewRuntime.RecoveryCandidate(
          location: location,
          target: ResolvedTerminalContextSnapshot(
            workspaceID: "w", workspaceTabID: "t", paneContentID: location.sourcePaneContentID,
            paneKind: .sshTerminal, resolvedAt: Date(),
            remoteCWD: .init(authority: "book", path: "/home", trust: .reported),
            cwdSource: scenario == "tool" ? .nvimPlugin : .sshRemote
          ).contextTarget)
      }
      let runtime = RemoteFilePreviewRuntime(
        capture: { _, _ in
          .init(
            reader: { _, _ in throw SSHRemoteFilesError.unavailable },
            isCurrent: { scenario != "stale" })
        }, restoredShellTarget: { _ in nil },
        recoveryCandidates: { _ in candidates })
      switch runtime.prepareRecovery(original) {
      case .matched(let location):
        XCTAssertTrue(["original", "ambiguous"].contains(scenario))
        XCTAssertEqual(location.sourcePaneContentID, scenario == "original" ? "old" : "new")
        XCTAssertEqual(location.rootPath, original.rootPath)
      case .unavailable: XCTAssertTrue(["stale", "tool"].contains(scenario))
      }
    }
  }

  func testRetryLoadsTheStreamedSourceAfterOriginalPaneClosed() async throws {
    let launch = SSHPaneLaunchIdentity.testProfile(address: "book")
    let original = try RemoteFileLocation(
      sourcePaneContentID: "closed-ssh", launchIdentity: launch,
      rootPath: "/home/project", path: "/home/project/file.txt", sourceName: "Connection")
    let recovered = try RemoteFileLocation(
      sourcePaneContentID: "new-ssh", launchIdentity: launch,
      rootPath: original.rootPath, path: original.path, sourceName: original.sourceName)
    let target = ResolvedTerminalContextSnapshot(
      workspaceID: "w", workspaceTabID: "t", paneContentID: "new-ssh", paneKind: .sshTerminal,
      resolvedAt: Date(), remoteCWD: .init(authority: "book", path: "/home", trust: .reported),
      cwdSource: .sshRemote
    ).contextTarget
    var updates: [FilePreviewRuntimeContextUpdate] = []
    var readCount = 0
    var isConnected = true
    let store = FilePreviewRuntimeStore(
      loader: { _ in fatalError("Remote recovery must not call local loader") },
      traceRecorder: nil, contextUpdateHandler: { updates.append($0) })
    store.recoveryContextUpdateHandler = { update, expected in
      XCTAssertEqual(expected, .remote(original))
      updates.append(update)
      return true
    }
    store.remoteRuntime = RemoteFilePreviewRuntime(
      capture: { location, target in
        XCTAssertEqual(location, recovered)
        XCTAssertEqual(target.paneContentID, recovered.sourcePaneContentID)
        return .init(
          reader: { request, rpc in
            readCount += 1
            XCTAssertEqual(updates.last?.context.location, .remote(recovered))
            XCTAssertEqual(request.identity.location, .remote(recovered))
            XCTAssertEqual(rpc.root, original.rootPath)
            XCTAssertEqual(rpc.path, original.path)
            return .read(
              .init(
                kind: .file, size: 2, offset: 0, text: nil, isBinary: false, hasMore: false,
                data: Data("ok".utf8), revision: String(repeating: "a", count: 64)))
          }, isCurrent: { isConnected })
      }, restoredShellTarget: { _ in nil },
      recoveryCandidates: { _ in [.init(location: recovered, target: target)] })
    let pane = PaneContentRecord(
      id: "preview", displayIndex: 1, kind: .filePreview,
      filePreviewContext: .init(location: .remote(original)), fallbackTitle: "file.txt")
    let tab = WorkspaceTabRecord(
      id: "t", displayIndex: 1, fallbackTitle: "Tab",
      layoutState: .initial(slotID: "slot", paneContentID: pane.id, now: Date()),
      paneContents: [pane],
      focusState: .init(selectedPaneContentID: pane.id, focusHistory: [pane.id]),
      createdAt: Date(), updatedAt: Date())
    await store.reconcile(workspaces: [.init(workspaceID: "w", tabs: [tab])])
    let oldRequest = try XCTUnwrap(store.model(for: pane.id)).beginLoad()
    updates.removeAll()
    let submitted = await store.refresh(paneID: pane.id)
    XCTAssertTrue(submitted)
    let model = try XCTUnwrap(store.model(for: pane.id))
    XCTAssertEqual(model.context.location, .remote(original))
    XCTAssertEqual(readCount, 0)
    var streamedTab = tab
    streamedTab.paneContents[0].filePreviewContext?.location = .remote(recovered)
    await store.reconcile(workspaces: [.init(workspaceID: "w", tabs: [streamedTab])])
    XCTAssertEqual(model.context.location, .remote(recovered))
    XCTAssertEqual(readCount, 1)
    XCTAssertFalse(
      model.apply(
        .init(
          request: oldRequest, resolution: .text(.complete),
          metadata: .init(displayName: "file.txt", detectedType: .text),
          content: .text(.init(text: "late old source", totalByteCount: 15)))))
    guard case .ready(.text(.complete), _) = model.state else {
      return XCTFail("Retry should read using the freshly authenticated replacement source")
    }

    isConnected = false
    await store.refresh(paneID: pane.id)
    XCTAssertFalse(model.refreshFailed, "Nobody asked for that refresh")
    await store.refresh(paneID: pane.id, isUserAction: true)
    XCTAssertTrue(model.refreshFailed)
    XCTAssertTrue(model.hasLoadedContent)
  }

  func testProductionRecoveryCompareAndSwapRejectsChangedOrClosedPreview() async throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }), copyToPasteboard: { _ in })
    let store = runtime.selectedWorkspaceTabStore
    let tab = try XCTUnwrap(store.selectedTab)
    let pane = try XCTUnwrap(tab.paneContents.first)
    let original = try RemoteFileLocation(
      sourcePaneContentID: "old", launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "book"),
      rootPath: "/home/project", path: "/home/project/file.txt")
    let recovered = try XCTUnwrap(
      original.reconnecting(
        sourcePaneContentID: "new", launchIdentity: original.launchIdentity, rootPath: "/home"))
    var preview = PaneContentRecord(
      id: pane.id, displayIndex: pane.displayIndex, kind: .filePreview,
      filePreviewContext: .init(location: .remote(original)), fallbackTitle: "file.txt")
    _ = store.replacePaneContent(pane.id, with: preview, in: tab.id)
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: store, bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    let surfacePaneID = try XCTUnwrap(surface.controller.focusedPaneId)
    let surfaceTabID = try XCTUnwrap(surface.controller.tabs(inPane: surfacePaneID).first?.id)
    let update = FilePreviewRuntimeContextUpdate(
      workspaceID: runtime.workspaceStore.selectedWorkspaceID, tabID: tab.id, paneID: pane.id,
      context: .init(location: .remote(recovered)))
    let commands = ServerSessionCommands()
    runtime.sessionCommandsForTesting = commands
    let channel = RecordingCommandChannel.attach(to: commands)
    let apply = runtime.filePreviewRuntimeStore.recoveryContextUpdateHandler
    XCTAssertTrue(apply(update, .remote(original)))
    try await eventually { channel.sent.contains { $0.operation == "file_preview.set_location" } }
    XCTAssertEqual(channel.sent.map(\.operation), ["file_preview.set_location"])
    XCTAssertEqual(store.selectedTab?.paneContents.first?.filePreviewContext?.location, .remote(original))

    let before = try StreamFixtures.rows(of: runtime.workspaceStore, now: Date())
    let peer = try StreamFixtures.peerStore(from: before)
    var updated = preview
    updated.filePreviewContext = update.context
    peer.selectedTabStore.replacePaneContent(pane.id, with: updated, in: tab.id)
    let next = try StreamFixtures.rows(of: peer, now: before.updatedAt)
    let applier = SessionBatchApplier(
      workspaceStore: runtime.workspaceStore, planner: SessionRestorePlanner(defaultTerminalCWD: "/home"))
    applier.mirror = SessionRowMirror(snapshot: before, sequence: 1, sessionRevision: "before")
    let batch = StreamFixtures.batch(2, "recovered", from: before, to: next)
    guard case .applied = AppShellRestorer.applyBatch(
      SessionRowBatch(batch), applier: applier, in: runtime.workspaceStore,
      projection: projection, terminalRegistry: runtime.terminalRuntimeRegistry, isGraphActive: true)
    else { return XCTFail("The recovery row did not apply") }
    let renderRequest = try XCTUnwrap(surface.renderRequest(for: surfaceTabID, in: surfacePaneID))
    XCTAssertEqual(renderRequest.paneContent.filePreviewContext?.location, .remote(recovered))
    await runtime.reconcileFilePreviewRuntimes()
    let model = try XCTUnwrap(runtime.filePreviewRuntimeStore.model(for: pane.id))
    let load = model.beginLoad()
    XCTAssertTrue(
      model.apply(
        .init(
          request: load, resolution: .text(.complete),
          metadata: .init(displayName: "file.txt", detectedType: .text),
          content: .text(.init(text: "ready", totalByteCount: 5)))))
    let renderedState = FilePreviewRuntimePaneStateAdapter(
      runtimeStore: runtime.filePreviewRuntimeStore
    )
    .state(for: pane.id, expectedLocation: renderRequest.paneContent.filePreviewContext?.location)
    guard case .ready(.text) = renderedState else {
      return XCTFail("The recovered ready model must render instead of remaining busy")
    }
    XCTAssertEqual(
      store.selectedTab?.paneContents.first?.filePreviewContext?.location, .remote(recovered))
    XCTAssertFalse(apply(update, .remote(original)))
    var foreign = update
    foreign.context.location = .remote(
      try RemoteFileLocation(
        sourcePaneContentID: "foreign", launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "other@book"),
        rootPath: "/home", path: original.path))
    XCTAssertFalse(apply(foreign, .remote(recovered)))
    preview.kind = .terminal
    preview.filePreviewContext = nil
    _ = store.replacePaneContent(pane.id, with: preview, in: tab.id)
    XCTAssertFalse(apply(update, .remote(recovered)))
    try await Task.sleep(for: .milliseconds(30))
    XCTAssertEqual(channel.sent.map(\.operation), ["file_preview.set_location"])
  }

  func testAReconnectRereadsEachVisibleKeptPreviewOnceAndAFailedReadKeepsIt() async throws {
    let launch = SSHPaneLaunchIdentity.testProfile(address: "book")
    let location = try RemoteFileLocation(
      sourcePaneContentID: "ssh", launchIdentity: launch,
      rootPath: "/home", path: "/home/file.txt")
    let target = ResolvedTerminalContextSnapshot(
      workspaceID: "w", workspaceTabID: "t", paneContentID: "ssh", paneKind: .sshTerminal,
      resolvedAt: Date(), remoteCWD: .init(authority: "book", path: "/home", trust: .reported),
      cwdSource: .sshRemote
    ).contextTarget
    // Nil while the source pane cannot be read.
    var connection: Int? = 1
    var readFails = false
    var reads = 0
    let store = FilePreviewRuntimeStore(
      loader: { _ in fatalError("Remote previews must not call the local loader") },
      traceRecorder: nil)
    store.remoteRuntime = RemoteFilePreviewRuntime(
      capture: { _, _ in
        let captured = try XCTUnwrap(connection)
        return .init(
          reader: { _, _ in
            reads += 1
            if readFails { throw SSHRemoteFilesError.deadline }
            let data = Data("v\(captured)".utf8)
            return .read(
              .init(
                kind: .file, size: Int64(data.count), offset: 0, text: nil, isBinary: false,
                hasMore: false, data: data,
                revision: String(repeating: "\(captured)", count: 64)))
          }, isCurrent: { captured == connection })
      }, restoredShellTarget: { _ in connection == nil ? nil : target })
    let pane = PaneContentRecord(
      id: "preview", displayIndex: 1, kind: .filePreview,
      filePreviewContext: .init(location: .remote(location)), fallbackTitle: "file.txt")
    let sameFile = PaneContentRecord(
      id: "preview-2", displayIndex: 2, kind: .filePreview,
      filePreviewContext: .init(location: .remote(location)), fallbackTitle: "file.txt")
    let snapshot = FilePreviewRuntimeWorkspaceSnapshot(
      workspaceID: "w",
      tabs: [
        WorkspaceTabRecord(
          id: "t", displayIndex: 1, fallbackTitle: "Tab",
          layoutState: .initial(slotID: "slot", paneContentID: pane.id, now: Date()),
          paneContents: [pane, sameFile],
          focusState: .init(selectedPaneContentID: pane.id, focusHistory: [pane.id]),
          createdAt: Date(), updatedAt: Date())
      ])
    func reconcile(visible: Bool = true) async {
      await store.reconcile(workspaces: [snapshot], isPaneVisible: { _ in visible })
    }
    func texts() -> [String?] {
      [pane, sameFile].map {
        guard let model = store.model(for: $0.id), model.hasLoadedContent,
          case .text(let content) = model.content
        else { return nil }
        return content.text
      }
    }
    await reconcile()
    XCTAssertEqual(texts(), ["v1", "v1"])

    connection = nil
    await reconcile()
    await reconcile()
    XCTAssertEqual(texts(), ["v1", "v1"])
    XCTAssertEqual(reads, 2)

    connection = 2
    await reconcile(visible: false)
    XCTAssertEqual(reads, 2)
    await reconcile()
    await reconcile()
    XCTAssertEqual(texts(), ["v2", "v2"])
    XCTAssertEqual(reads, 4)

    connection = 3
    readFails = true
    await reconcile()
    await reconcile()
    XCTAssertEqual(texts(), ["v2", "v2"])
    XCTAssertEqual(reads, 6, "a read that keeps failing must not repeat on every reconcile")
  }

  func testAPreviewMovedToAnotherTabLoadsThere() async throws {
    let location = try RemoteFileLocation(
      sourcePaneContentID: "ssh", launchIdentity: .testProfile(address: "book"),
      rootPath: "/home", path: "/home/file.txt")
    let target = ResolvedTerminalContextSnapshot(
      workspaceID: "w", workspaceTabID: "floating", paneContentID: "ssh", paneKind: .sshTerminal,
      resolvedAt: Date(), remoteCWD: .init(authority: "book", path: "/home", trust: .reported),
      cwdSource: .sshRemote
    ).contextTarget
    let store = FilePreviewRuntimeStore(
      loader: { _ in fatalError("Remote previews must not call the local loader") },
      traceRecorder: nil)
    let shownTab = WorkspaceTabID("behind")
    store.remoteRuntime = RemoteFilePreviewRuntime(
      capture: { _, _ in
        .init(
          reader: { request, _ in
            guard request.identity.tabID == shownTab else { throw SSHRemoteFilesError.staleContext }
            return .read(
              .init(
                kind: .file, size: 2, offset: 0, text: nil, isBinary: false, hasMore: false,
                data: Data("v1".utf8), revision: String(repeating: "1", count: 64)))
          }, isCurrent: { true })
      },
      restoredShellTarget: { _ in target }, isPreviewVisible: { $0.tabID == shownTab })
    let pane = PaneContentRecord(
      id: "preview", displayIndex: 1, kind: .filePreview,
      filePreviewContext: .init(location: .remote(location)), fallbackTitle: "file.txt")
    func reconcile(in tabID: WorkspaceTabID) async {
      let tab = WorkspaceTabRecord(
        id: tabID, displayIndex: 1, fallbackTitle: "Tab",
        layoutState: .initial(slotID: "slot", paneContentID: pane.id, now: Date()),
        paneContents: [pane],
        focusState: .init(selectedPaneContentID: pane.id, focusHistory: [pane.id]),
        createdAt: Date(), updatedAt: Date())
      await store.reconcile(
        workspaces: [.init(workspaceID: "w", tabs: [tab])],
        isPaneVisible: { _ in tabID == shownTab })
    }

    await reconcile(in: "floating")
    XCTAssertEqual(store.model(for: pane.id)?.hasLoadedContent, false)
    await reconcile(in: shownTab)

    XCTAssertEqual(store.model(for: pane.id)?.hasLoadedContent, true)
  }
}
