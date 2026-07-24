import AppKit
import IbudoAppShell
import IbudoCore
import IbudoDiffRuntime
import IbudoPaneRuntime
import IbudoServices
import IbudoWebAssets
import WebKit
import XCTest

@testable import IbudoDebug

@MainActor
final class ChangesPaneHostedAppTests: XCTestCase {
  private static var retainedWindows: [NSWindow] = []

  func testHostedProductionChangesRuntimeRetainsCapturedIntentAcrossActionsAndRecovery()
    async throws
  {
    _ = NSApplication.shared
    let repo = try HostedChangesRepository()
    let otherRepo = try HostedChangesRepository()
    defer {
      repo.remove()
      otherRepo.remove()
    }
    let repositoryStore = GitRepositoryStore()
    let refreshService = GitRepositoryRefreshService(repositoryStore: repositoryStore)
    let mutationService = GitRepositoryMutationService(
      operationQueue: GitOperationQueue(repositoryStore: repositoryStore))
    let diffService = GitChangesDiffService()
    let mutations = HostedChangesMutationRecorder()
    let probe = DiffRendererRuntimeTeardownProbe()
    let diagnosticRecorder = HostedChangesDiagnosticRecorder()
    let diagnostics = DiffRendererDiagnostics { event in
      Task { await diagnosticRecorder.append(event) }
    }
    let catalog = try DiffRendererAssetCatalog(bundle: .main)
    let runtimeStore = DiffRendererRuntimeStore { paneID, provider in
      DiffRendererRuntimeHandle(
        paneID: paneID,
        sessionFactory: DiffRendererWebKitRuntimeSessionFactory(
          source: DiffRendererSchemeAssetSource(catalog: catalog),
          diagnostics: diagnostics,
          teardownProbe: probe),
        documentProvider: provider,
        diagnostics: diagnostics)
    }
    let coordinator = DiffRuntimeCoordinator(
      workspaceStore: WorkspaceStore(),
      runtimeStore: runtimeStore,
      documentProviderFactory: nil,
      changesRuntimeDependencies: Self.dependencies(
        refreshService: refreshService,
        diffService: diffService,
        mutationService: mutationService,
        mutations: mutations))
    let paneID = PaneContentID("hosted-changes-pane")
    let render = coordinator.paneContentRenderer(claimPaneFocus: { $0 == paneID })
    _ = render(
      Self.request(
        paneID: paneID, repoRoot: repo.root.path, selectedFile: "Value.swift",
        mode: .workingTree))
    let handle = try XCTUnwrap(runtimeStore.handle(for: paneID.rawValue))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
      styleMask: [.borderless],
      backing: .buffered,
      defer: false
    )
    window.animationBehavior = .none
    window.isReleasedWhenClosed = false
    window.contentView = handle.hostView
    Self.retainedWindows.append(window)
    window.orderFrontRegardless()
    defer {
      window.orderOut(nil)
      window.contentView = nil
    }
    try await waitUntil("initial") {
      coordinator.changesPresentationState(for: paneID) == .ready
    }
    do {
      let initialWebView = try XCTUnwrap(probe.webView?.hostView as? WKWebView)
      try await waitForRenderedFiles(1, in: initialWebView, label: "initial renderer commit")
      XCTAssertEqual(coordinator.changesContext(for: paneID)?.repoRoot, repo.root.path)
      XCTAssertEqual(coordinator.changesContext(for: paneID)?.diffMode, .workingTree)

      _ = render(
        Self.request(
          paneID: paneID, repoRoot: otherRepo.root.path, selectedFile: "Value.swift",
          mode: .workingTree))
      XCTAssertEqual(coordinator.changesContext(for: paneID)?.repoRoot, repo.root.path)
      XCTAssertEqual(coordinator.changesContext(for: paneID)?.selectedFile, "Value.swift")

      XCTAssertEqual(
        coordinator.dispatchChangesPaneAction(.stageSelectedFile, for: paneID), .succeeded)
      try await waitUntil(
        "stage refresh",
        details: {
          "presentation=\(String(describing: coordinator.changesPresentationState(for: paneID))) "
            + "handle=\(handle.state) operations=\(mutations.operations)"
        }
      ) {
        mutations.operations == [.stage]
          && coordinator.changesPresentationState(for: paneID) == .clean
      }
      coordinator.selectChangesPaneMode(.staged, for: paneID)
      try await waitUntil("staged") {
        coordinator.changesPresentationState(for: paneID) == .ready
          && coordinator.changesContext(for: paneID)?.diffMode == .staged
      }
      try await waitForRenderedFiles(1, in: initialWebView, label: "staged renderer commit")
      let focusCount = try await rendererFocusCount(in: initialWebView)
      XCTAssertEqual(
        coordinator.dispatchChangesPaneAction(
          .selectFile(try XCTUnwrap(RepositoryRelativePath(rawValue: "Value.swift"))),
          for: paneID),
        .succeeded)
      try await waitForSelectedFile(
        "Value.swift",
        minimumFocusCount: focusCount + 1,
        in: initialWebView,
        label: "staged selection projection")
      XCTAssertEqual(
        coordinator.dispatchChangesPaneAction(.unstageSelectedFile, for: paneID), .succeeded)
      try await waitUntil(
        "unstage refresh",
        details: {
          "presentation=\(String(describing: coordinator.changesPresentationState(for: paneID))) "
            + "handle=\(handle.state) operations=\(mutations.operations)"
        }
      ) {
        mutations.operations == [.stage, .unstage]
          && coordinator.changesPresentationState(for: paneID) == .clean
      }
      coordinator.selectChangesPaneMode(.workingTree, for: paneID)
      try await waitUntil("working tree reload") {
        coordinator.changesPresentationState(for: paneID) == .ready
          && coordinator.changesContext(for: paneID)?.diffMode == .workingTree
      }
      try await waitForRenderedFiles(1, in: initialWebView, label: "working tree renderer commit")
      XCTAssertEqual(mutations.repoRoots, [repo.root.path, repo.root.path])

      XCTAssertEqual(
        coordinator.dispatchChangesPaneAction(.navigate(.nextHunk), for: paneID), .succeeded)
      XCTAssertEqual(
        coordinator.dispatchChangesPaneAction(.navigate(.previousHunk), for: paneID), .succeeded)
      coordinator.toggleChangesPaneRail(for: paneID)
      let retainedIntent = try XCTUnwrap(coordinator.changesContext(for: paneID))

      let firstSession = try XCTUnwrap(probe.webView)
      firstSession.contentProcessTerminationHandler?()
      try await waitUntil("recovery") {
        probe.webViewObservationCount == 2 && handle.state == .ready
      }
      let recovered = try XCTUnwrap(probe.webView)
      XCTAssertFalse(firstSession === recovered)
      XCTAssertEqual(
        coordinator.changesContext(for: paneID)?.selectedFile, retainedIntent.selectedFile)
      XCTAssertEqual(
        coordinator.changesContext(for: paneID)?.fileRailState, retainedIntent.fileRailState)
      XCTAssertEqual(
        coordinator.changesContext(for: paneID)?.rendererRestoreState,
        retainedIntent.rendererRestoreState)
      let acceptedBeforeOldEvent = probe.rendererEventsAccepted
      _ = try? await (firstSession.hostView as? WKWebView)?.evaluateJavaScript(
        "window.webkit.messageHandlers.ibudoDiffRenderer.postMessage({kind:'rendererEvent'})")
      for _ in 0..<20 { await Task.yield() }
      XCTAssertEqual(probe.rendererEventsAccepted, acceptedBeforeOldEvent)
      let webView = try XCTUnwrap(recovered.hostView as? WKWebView)
      let mutationControls =
        try await webView.evaluateJavaScript(
          "document.body.innerText.match(/stage hunk|unstage hunk/gi)?.length ?? 0") as? Int
      XCTAssertEqual(mutationControls, 0)
    } catch {
      await coordinator.releaseAll()
      throw HostedChangesRepositoryError.runtime(
        "\(error) diagnostics=\(await diagnosticRecorder.summary())")
    }
    await coordinator.releaseAll()
  }

  private static func dependencies(
    refreshService: GitRepositoryRefreshService,
    diffService: GitChangesDiffService,
    mutationService: GitRepositoryMutationService,
    mutations: HostedChangesMutationRecorder
  ) -> ChangesPaneRuntimeDependencies {
    ChangesPaneRuntimeDependencies(
      refreshStatus: { repoRoot, operationID in
        let outcome = await refreshService.refresh(
          repoRoot: repoRoot, slices: [.workingTree], operationID: operationID)
        if let error = outcome.error { throw error }
        guard let snapshot = outcome.snapshot else { throw GitChangesDiffError.commandFailed }
        return snapshot
      },
      acquireDiff: diffService.acquire,
      mutateFile: { action, operationID, _ in
        let completion: GitOperationCompletion
        switch action.operation {
        case .stage:
          completion = try await mutationService.stageFile(
            repoRoot: action.repoRoot, file: action.status, operationID: operationID)
        case .unstage:
          completion = try await mutationService.unstageFile(
            repoRoot: action.repoRoot, file: action.status, operationID: operationID)
        }
        await MainActor.run { mutations.record(action.operation, repoRoot: action.repoRoot) }
        return completion
      })
  }

  private static func request(
    paneID: PaneContentID,
    repoRoot: String,
    selectedFile: String,
    mode: ChangesPaneDiffMode = .workingTree
  ) -> PaneContentRenderRequest {
    let context = ChangesPaneContext(
      repoRoot: repoRoot,
      sourceWorkspaceID: "workspace",
      sourceWorkspaceTabID: "tab",
      sourcePaneContentID: "terminal",
      selectedFile: selectedFile,
      diffMode: mode)
    return PaneContentRenderRequest(
      paneContentID: paneID,
      displayIndex: 1,
      title: "Changes",
      kind: .changes,
      paneContent: PaneContentRecord(
        id: paneID, displayIndex: 1, kind: .changes,
        changesContext: context, fallbackTitle: "Changes"),
      isKeyboardFocused: true)
  }

  private func waitUntil(
    _ label: String,
    details: @escaping @MainActor () -> String = { "" },
    _ predicate: @escaping @MainActor () -> Bool
  ) async throws {
    for _ in 0..<500 {
      if predicate() { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    throw HostedChangesRepositoryError.timedOut("\(label) \(details())")
  }

  private func waitForRenderedFiles(
    _ count: Int,
    in webView: WKWebView,
    label: String
  ) async throws {
    for _ in 0..<250 {
      let rendered =
        try await webView.evaluateJavaScript(
          "document.querySelectorAll('.diff-host diffs-container').length") as? Int
      if rendered == count { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    throw HostedChangesRepositoryError.timedOut(label)
  }

  private func waitForSelectedFile(
    _ path: String,
    minimumFocusCount: Int,
    in webView: WKWebView,
    label: String
  ) async throws {
    let encodedPath = try XCTUnwrap(
      String(data: JSONEncoder().encode(path), encoding: .utf8))
    for _ in 0..<250 {
      let state =
        try await webView.evaluateJavaScript(
          """
          ({
            selected: Array.from(
              document.querySelector('file-tree-container')?.shadowRoot
                ?.querySelectorAll('[data-item-path]') ?? []
            ).find((element) => element.dataset.itemPath === \(encodedPath))
              ?.getAttribute('aria-selected') ?? null,
            focusCount: window.ibudoDiffRenderer.lifecycleSnapshot().pierreFocusCount
          })
          """) as? [String: Any]
      if state?["selected"] as? String == "true",
        (state?["focusCount"] as? Int ?? 0) >= minimumFocusCount
      {
        return
      }
      try await Task.sleep(for: .milliseconds(20))
    }
    throw HostedChangesRepositoryError.timedOut(label)
  }

  private func rendererFocusCount(in webView: WKWebView) async throws -> Int {
    try await webView.evaluateJavaScript(
      "window.ibudoDiffRenderer.lifecycleSnapshot().pierreFocusCount") as? Int ?? 0
  }
}

@MainActor
private final class HostedChangesMutationRecorder {
  private(set) var operations: [GitChangesFileActionOperation] = []
  private(set) var repoRoots: [String] = []

  func record(_ operation: GitChangesFileActionOperation, repoRoot: String) {
    operations.append(operation)
    repoRoots.append(repoRoot)
  }
}

private actor HostedChangesDiagnosticRecorder {
  private var events: [DiffRendererDiagnosticEvent] = []

  func append(_ event: DiffRendererDiagnosticEvent) {
    events.append(event)
  }

  func summary() -> String {
    events.map {
      "\($0.phase.rawValue):\($0.operation ?? "-"):\($0.failureCode ?? "-")"
    }.joined(separator: ",")
  }
}

private struct HostedChangesRepository {
  let root: URL

  init() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-hosted-changes-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try run("git", ["init", "-q"])
    try Data("let value = 1\n".utf8).write(to: root.appendingPathComponent("Value.swift"))
    try run("git", ["add", "--", "Value.swift"])
    try run(
      "git",
      [
        "-c", "user.name=Ibudo Tests", "-c", "user.email=ibudo@example.invalid",
        "commit", "-qm", "initial",
      ])
    try Data("let value = 2\n".utf8).write(to: root.appendingPathComponent("Value.swift"))
  }

  func remove() { try? FileManager.default.removeItem(at: root) }

  private func run(_ executable: String, _ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = [executable] + arguments
    process.currentDirectoryURL = root
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw HostedChangesRepositoryError.commandFailed }
  }
}

private enum HostedChangesRepositoryError: Error {
  case commandFailed
  case runtime(String)
  case timedOut(String)
}
