import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@Suite struct RemoteToolBridgeSwiftPMTests {
  private let address = RemoteToolSessionAddress(
    remoteCapabilitySessionID: "session-a", paneContentID: "pane-a",
    connectionGeneration: "connection-a"
  )
  private let now = Date(timeIntervalSince1970: 100)

  @Test func rejectsReplayAndForeignSessionEvenWithIdenticalRemotePaths() throws {
    var bridge = RemoteToolBridge(address: address)
    let payload = try encode([nvim()])
    try bridge.accept(payload, now: now)
    #expect(throws: RemoteToolBridgeError.invalidSnapshot) { try bridge.accept(payload, now: now) }
    let foreign = RemoteToolSessionAddress(
      remoteCapabilitySessionID: "session-b", paneContentID: "pane-a",
      connectionGeneration: "connection-a"
    )
    let event = RemoteToolSnapshotEvent(address: foreign, revision: 2, registrations: [nvim()])
    #expect(throws: RemoteToolBridgeError.invalidSnapshot) {
      try bridge.accept(JSONEncoder().encode(event), now: now)
    }
    #expect(bridge.snapshot?.revision == 1)
  }

  @Test func actionRequiresFullLiveRegistrationAndExpires() throws {
    var bridge = RemoteToolBridge(address: address)
    let registration = nvim()
    try bridge.accept(encode([registration]), now: now)
    let action = RemoteToolActionRequest(
      registration: registration, method: .openNvim, absoluteRemotePath: "/project/main.swift"
    )
    try bridge.validate(action, now: now.addingTimeInterval(14))
    #expect(throws: RemoteToolBridgeError.staleRegistration) {
      try bridge.validate(action, now: now.addingTimeInterval(15))
    }
    let replacement = nvim(generation: 2)
    try bridge.accept(encode([replacement], revision: 2), now: now)
    #expect(throws: RemoteToolBridgeError.staleRegistration) {
      try bridge.validate(action, now: now)
    }
    bridge.invalidate()
    #expect(throws: RemoteToolBridgeError.staleRegistration) {
      try bridge.validate(action, now: now)
    }
  }

  @Test func openAcceptsUnreportedPathsAndRejectsInvalidPathsAndCrossToolCapabilities() throws {
    var bridge = RemoteToolBridge(address: address)
    let registration = nvim()
    try bridge.accept(encode([registration]), now: now)
    let action = RemoteToolActionRequest(
      registration: registration, method: .openNvim, absoluteRemotePath: "/outside/file"
    )
    try bridge.validate(action, now: now)
    for path in ["relative", "/project/../file", "/bad\npath"] {
      #expect(throws: RemoteToolBridgeError.unsupportedAction) {
        try bridge.validate(
          RemoteToolActionRequest(
            registration: registration, method: .openNvim, absoluteRemotePath: path),
          now: now)
      }
    }
    #expect(throws: RemoteToolBridgeError.unsupportedAction) {
      try bridge.validate(
        RemoteToolActionRequest(
          registration: registration, method: .selectTmux,
          targetKind: .pane, targetID: "%1"), now: now
      )
    }
  }

  @Test func rejectsRootBuffersLocalURLsTraversalAndUnknownCapabilities() throws {
    for path in ["/", "file:///tmp/file", "/project/../secret", "/bad\npath"] {
      var bridge = RemoteToolBridge(address: address)
      #expect(throws: RemoteToolBridgeError.invalidSnapshot) {
        try bridge.accept(encode([nvim(path: path)]), now: now)
      }
    }
    var bridge = RemoteToolBridge(address: address)
    let invalid = RemoteToolRegistration(
      address: nvim().address, registrationID: "r", registrationGeneration: 1,
      capabilityID: "capability", cwd: "/project", capabilities: ["action.run"]
    )
    #expect(throws: RemoteToolBridgeError.invalidSnapshot) {
      try bridge.accept(encode([invalid]), now: now)
    }
  }

  @Test func tmuxSelectionRequiresAdvertisedOpaqueTarget() throws {
    var bridge = RemoteToolBridge(address: address)
    let registration = RemoteToolRegistration(
      address: RemoteToolContextAddress(
        session: address, toolKind: .tmux,
        toolInstanceID: "tmux", toolGeneration: 1),
      registrationID: "r", registrationGeneration: 1, capabilityID: "capability", cwd: "/project",
      tmux: RemoteTmuxIdentity(
        serverID: "server", sessionID: "$1", windowID: "@1", paneID: "%1",
        targets: [RemoteTmuxTarget(kind: .pane, id: "%2", name: "second")]),
      capabilities: ["tmux.select"]
    )
    try bridge.accept(encode([registration]), now: now)
    try bridge.validate(
      RemoteToolActionRequest(
        registration: registration, method: .selectTmux,
        targetKind: .pane, targetID: "%2"), now: now)
    #expect(throws: RemoteToolBridgeError.unsupportedAction) {
      try bridge.validate(
        RemoteToolActionRequest(
          registration: registration, method: .selectTmux,
          targetKind: .pane, targetID: "%3"), now: now)
    }
  }

  @Test func snapshotBoundsRejectFloodAndDuplicateRegistration() throws {
    var bridge = RemoteToolBridge(address: address)
    #expect(throws: RemoteToolBridgeError.invalidSnapshot) {
      try bridge.accept(encode(Array(repeating: nvim(), count: 33)), now: now)
    }
    #expect(throws: RemoteToolBridgeError.invalidSnapshot) {
      try bridge.accept(encode([nvim(), nvim()]), now: now)
    }
    #expect(throws: RemoteToolBridgeError.invalidSnapshot) {
      try bridge.accept(Data(repeating: 0x20, count: 65537), now: now)
    }
  }

  @Test func rejectsUnknownNestedAuthorityFieldsAndDuplicateKeys() throws {
    let valid = try encode([nvim()])
    for key in ["address", "registrations"] {
      var object = try #require(JSONSerialization.jsonObject(with: valid) as? [String: Any])
      if key == "address" {
        var nested = try #require(object[key] as? [String: Any])
        nested["command"] = "ignored-command"
        object[key] = nested
      } else {
        var nested = try #require(object[key] as? [[String: Any]])
        nested[0]["credentials"] = "ignored-credential"
        object[key] = nested
      }
      var bridge = RemoteToolBridge(address: address)
      #expect(throws: RemoteToolBridgeError.invalidSnapshot) {
        try bridge.accept(JSONSerialization.data(withJSONObject: object), now: now)
      }
    }
    let text = try #require(String(data: valid, encoding: .utf8))
    let duplicate = text.replacingOccurrences(
      of: "\"toolGeneration\":1",
      with:
        "\"toolGeneration\":1,\"toolGeneration\":2")
    var bridge = RemoteToolBridge(address: address)
    #expect(throws: RemoteToolBridgeError.invalidSnapshot) {
      try bridge.accept(Data(duplicate.utf8), now: now)
    }
  }

  @Test func acceptsSnapshotProducedByGoHelper() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let path = root.appendingPathComponent(
      "RemoteHelpers/ibudo-remote/testdata/protocol-v1/tool-snapshot.json")
    let payload = try Data(contentsOf: path)
    let session = RemoteToolSessionAddress(
      remoteCapabilitySessionID: "11111111-1111-1111-1111-111111111111",
      paneContentID: "22222222-2222-2222-2222-222222222222",
      connectionGeneration: "33333333-3333-3333-3333-333333333333")
    var bridge = RemoteToolBridge(address: session)
    try bridge.accept(payload, now: now)
    let registrations = try #require(bridge.snapshot?.registrations)
    #expect(registrations.count == 2)
    let nvim = try #require(registrations.first(where: { $0.address.toolKind == .nvim }))
    let tmux = try #require(registrations.first(where: { $0.address.toolKind == .tmux }))
    #expect(nvim.isCurrent)
    #expect(tmux.isCurrent)
    try bridge.validate(
      RemoteToolActionRequest(
        registration: nvim, method: .openNvim,
        absoluteRemotePath: "/remote/project/main.go", openMode: .verticalSplit), now: now)
    try bridge.validate(
      RemoteToolActionRequest(
        registration: tmux, method: .selectTmux,
        targetKind: .pane, targetID: "%0"), now: now)
  }

  @Test func replayDiagnosticRemainsStaleAfterSnapshotInvalidation() throws {
    var bridge = RemoteToolBridge(address: address)
    let payload = try encode([nvim()], revision: 3)
    try bridge.accept(payload, now: now)
    #expect(throws: RemoteToolBridgeError.invalidSnapshot) { try bridge.accept(payload, now: now) }
    #expect(bridge.rejectionDiagnostic(for: payload) == .staleSnapshot)
    bridge.invalidate()
    #expect(throws: RemoteToolBridgeError.invalidSnapshot) { try bridge.accept(payload, now: now) }
    #expect(bridge.rejectionDiagnostic(for: payload) == .staleSnapshot)
    #expect(bridge.rejectionDiagnostic(for: Data("{}".utf8)) == .malformedSnapshot)
  }

  @Test func tmuxSubtitleAcceptsBoundedDisplayTextAndRejectsControls() throws {
    for subtitle in ["Current pane in editor", "bad\nsubtitle", String(repeating: "x", count: 257)]
    {
      let registration = RemoteToolRegistration(
        address: RemoteToolContextAddress(
          session: address,
          toolKind: .tmux, toolInstanceID: "tmux", toolGeneration: 1),
        registrationID: "r", registrationGeneration: 1, capabilityID: "capability",
        tmux: RemoteTmuxIdentity(
          serverID: "server", sessionID: "$1", windowID: "@1", paneID: "%1",
          targets: [RemoteTmuxTarget(kind: .pane, id: "%1", name: "Editor", subtitle: subtitle)]),
        capabilities: ["tmux.select"])
      var bridge = RemoteToolBridge(address: address)
      if subtitle == "Current pane in editor" {
        try bridge.accept(encode([registration]), now: now)
        #expect(bridge.snapshot?.registrations.first?.tmux?.targets.first?.subtitle == subtitle)
      } else {
        #expect(throws: RemoteToolBridgeError.invalidSnapshot) {
          try bridge.accept(encode([registration]), now: now)
        }
      }
    }
  }

  private func nvim(generation: UInt64 = 1, path: String = "/project/main.swift")
    -> RemoteToolRegistration
  {
    RemoteToolRegistration(
      address: RemoteToolContextAddress(
        session: address, toolKind: .nvim,
        toolInstanceID: "nvim", toolGeneration: generation),
      registrationID: "registration", registrationGeneration: generation,
      capabilityID: "capability",
      cwd: "/project", capabilities: ["nvim.open"], currentFile: path, buffers: [path]
    )
  }

  private func encode(_ registrations: [RemoteToolRegistration], revision: UInt64 = 1) throws
    -> Data
  {
    try JSONEncoder().encode(
      RemoteToolSnapshotEvent(address: address, revision: revision, registrations: registrations))
  }
}
