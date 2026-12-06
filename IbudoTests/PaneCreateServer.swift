import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import ObjectiveC
import XCTest

@testable import IbudoAppShell
@testable import IbudoServices

/// Stands in for the server's `pane.create` on a real `ServerSessionCommands`: it records each
/// command, and answers like the server does. A created preview or split terminal is put into
/// `store`, as the stream's batch would; a file the tab already shows is reused. It writes no
/// layout of its own.
@MainActor
final class PaneCreateServer {
  struct Command: Equatable {
    let tabID: String
    let sourcePaneID: String
    let placement: String
    let kind: String
    let path: String
    let rootPath: String?
    let sshPaneID: String?
  }

  let commands = ServerSessionCommands()
  private(set) var received: [Command] = []
  /// Refuses every command with this code.
  var refusal: String?
  /// False answers without adding the pane, as a stream that is slow to deliver it.
  var deliversPane = true
  /// Keeps each answer back until `releaseReplies()`, as a slow server.
  var holdsReplies = false
  private var held: [@MainActor () -> Void] = []
  private let store: @MainActor () -> WorkspaceStore?
  private let surface: @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  private let arrived: @MainActor () -> Void
  private let prepared: @MainActor (PaneContentRecord, WorkspaceTabID) -> Void
  private let lostFocus: @MainActor () -> Void
  private let routes = ServiceRoutes()
  private var created = 0

  /// `surface` names the tab's layout view, when the test hosts one: the stream's batch updates it
  /// along with the store. `arrived` is what the app does when a batch inserts a pane.
  init(
    store: @escaping @MainActor () -> WorkspaceStore?,
    surface: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface? = { _ in nil },
    arrived: @escaping @MainActor () -> Void = {},
    prepared: @escaping @MainActor (PaneContentRecord, WorkspaceTabID) -> Void = { _, _ in },
    lostFocus: @escaping @MainActor () -> Void = {}
  ) {
    self.store = store
    self.surface = surface
    self.arrived = arrived
    self.prepared = prepared
    self.lostFocus = lostFocus
    let connection = Connection { [weak self] frame in
      Task { @MainActor in self?.handle(frame) }
    }
    _ = commands.attach(
      connection, routes: routes, identity: ServerIdentity(serverID: "owner", epoch: "e1"))
  }

  private final class Connection: ServerSessionConnection {
    let frames = AsyncThrowingStream<Data, Error> { _ in }
    private let onSend: @Sendable (Data) -> Void
    init(_ onSend: @escaping @Sendable (Data) -> Void) { self.onSend = onSend }
    func send(_ frame: Data) throws { onSend(frame) }
    func close() {}
  }

  private func handle(_ frame: Data) {
    guard let object = try? JSONSerialization.jsonObject(with: frame) as? [String: Any],
      let service = object["service"] as? [String: Any], let id = service["id"] as? String,
      let payload = service["payload"] as? [String: Any],
      let commandID = payload["commandId"] as? String,
      let arguments = payload["arguments"] as? [String: Any]
    else { return }
    switch payload["operation"] as? String {
    case "tab.create":
      answerTabCreate(sourcePaneID: arguments["sourcePaneID"] as? String ?? "", id: id, commandID: commandID)
      return
    case "workspace.create":
      answerWorkspaceCreate(name: arguments["name"] as? String ?? "", id: id, commandID: commandID)
      return
    case "workspace.delete":
      answerWorkspaceDelete(
        workspaceID: arguments["workspaceID"] as? String ?? "",
        acknowledged: arguments["acknowledged"] as? Bool ?? false, id: id, commandID: commandID)
      return
    case "pane.create": break
    default: return
    }
    let kind = arguments["kind"] as? String ?? ""
    let location = arguments["location"] as? [String: Any] ?? [:]
    guard kind == "terminal" || !location.isEmpty else { return }
    let command = Command(
      tabID: arguments["workspaceTabID"] as? String ?? "",
      sourcePaneID: arguments["sourcePaneID"] as? String ?? "",
      placement: arguments["placement"] as? String ?? "", kind: kind,
      path: location["path"] as? String ?? "", rootPath: location["rootPath"] as? String,
      sshPaneID: location["sshPaneID"] as? String)
    received.append(command)
    if holdsReplies {
      held.append { [weak self] in self?.answer(command, id: id, commandID: commandID, location: location) }
      return
    }
    answer(command, id: id, commandID: commandID, location: location)
  }

