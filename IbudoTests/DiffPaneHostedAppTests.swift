import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiffRuntime
import IbudoPaneRuntime
import IbudoServices
import XCTest

@testable import IbudoAppShell
@testable import IbudoDebug

@MainActor
final class DiffPaneHostedAppTests: XCTestCase {
  func testHostedProductionChangesRuntimeRetainsCapturedIntentAcrossActionsAndRecovery() async throws {
    _ = NSApplication.shared
    let repo = try HostedDiffPaneRepository()
    let otherRepo = try HostedDiffPaneRepository()
    defer { repo.remove(); otherRepo.remove() }
    let repositoryStore = GitRepositoryStore()
    let mutations = HostedDiffPaneMutationRecorder()
    let sessions = HostedNativeDiffSessions()
    let runtimeStore = DiffRendererRuntimeStore { paneID, provider in
      DiffRendererRuntimeHandle(paneID: paneID, sessionFactory: sessions, documentProvider: provider)
    }
    let coordinator = DiffRuntimeCoordinator(workspaceStore: WorkspaceStore(), runtimeStore: runtimeStore,
      documentProviderFactory: nil, diffPaneRuntimeDependencies: Self.dependencies(
        refreshService: GitRepositoryRefreshService(repositoryStore: repositoryStore),
        diffService: GitWorkingTreeDiffService(),
        mutationService: GitRepositoryMutationService(operationQueue: GitOperationQueue(repositoryStore: repositoryStore)),
        mutations: mutations))
    let paneID = PaneContentID("hosted-changes-pane")
    let render = coordinator.paneContentRenderer(claimPaneFocus: { $0 == paneID })
    _ = render(Self.request(paneID: paneID, repoRoot: repo.root.path, selectedFile: "Value.swift"))
    let handle = try XCTUnwrap(runtimeStore.handle(for: paneID.rawValue))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = handle.hostView
    window.orderFrontRegardless()
    defer { window.orderOut(nil); window.contentView = nil }
    do {
      try await waitUntil("initial") { coordinator.diffPanePresentationState(for: paneID) == .ready }
      XCTAssertEqual(sessions.latest(paneID)?.hostView.identifier?.rawValue, "native-diff-pane")
      _ = render(Self.request(paneID: paneID, repoRoot: otherRepo.root.path, selectedFile: "Value.swift"))
      XCTAssertEqual(coordinator.diffContext(for: paneID)?.repoRoot, repo.root.path)
      XCTAssertEqual(coordinator.dispatchDiffPaneAction(.stageSelectedFile, for: paneID), .succeeded)
      // Uncommitted keeps a staged file listed under its staged lane. The document can show the
      // staged lane while the stage operation is still pending, so also wait for Unstage to open.
      try await waitUntil("stage") {
        mutations.operations == [.stage] && sessions.latest(paneID)?.state.document?.files.map(\.lane) == [.staged]
          && coordinator.diffPaneActionAvailability(.unstageSelectedFile, for: paneID) == .available
      }
      XCTAssertEqual(coordinator.dispatchDiffPaneAction(.selectFile(try RepositoryRelativePath("Value.swift")), for: paneID), .succeeded)
      XCTAssertEqual(coordinator.dispatchDiffPaneAction(.unstageSelectedFile, for: paneID), .succeeded)
      try await waitUntil("unstage") {
        mutations.operations == [.stage, .unstage] && sessions.latest(paneID)?.state.document?.files.map(\.lane) == [.unstaged]
      }
      XCTAssertEqual(mutations.repoRoots, [repo.root.path, repo.root.path])
      coordinator.toggleDiffPaneRail(for: paneID)
      let retained = try XCTUnwrap(coordinator.diffContext(for: paneID))
      let first = try XCTUnwrap(sessions.latest(paneID))
      first.contentProcessTerminationHandler?()
      try await waitUntil("recovery") { sessions.latest(paneID) !== first && handle.state == .ready }
      XCTAssertEqual(coordinator.diffContext(for: paneID)?.selectedFile, retained.selectedFile)
      XCTAssertEqual(coordinator.diffContext(for: paneID)?.fileRailState, retained.fileRailState)
      let sources: [CapturedDiffSource] = [
        .commit(objectID: try repo.headObjectID()), .stash(ref: "stash@{0}", objectID: try repo.stashObjectID())]
      for (index, source) in sources.enumerated() {
        let capturedID = PaneContentID("captured-\(index)")
        _ = render(Self.request(paneID: capturedID, repoRoot: repo.root.path, selectedFile: "Value.swift", capturedSource: source))
        // `.ready` is set before the captured document finishes rendering into the session.
        let state: @MainActor () -> DiffPanePresentationState? = { coordinator.diffPanePresentationState(for: capturedID) }
        let files: @MainActor () -> Int? = { sessions.latest(capturedID)?.state.document?.files.count }
        try await waitUntil(
          "captured \(index)", details: { "state=\(String(describing: state())) files=\(String(describing: files()))" },
          { state() == .ready && files() == 1 })
        XCTAssertNotEqual(coordinator.dispatchDiffPaneAction(.stageSelectedFile, for: capturedID), .succeeded)
        _ = coordinator.dispatchDiffPaneAction(.showUncommitted, for: capturedID)
        guard case .commit = source else {
          // Stash panes keep their source.
          XCTAssertEqual(coordinator.diffContext(for: capturedID)?.capturedSource, source)
          continue
        }
        // The scope menu switches the same pane between a commit and Uncommitted.
        let renderedSource: @MainActor () -> CapturedDiffSource? = {
          sessions.latest(capturedID)?.state.document?.diffPane?.capturedSource
        }
        XCTAssertEqual(coordinator.diffContext(for: capturedID)?.capturedSource, .uncommitted)
        try await waitUntil("scope uncommitted") { state() == .ready && renderedSource() == .uncommitted }
        XCTAssertTrue(coordinator.selectDiffScope(source, for: capturedID))
        try await waitUntil("scope commit") { state() == .ready && renderedSource() == source && files() == 1 }
        XCTAssertNotEqual(coordinator.dispatchDiffPaneAction(.stageSelectedFile, for: capturedID), .succeeded)
      }
    } catch {
      await coordinator.releaseAll()
      throw error
    }
    await coordinator.releaseAll()
  }
  private static func dependencies(
    refreshService: GitRepositoryRefreshService,
    diffService: GitWorkingTreeDiffService,
    mutationService: GitRepositoryMutationService,
    mutations: HostedDiffPaneMutationRecorder
  ) -> DiffPaneRuntimeDependencies {
    let capturedDiffService = GitCapturedDiffService()
    return DiffPaneRuntimeDependencies(
      refreshStatus: { repoRoot, operationID in
        let outcome = await refreshService.refresh(
          repoRoot: repoRoot, slices: [.workingTree], operationID: operationID)
        if let error = outcome.error { throw error }
        guard let snapshot = outcome.snapshot else { throw GitWorkingTreeDiffError.commandFailed }
        return snapshot
      },
      acquireDiff: diffService.acquire,
      acquireCapturedDiff: capturedDiffService.acquire,
      resolveCurrentStashEntry: capturedDiffService.currentStashEntry,
      acquireFileDiff: { try await diffService.acquireFiles($0, path: $1) },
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
    capturedSource: CapturedDiffSource = .uncommitted
  ) -> PaneContentRenderRequest {
    let context = DiffPaneContext(
      repoRoot: repoRoot,
      sourceWorkspaceID: "workspace",
      sourceWorkspaceTabID: "tab",
      sourcePaneContentID: "terminal",
      selectedFile: selectedFile,
      capturedSource: capturedSource)
    return PaneContentRenderRequest(
      paneContentID: paneID,
      displayIndex: 1,
      title: "Changes",
      kind: .diff,
      paneContent: PaneContentRecord(
        id: paneID, displayIndex: 1, kind: .diff,
        diffContext: context, fallbackTitle: "Changes"),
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
    throw HostedDiffPaneRepositoryError.timedOut("\(label) \(details())")
  }

}

@MainActor
private final class HostedNativeDiffSessions: DiffRendererRuntimeSessionCreating {
  var sessions: [String: NativeDiffPaneSession] = [:]
  func makeSession(paneID: String) -> any DiffRendererRuntimeSession {
    let session = NativeDiffPaneSession(paneID: paneID, intentConsumer: DisabledDiffRendererIntentConsumer(), dispatch: { _ in .unavailable(ActionUnavailable(reason: "Unused here.", diagnosticCode: "unused")) })
    sessions[paneID] = session
    return session
  }
  func latest(_ id: PaneContentID) -> NativeDiffPaneSession? { sessions[id.rawValue] }
}

@MainActor
private final class HostedDiffPaneMutationRecorder {
  private(set) var operations: [GitWorkingTreeFileActionOperation] = []
  private(set) var repoRoots: [String] = []

  func record(_ operation: GitWorkingTreeFileActionOperation, repoRoot: String) {
    operations.append(operation)
    repoRoots.append(repoRoot)
  }
}

private actor HostedDiffPaneDiagnosticRecorder {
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

private struct HostedDiffPaneRepository {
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
    try run("git", ["stash", "push", "-qm", "captured"])
    try run("git", ["stash", "apply", "-q", "stash@{0}"])
  }

  func remove() { try? FileManager.default.removeItem(at: root) }

  func headObjectID() throws -> GitObjectID {
    try objectID(for: "HEAD")
  }

  func stashObjectID() throws -> GitObjectID {
    try objectID(for: "stash@{0}")
  }

  private func objectID(for revision: String) throws -> GitObjectID {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["git", "rev-parse", revision]
    process.currentDirectoryURL = root
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      throw HostedDiffPaneRepositoryError.commandFailed
    }
    let raw =
      String(
        data: pipe.fileHandleForReading.readDataToEndOfFile(),
        encoding: .utf8
      )?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return try GitObjectID(raw)
  }

  private func run(_ executable: String, _ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = [executable] + arguments
    process.currentDirectoryURL = root
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw HostedDiffPaneRepositoryError.commandFailed }
  }
}

private enum HostedDiffPaneRepositoryError: Error {
  case commandFailed
  case runtime(String)
  case timedOut(String)
}
