import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import ObjectiveC
import XCTest

@testable import IbudoAppShell
@testable import IbudoServices

/// Stands in for the server's `pane.create` of a browser pane on a real `ServerSessionCommands`: it
/// records each command, and answers like the server does. The created pane is put into `store`, as
/// the stream's batch would. It writes no layout of its own.
@MainActor
final class BrowserPaneServer {
  struct Command: Equatable {
    let tabID: String
    let sourcePaneID: String
    let placement: String
    let kind: String
    let url: String
    let profileID: String
  }

  let commands = ServerSessionCommands()
  private(set) var received: [Command] = []
  /// Refuses every command with this code.
  var refusal: String?
  /// False answers without adding the pane, as a stream that is slow to deliver it.
  var deliversPane = true
  private let store: @MainActor () -> WorkspaceStore?
  private let surface: @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  private let routes = ServiceRoutes()

  /// `surface` names the tab's layout view, when the test hosts one: the stream's batch updates it
  /// along with the store.
  init(
    store: @escaping @MainActor () -> WorkspaceStore?,
    surface: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface? = { _ in nil }
  ) {
    self.store = store
    self.surface = surface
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
      payload["operation"] as? String == "pane.create",
      let arguments = payload["arguments"] as? [String: Any],
      let browser = arguments["browser"] as? [String: Any]
    else { return }
    let command = Command(
      tabID: arguments["workspaceTabID"] as? String ?? "",
      sourcePaneID: arguments["sourcePaneID"] as? String ?? "",
      placement: arguments["placement"] as? String ?? "", kind: arguments["kind"] as? String ?? "",
      url: browser["url"] as? String ?? "", profileID: browser["profileID"] as? String ?? "")
    received.append(command)
    let reply: [String: Any]
    if let refusal {
      reply = ["error": ["code": refusal, "message": "refused"]]
    } else if let paneID = create(command) {
      reply = [
        "result": [
          "commandId": commandID, "sequence": received.count,
          "created": ["paneID": paneID, "slotID": "slot", "outcome": "created"],
        ]
      ]
    } else {
      reply = ["error": ["code": "invalid_request", "message": "refused"]]
    }
    if let data = try? JSONSerialization.data(withJSONObject: ["service": reply]) {
      _ = routes.deliver(id, data)
    }
  }

  private func create(_ command: Command) -> String? {
    guard let owner = store()?.workspace(containingTabID: WorkspaceTabID(command.tabID)),
      let profileID = try? BrowserProfileID(command.profileID)
    else { return nil }
    guard deliversPane else { return "undelivered" }
    let context = BrowserPaneContext(currentURL: URL(string: command.url), profileID: profileID)
    let tabID = WorkspaceTabID(command.tabID)
    guard case .created(let paneID) = owner.tabStore.createBrowserPane(context: context, in: tabID)
    else { return nil }
    if let tab = owner.tabStore.tabs.first(where: { $0.id == tabID }) {
      surface(tabID)?.installRestoredTab(tab)
    }
    return paneID.rawValue
  }
}

private nonisolated(unsafe) var browserPaneServerKey: UInt8 = 0

@MainActor
extension IbudoRuntime {
  /// Stands in for the server a test runtime has none of. The browser panes opened through the
  /// runtime are made by it.
  var browserPaneServer: BrowserPaneServer {
    if let server = objc_getAssociatedObject(self, &browserPaneServerKey) as? BrowserPaneServer {
      return server
    }
    let server = BrowserPaneServer(
      store: { [weak self] in self?.workspaceStore },
      surface: { [weak self] in self?.bonsplitWorkspaceTabSurfaceRegistry.surface(for: $0) })
    sessionCommandsForTesting = server.commands
    objc_setAssociatedObject(self, &browserPaneServerKey, server, .OBJC_ASSOCIATION_RETAIN)
    return server
  }

  /// Dispatches `browser.open_url` through the stand-in server and returns once the pane is here.
  func dispatchBrowserOpen(
    _ request: ActionRequest, context: ActionContextSnapshot
  ) async throws -> ActionDispatchResult {
    _ = browserPaneServer
    return try await actionDispatcher.dispatchAsync(request, context: context)
  }
}