  /// Workspace ids whose delete asks the user first, as a workspace with a running terminal does.
  var confirmedDeletes: Set<String> = []
  /// Workspace ids the stand-in deleted.
  private(set) var deletedWorkspaces: [String] = []

  private func deliver(_ reply: [String: Any], id: String) {
    if let data = try? JSONSerialization.data(withJSONObject: ["service": reply]) {
      _ = routes.deliver(id, data)
    }
  }

  private func refused(_ code: String) -> [String: Any] {
    ["error": ["code": code, "message": "refused"]]
  }

  private func created(_ commandID: String, _ fields: [String: String]) -> [String: Any] {
    ["result": ["commandId": commandID, "sequence": received.count + 1, "created": fields]]
  }

  /// Appends an unselected tab to the source pane's workspace, as the stream's batch would.
  private func answerTabCreate(sourcePaneID: String, id: String, commandID: String) {
    if let refusal { return deliver(refused(refusal), id: id) }
    guard
      let workspace = store()?.workspaces.first(where: { workspace in
        workspace.tabStore.tabs.contains { $0.paneContents.contains { $0.id.rawValue == sourcePaneID } }
      }), case .created(let tabID) = workspace.tabStore.createTab(select: false),
      let pane = workspace.tabStore.tabs.first(where: { $0.id == tabID })?.paneContents.first
    else { return deliver(refused("source_pane_not_found"), id: id) }
    prepared(pane, tabID)
    deliver(
      created(commandID, ["tabID": tabID.rawValue, "paneID": pane.id.rawValue, "slotID": "slot"]),
      id: id)
  }

  /// Appends a workspace with one tab, without selecting it, as the stream's batch would.
  private func answerWorkspaceCreate(name: String, id: String, commandID: String) {
    if let refusal { return deliver(refused(refusal), id: id) }
    guard let store = store() else { return deliver(refused("window_not_found"), id: id) }
    let shown = store.selectedWorkspaceID
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard case .created(let workspaceID) = store.createWorkspace(name: trimmed.isEmpty ? nil : trimmed),
      let workspace = store.workspaces.first(where: { $0.id == workspaceID }),
      let tab = workspace.tabStore.tabs.first, let pane = tab.paneContents.first
    else { return deliver(refused("window_not_found"), id: id) }
    store.selectWorkspace(shown)
    prepared(pane, tab.id)
    deliver(
      created(
        commandID,
        [
          "workspaceID": workspaceID.rawValue, "tabID": tab.id.rawValue,
          "paneID": pane.id.rawValue, "slotID": "slot",
        ]), id: id)
  }

  /// Removes the workspace, as the stream's batch would. The default workspace is protected.
  private func answerWorkspaceDelete(
    workspaceID: String, acknowledged: Bool, id: String, commandID: String
  ) {
    if let refusal { return deliver(refused(refusal), id: id) }
    guard let store = store(),
      let workspace = store.workspaces.first(where: { $0.id.rawValue == workspaceID })
    else { return deliver(refused("workspace_not_found"), id: id) }
    if workspace.isDefault { return deliver(refused("protected_default_workspace"), id: id) }
    if !acknowledged, confirmedDeletes.contains(workspaceID) {
      return deliver(refused("requires_confirmation"), id: id)
    }
    let wasShown = store.selectedWorkspaceID == workspace.id
    store.removeSessionWorkspace(workspace.id)
    deletedWorkspaces.append(workspaceID)
    arrived()
    // The stream's batch moves the keyboard when the focused pane is the one removed.
    if wasShown { lostFocus() }
    deliver(["result": ["commandId": commandID, "sequence": received.count + 1]], id: id)
  }

  /// Answers the commands held back, in order.
  func releaseReplies() {
    holdsReplies = false
    let pending = held
    held = []
    pending.forEach { $0() }
  }

