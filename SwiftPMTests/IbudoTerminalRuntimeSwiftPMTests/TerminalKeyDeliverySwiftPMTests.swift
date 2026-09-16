import AppKit
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
struct TerminalKeyDeliverySwiftPMTests {
  @Test func terminalKeyDeliveryBuildsHardwareKeyEvents() throws {
    let paneContentID: PaneContentID = "terminal-key-event"
    let cases: [(InputKeyStroke, TerminalKeyInputEvent)] = [
      (
        try #require(InputKeyStroke("ctrl-l")),
        TerminalKeyInputEvent(
          keyCode: 37,
          modifiers: [.control],
          text: "l",
          unshiftedCodepoint: 108
        )
      ),
      (
        try #require(InputKeyStroke("a")),
        TerminalKeyInputEvent(keyCode: 0, text: "a", unshiftedCodepoint: 97)
      ),
      (
        try #require(InputKeyStroke("shift-a")),
        TerminalKeyInputEvent(
          keyCode: 0,
          modifiers: [.shift],
          text: "A",
          unshiftedCodepoint: 97
        )
      ),
      (
        try #require(InputKeyStroke("ctrl-,")),
        TerminalKeyInputEvent(
          keyCode: 43,
          modifiers: [.control],
          text: ",",
          unshiftedCodepoint: 44
        )
      ),
      (try #require(InputKeyStroke("up")), TerminalKeyInputEvent(keyCode: 126)),
      (try #require(InputKeyStroke("down")), TerminalKeyInputEvent(keyCode: 125)),
      (try #require(InputKeyStroke("page-up")), TerminalKeyInputEvent(keyCode: 0x74)),
    ]
    var sentEvents: [TerminalKeyInputEvent] = []

    for (key, event) in cases {
      let result = TerminalKeyInputDelivery.deliver(
        key,
        to: paneContentID,
        sendKeyEvent: {
          sentEvents.append($0)
          return true
        }
      )

      #expect(result == .delivered(paneContentID))
      #expect(sentEvents.last == event)
    }

    #expect(sentEvents == cases.map(\.1))
  }

  @Test func registryDeliversSupportedKeyToRunningLocalTerminal() throws {
    let adapter = RecordingKeyDeliveryTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = localLaunchRequest(paneContentID: "terminal-local-key")
    let key = try #require(InputKeyStroke("ctrl-l"))

    _ = registry.prepareLocalTerminal(request)

    let result = registry.sendKey(key, to: request.paneContentID)

    #expect(result == .delivered(request.paneContentID))
    #expect(
      adapter.deliveredKeys == [
        TerminalKeyDeliveryRecord(
          paneContentID: request.paneContentID,
          key: key,
          input: TerminalKeyInputEvent(
            keyCode: 37,
            modifiers: [.control],
            text: "l",
            unshiftedCodepoint: 108
          )
        )
      ])
  }

  @Test func registryDeliversSupportedKeyToRunningSSHTerminalThroughSameAdapterPath() throws {
    let adapter = RecordingKeyDeliveryTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = sshLaunchRequest(paneContentID: "terminal-ssh-key")
    let key = try #require(InputKeyStroke("up"))

    _ = registry.prepareSSHTerminal(request)

    let result = registry.sendKey(key, to: request.paneContentID)

    #expect(result == .delivered(request.paneContentID))
    #expect(
      adapter.deliveredKeys == [
        TerminalKeyDeliveryRecord(
          paneContentID: request.paneContentID,
          key: key,
          input: TerminalKeyInputEvent(keyCode: 126)
        )
      ])
  }

  @Test func registryReturnsUnsupportedKeyWithoutUsingPasteboard() throws {
    let adapter = RecordingKeyDeliveryTerminalRuntimeAdapter()
    let pasteboard = RecordingKeyDeliveryPasteboard()
    let registry = TerminalRuntimeRegistry(adapter: adapter, pasteboard: pasteboard)
    let request = localLaunchRequest(paneContentID: "terminal-unsupported-key")
    let key = try #require(InputKeyStroke("!"))

    _ = registry.prepareLocalTerminal(request)

    let result = registry.sendKey(key, to: request.paneContentID)

    #expect(
      result
        == .unsupportedKey(
          request.paneContentID,
          key: key,
          diagnosticCode: "terminal_key_unsupported"
        )
    )
    #expect(adapter.deliveredKeys.isEmpty)
    #expect(pasteboard.operations.isEmpty)
  }

  @Test func registryReturnsUnavailableWhenTerminalPaneIsMissing() throws {
    let registry = TerminalRuntimeRegistry(adapter: RecordingKeyDeliveryTerminalRuntimeAdapter())
    let paneContentID: PaneContentID = "terminal-missing-key"
    let key = try #require(InputKeyStroke("down"))

    let result = registry.sendKey(key, to: paneContentID)

    #expect(
      result
        == .unavailable(
          paneContentID,
          reason: "Terminal pane is unavailable.",
          diagnosticCode: "terminal_key_pane_unavailable"
        )
    )
  }

  @Test func registryReturnsUnavailableWhenTerminalIsNotRunning() throws {
    let adapter = RecordingKeyDeliveryTerminalRuntimeAdapter()
    adapter.prepareResults["terminal-pending-key"] = .prepared(
      "terminal-pending-key", state: .pendingSurface)
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = localLaunchRequest(paneContentID: "terminal-pending-key")
    let key = try #require(InputKeyStroke("down"))

    _ = registry.prepareLocalTerminal(request)

    let result = registry.sendKey(key, to: request.paneContentID)

    #expect(
      result
        == .unavailable(
          request.paneContentID,
          reason: "Terminal is not running.",
          diagnosticCode: "terminal_key_not_running"
        )
    )
    #expect(adapter.deliveredKeys.isEmpty)
  }

  @Test func headlessAdapterRecordsDeliveredKeyInputs() throws {
    let adapter = HeadlessTerminalRuntimeAdapter()
    let request = localLaunchRequest(paneContentID: "terminal-headless-key")
    let key = try #require(InputKeyStroke("down"))

    _ = adapter.prepare(request)

    let result = adapter.sendKey(key, to: request.paneContentID)

    #expect(result == .delivered(request.paneContentID))
    #expect(
      adapter.deliveredKeyInputs == [
        TerminalKeyDeliveryRecord(
          paneContentID: request.paneContentID,
          key: key,
          input: TerminalKeyInputEvent(keyCode: 125)
        )
      ])
  }

  private func localLaunchRequest(
    paneContentID: PaneContentID
  ) -> LocalTerminalLaunchRequest {
    LocalTerminalLaunchRequest(
      workspaceTabID: "workspace",
      paneContentID: paneContentID,
      paneIndex: 0,
      requestedCWD: "/tmp/project"
    )
  }

  private func sshLaunchRequest(
    paneContentID: PaneContentID
  ) -> SSHTerminalPreparationRequest {
    SSHTerminalPreparationRequest(
      workspaceTabID: "workspace",
      paneContentID: paneContentID,
      paneIndex: 0,
      launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "example.com"),
      argv: SSHInvocation(executable: "/usr/bin/ssh", arguments: ["ssh", "example.com"])
    )
  }
}

@MainActor
private final class RecordingKeyDeliveryTerminalRuntimeAdapter: TerminalRuntimeAdapter,
  SSHTerminalRuntimeAdapter,
  TerminalKeyInputDeliveringAdapter,
  TerminalClipboardPasteDeliveringAdapter
{
  var prepareResults: [PaneContentID: TerminalAdapterPrepareResult] = [:]
  var deliveredKeys: [TerminalKeyDeliveryRecord] = []

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    prepareResults[request.paneContentID] ?? .running(request.paneContentID)
  }

  func prepareSSHTerminal(_ request: SSHTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    prepareResults[request.paneContentID] ?? .running(request.paneContentID)
  }

  func sendKey(_ key: InputKeyStroke, to paneContentID: PaneContentID) -> TerminalKeyDeliveryResult
  {
    TerminalKeyInputDelivery.deliver(
      key,
      to: paneContentID,
      sendKeyEvent: { event in
        deliveredKeys.append(
          TerminalKeyDeliveryRecord(
            paneContentID: paneContentID,
            key: key,
            input: event
          )
        )
        return true
      }
    )
  }

  func hostView(for paneContentID: PaneContentID) -> NSView {
    NSView()
  }

  func focus(_ paneContentID: PaneContentID) {}

  func blur(_ paneContentID: PaneContentID) {}

  func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {}

  func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    .closed(paneContentID)
  }

  func destroy(_ paneContentID: PaneContentID) {}

  func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    nil
  }

  func pasteFromClipboard(to paneContentID: PaneContentID) -> Bool {
    true
  }
}

@MainActor
private final class RecordingKeyDeliveryPasteboard: TerminalPasteboard {
  enum Operation: Equatable {
    case snapshot
    case canRestore
    case write(String)
    case restore
  }

  var operations: [Operation] = []

  func snapshot() -> TerminalPasteboardSnapshot? {
    operations.append(.snapshot)
    return TerminalPasteboardSnapshot(string: "existing")
  }

  func canRestore(_ snapshot: TerminalPasteboardSnapshot) -> Bool {
    operations.append(.canRestore)
    return true
  }

  func writeString(_ string: String) -> Bool {
    operations.append(.write(string))
    return true
  }

  func restore(_ snapshot: TerminalPasteboardSnapshot) -> Bool {
    operations.append(.restore)
    return true
  }
}