  private func answer(_ command: Command, id: String, commandID: String, location: [String: Any]) {
    let reply: [String: Any]
    if let refusal {
      reply = ["error": ["code": refusal, "message": "refused"]]
    } else if let outcome = command.kind == "terminal"
      ? createTerminal(command) : create(command, sourceName: location["sourceName"] as? String)
    {
      if outcome.outcome == "created" { arrived() }
      reply = [
        "result": [
          "commandId": commandID, "sequence": received.count,
          "created": ["paneID": outcome.paneID, "slotID": "slot", "outcome": outcome.outcome],
        ]
      ]
    } else {
      reply = ["error": ["code": "invalid_location", "message": "refused"]]
    }
    if let data = try? JSONSerialization.data(withJSONObject: ["service": reply]) {
      _ = routes.deliver(id, data)
    }
  }

  private func createTerminal(_ command: Command) -> (paneID: String, outcome: String)? {
    let tabID = WorkspaceTabID(command.tabID)
    guard deliversPane else {
      created += 1
      return ("undelivered-\(created)", "created")
    }
    guard let surface = surface(tabID),
      let tab = store()?.workspace(containingTabID: tabID)?.tabStore.tabs.first(where: {
        $0.id == tabID
      })
    else { return nil }
    let before = Set(tab.paneContents.map(\.id))
    let source = PaneContentID(command.sourcePaneID)
    let split =
      command.placement == "splitBelow"
      ? surface.performSplitDown(targetPaneContentID: source)
      : surface.performSplitRight(targetPaneContentID: source)
    guard case .succeeded = split,
      let pane = store()?.workspace(containingTabID: tabID)?.tabStore.tabs
        .first(where: { $0.id == tabID })?.paneContents.first(where: { !before.contains($0.id) })
    else { return nil }
    return (pane.id.rawValue, "created")
  }

  private func create(_ command: Command, sourceName: String?) -> (paneID: String, outcome: String)? {
    guard let owner = store()?.workspace(containingTabID: WorkspaceTabID(command.tabID)),
      let tab = owner.tabStore.tabs.first(where: { $0.id.rawValue == command.tabID })
    else { return nil }
    let location: FilePreviewLocation
    if let sshPaneID = command.sshPaneID {
      guard
        let launch = tab.paneContents.first(where: { $0.id.rawValue == sshPaneID })?
          .sshTerminalContext?.launchIdentity,
        let remote = try? RemoteFileLocation(
          sourcePaneContentID: PaneContentID(sshPaneID), launchIdentity: launch,
          rootPath: command.rootPath ?? "", path: command.path, sourceName: sourceName)
      else { return nil }
      location = .remote(remote)
    } else {
      guard let local = try? LocalFileLocation(path: command.path, rootPath: command.rootPath)
      else { return nil }
      location = .local(local)
    }
    if let existing = tab.paneContents.first(where: {
      $0.kind == .filePreview && $0.filePreviewContext?.location.matchesSameFile(location) == true
    }) {
      return (existing.id.rawValue, "reused")
    }
    if deliversPane {
      let context = FilePreviewPaneContext(location: location)
      let source = PaneContentID(command.sourcePaneID)
      // A stream batch changes neither selection nor focus; only the opener does.
      let restoreFocus = keepFocus(in: owner.tabStore, tabID: tab.id)
      defer { restoreFocus() }
      if let surface = surface(tab.id),
        let pane = owner.tabStore.reserveLocalFilePreviewPaneContent(context: context, in: tab.id)
      {
        guard
          case .succeeded = surface.performAppendPaneContent(pane, inSplitContaining: source)
        else { return nil }
        return (pane.id.rawValue, "created")
      }
      guard
        case .created(let paneID) = owner.tabStore.createOrFocusLocalFilePreviewPane(
          context: FilePreviewPaneContext(location: location), in: tab.id,
          inSplitContaining: PaneContentID(command.sourcePaneID))
      else { return nil }
      return (paneID.rawValue, "created")
    }
    created += 1
    return ("undelivered-\(created)", "created")
  }

  /// The store's `create` calls select and focus the new pane. This returns what puts the tab's
  /// selected pane and the surface's keyboard pane back, as the stream's batch leaves them.
  private func keepFocus(in tabStore: WorkspaceTabStore, tabID: WorkspaceTabID) -> () -> Void {
    let tabSurface = surface(tabID)
    let tab = tabStore.tabs.first { $0.id == tabID }
    let selected = tab?.focusState.selectedPaneContentID
    let keyboard = tab?.paneContents.first {
      tabSurface?.isKeyboardFocusedPaneContentID($0.id) == true
    }?.id
    return {
      if let selected { _ = tabStore.selectPaneContent(selected, in: tabID) }
      if let restored = tabStore.tabs.first(where: { $0.id == tabID }) {
        tabSurface?.installRestoredTab(restored)
      }
      tabSurface?.setKeyboardFocusedPaneContentID(keyboard)
    }
  }
}

private nonisolated(unsafe) var paneCreateServerKey: UInt8 = 0

@MainActor
extension IbudoRuntime {
  /// Stands in for the server a test runtime has none of. The previews opened through the runtime
  /// are made by it.
  var paneCreateServer: PaneCreateServer {
    if let server = objc_getAssociatedObject(self, &paneCreateServerKey) as? PaneCreateServer {
      return server
    }
    let server = PaneCreateServer(
      store: { [weak self] in self?.workspaceStore },
      surface: { [weak self] in self?.bonsplitWorkspaceTabSurfaceRegistry.surface(for: $0) },
      arrived: { [weak self] in self?.scheduleFileTreeRuntimeReconcile() },
      prepared: { [weak self] pane, tab in self?.terminalRuntimeBootstrap.prepareSyncedPane(pane, in: tab) },
      lostFocus: { [weak self] in self?.focusSelectedLocalWorkspacePane() })
    sessionCommandsForTesting = server.commands
    objc_setAssociatedObject(self, &paneCreateServerKey, server, .OBJC_ASSOCIATION_RETAIN)
    return server
  }

  /// Dispatches the action and returns once the preview pane is in the store.
  func dispatchPreviewOpen(
    _ request: ActionRequest, context: ActionContextSnapshot
  ) async throws -> ActionDispatchResult {
    _ = paneCreateServer
    return try await actionDispatcher.dispatchAsync(request, context: context)
  }

  /// Dispatches a create or delete the way the palette does, and returns once the tab or
  /// workspace is in the store (or gone from it).
  @discardableResult
  func dispatchThroughServer(
    _ request: ActionRequest, context: ActionContextSnapshot
  ) async throws -> ActionDispatchResult {
    try await dispatchPreviewOpen(request, context: context)
  }
}

/// The async create path's receipt carries the new ids, so tests that only need it to have
/// succeeded check the case.
func assertSucceeded(
  _ result: ActionDispatchResult, file: StaticString = #filePath, line: UInt = #line
) {
  guard case .succeeded = result else {
    return XCTFail("Action did not succeed: \(result)", file: file, line: line)
  }
}

/// Polls until a pane the stand-in server made has reached the store.
@MainActor
func waitForPaneArrival(
  file: StaticString = #filePath, line: UInt = #line, _ arrived: @MainActor () -> Bool
) async throws {
  for _ in 0..<300 {
    if arrived() { return }
    try await Task.sleep(for: .milliseconds(10))
  }
  XCTFail("the pane did not arrive", file: file, line: line)
}

@MainActor
extension ForwardedWorkspaceGraph {
  /// Stands in for the owner's `pane.create` on a graph whose owner fixture has no stream. The
  /// caller keeps the server alive.
  func standInPaneCreateServer() -> PaneCreateServer {
    let server = PaneCreateServer(
      store: { [weak self] in self?.workspaceStore },
      surface: { [weak self] in self?.surfaceRegistry.surface(for: $0) },
      prepared: { [weak self] pane, tab in self?.terminalBootstrap.prepareSyncedPane(pane, in: tab) })
    sessionWriter.sessionCommands = server.commands
    return server
  }
}

/// Waits for the selected tab to show a preview, of this file when `location` is given, and returns it.
@MainActor
func openedPreview(
  in tabs: WorkspaceTabStore, location: RemoteFileLocation? = nil, file: StaticString = #filePath,
  line: UInt = #line
) async throws -> PaneContentRecord {
  var preview: PaneContentRecord?
  try await waitForPaneArrival(file: file, line: line) {
    preview = tabs.selectedTab?.paneContents.first { pane in
      pane.kind == .filePreview
        && (location.map { pane.filePreviewContext?.location == .remote($0) } ?? true)
    }
    return preview != nil
  }
  return try XCTUnwrap(preview, file: file, line: line)
}
