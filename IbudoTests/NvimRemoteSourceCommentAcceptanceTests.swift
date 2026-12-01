import CryptoKit
import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage
@testable import IbudoTerminalRuntime
import XCTest

@MainActor
final class NvimRemoteSourceCommentAcceptanceTests: XCTestCase {
  func testRemoteTUICommentAcknowledgesOwnerWriteInOriginTab() async throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["IBUDO_SSH_REMOTE_CAPABILITY_ACCEPTANCE"] == "1")
    let fixture = try SSHOpenSSHFixture.make()
    addTeardownBlock { try fixture.cleanup() }
    let sessions = try fixture.makeRemoteCWDAcceptanceFixture()
    let capability = sessions.capability
    let resources = try resourceRoot(defaultRoot: capability.bundleRootURL)
    let adapter = sessions.makeAdapter()
    let identity = ServerIdentity(serverID: "comment-owner", epoch: "comment-epoch")
    let transport = CommentAcceptanceOwner(identity: identity)
    let persistence = ServerSessionPersistence(
      service: ServerSessionService(client: ServerServiceClient(transport: transport), identity: identity),
      revision: "fixture", owner: .local(clientDatabase: nil))
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }), copyToPasteboard: { _ in },
      serverSessionPersistence: persistence,
      sessionPersistenceScheduler: EnvironmentSessionPersistenceScheduler(),
      defaultTerminalCWD: "/local",
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      sshRemoteCapabilityRuntimeFactory: {
        SSHRemoteCapabilityRuntimeCoordinator(
          bundleRootURL: resources,
          resolver: SSHCapabilityLaunchResolver(
            argvBuilder: SSHCapabilityArgvBuilder(executablePath: capability.sshExecutablePath)))
      })
    let store = runtime.workspaceTabStore
    let originID = store.selectedTabID
    guard
      case .created(let paneID) = store.createSSHTerminalPane(
        launchIdentity: capability.profileIdentity)
    else {
      return XCTFail("SSH pane creation failed")
    }
    defer { runtime.terminalRuntimeRegistry.destroy(paneID) }
    let pane = try XCTUnwrap(store.selectedTab?.paneContents.first { $0.id == paneID })
    let invocation = try SSHArgvBuilder(executablePath: sessions.terminalSSHExecutablePath)
      .buildInvocation(for: capability.profileIdentity)
    _ = runtime.terminalRuntimeRegistry.prepareSSHTerminal(
      .init(
        workspaceTabID: originID, paneContentID: paneID, paneIndex: pane.displayIndex,
        launchIdentity: capability.profileIdentity, argv: invocation,
        environment: capability.clientEnvironment))
    try await wait(
      "capability ready",
      details: {
        String(describing: runtime.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: paneID))
          + " adapter=" + String(describing: adapter.launchError)
      }
    ) { runtime.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: paneID)?.state == .ready }
    let process = try XCTUnwrap(adapter.process, String(describing: adapter.launchError))
    _ = try await process.waitForPattern("[$#] ")
    let physicalHome = try XCTUnwrap(realpath(capability.remoteHomeURL.path, nil))
    defer { free(physicalHome) }
    let home = URL(fileURLWithPath: String(cString: physicalHome))
    try process.send("cd " + home.path + "\n")
    try await wait("shell source") {
      runtime.refreshedTerminalLikeContext(paneID: paneID, tabID: originID)?
        .resolvedTerminalContext?.contextTarget.path == home.path
    }
    guard case .created(let otherID) = store.createTab() else {
      return XCTFail("tab creation failed")
    }
    let focus = store.selectedTab?.focusState
    let marker = home.appendingPathComponent("comment-ack")
    let script = home.appendingPathComponent("comment-test.lua")
    try #"""
    vim.opt.runtimepath:prepend(vim.env.HOME .. '/.ibudo/integrations/ibudo.nvim')
    local remote = require('ibudo.remote')
    local capture = remote.capture_comment_transport
    remote.capture_comment_transport = function()
      local transport, message = capture()
      if not transport then return nil, message end
      return function(payload, callback)
        transport(payload, function(ok, reason)
          if not ok then
            vim.fn.writefile({'rejected:' .. tostring(reason)}, vim.env.HOME .. '/comment-ack')
            callback(false, reason)
            return
          end
          transport(payload, function(retry_ok, retry_reason)
            if not retry_ok then error(tostring(retry_reason)) end
            local collision = vim.deepcopy(payload)
            collision.comment_text = 'different text with the same ID'
            transport(collision, function(collision_ok, collision_reason)
              local rejected = not collision_ok and tostring(collision_reason):find('id_conflict', 1, true)
              vim.fn.writefile({rejected and 'accepted' or 'collision check failed'}, vim.env.HOME .. '/comment-ack')
              callback(not not rejected)
            end)
          end)
        end)
      end
    end
    vim.notify = function(message) vim.fn.writefile({tostring(message)}, vim.env.HOME .. '/comment-error') end
    vim.cmd('edit ' .. vim.fn.fnameescape(vim.env.HOME .. '/unsaved.swift'))
    vim.api.nvim_buf_set_lines(0, 0, -1, false, {'unsaved first', 'unsaved second', 'third'})
    require('ibudo').setup()
    vim.defer_fn(function()
      vim.ui.input = function(_, callback) callback(nil) end
      require('ibudo.comments').comment(1, 1)
      vim.ui.input = function(_, callback) callback('remote note') end
      vim.keymap.set('n', 'ic', require('ibudo').comment_operator, {expr = true})
      vim.api.nvim_feedkeys('ggicj', 'xt', false)
    end, 1000)
    """#.write(to: script, atomically: true, encoding: .utf8)
    try process.send("/opt/homebrew/bin/nvim -u NONE -i NONE -c 'luafile " + script.path + "'\n")
    try await wait("Neovim ACK") {
      FileManager.default.fileExists(atPath: marker.path)
        || FileManager.default.fileExists(atPath: home.appendingPathComponent("comment-error").path)
    }
    let error =
      (try? String(contentsOf: home.appendingPathComponent("comment-error"), encoding: .utf8)) ?? ""
    XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), "accepted\n", error)
    let writes = await transport.writes
    XCTAssertEqual(writes.map(\.tabID), [originID.rawValue, originID.rawValue, originID.rawValue])
    XCTAssertEqual(writes.map(\.owner), [identity, identity, identity])
    let comment = try XCTUnwrap(writes.first?.comment).sourceComment()
    XCTAssertEqual(writes.first?.comment, writes.dropFirst().first?.comment)
    XCTAssertEqual(writes.last?.comment.id, comment.id.rawValue)
    XCTAssertEqual(comment.selectedText, "unsaved first\nunsaved second")
    XCTAssertEqual(comment.commentText, "remote note")
    XCTAssertEqual(comment.location.remote?.sourcePaneContentID, paneID)
    XCTAssertEqual(comment.location.remote?.launchIdentity, capability.profileIdentity)
    XCTAssertEqual(store.selectedTabID, otherID)
    XCTAssertEqual(store.selectedTab?.focusState, focus)
    XCTAssertTrue(store.tabs.allSatisfy { $0.composerState.composerDraft.sourceComments.isEmpty })
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: home.appendingPathComponent("unsaved.swift").path))
  }

  private func resourceRoot(defaultRoot: URL) throws -> URL {
    let environment = ProcessInfo.processInfo.environment
    guard let path = environment["IBUDO_NVIM_COMMENT_RESOURCE_ROOT"], !path.isEmpty,
      !path.hasPrefix("$(")
    else { return defaultRoot }
    let root = URL(fileURLWithPath: path)
    var digest = SHA256()
    for name in ["remote-helpers", "tool-integrations"] {
      let folder = root.appendingPathComponent(name)
      let enumerator = try XCTUnwrap(
        FileManager.default.enumerator(
          at: folder,
          includingPropertiesForKeys: [.isRegularFileKey]))
      let files = enumerator.compactMap { $0 as? URL }.sorted { $0.path < $1.path }
      for file in files
      where try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
        digest.update(data: Data((String(file.path.dropFirst(root.path.count + 1)) + "\0").utf8))
        digest.update(data: try Data(contentsOf: file))
      }
    }
    let actual = digest.finalize().map { String(format: "%02x", $0) }.joined()
    guard actual == environment["IBUDO_NVIM_COMMENT_RESOURCE_DIGEST"] else {
      throw SSHOpenSSHFixture.FixtureError.unavailable(
        "Stale staged resources. Run scripts/test-nvim-remote-comments.sh again.")
    }
    return root.appendingPathComponent("remote-helpers")
  }

  private func wait(_ label: String, details: () -> String = { "" }, _ predicate: () -> Bool)
    async throws
  {
    for _ in 0..<3000 {
      if predicate() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw SSHOpenSSHFixture.FixtureError.unavailable(
      "remote comment condition timed out: \(label) \(details())")
  }
}


private actor CommentAcceptanceOwner: ServerServiceTransport {
  struct Write: Decodable {
    let workspaceTabID: String
    let comment: ServerComposerComment
  }

  struct Request: Decodable {
    let id: String
    let method: String
    let identity: ServerIdentity
    let payload: Write
  }

  private let identity: ServerIdentity
  private(set) var writes: [(tabID: String, owner: ServerIdentity, comment: ServerComposerComment)] = []

  init(identity: ServerIdentity) { self.identity = identity }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    struct Envelope: Decodable { let service: Request }
    let request = try JSONDecoder().decode(Envelope.self, from: request).service
    XCTAssertEqual(request.method, "composer.add")
    let first = writes.first?.comment
    let comment = request.payload.comment
    writes.append((request.payload.workspaceTabID, request.identity, comment))
    var response: [String: Any] = [
      "version": 1, "id": request.id, "revision": 1,
      "identity": ["serverID": identity.serverID, "epoch": identity.epoch],
    ]
    if let first, first != comment {
      response["error"] = ["code": "id_conflict", "message": "Comment ID is already in use."]
    } else {
      response["result"] = ["changed": first == nil]
    }
    return try JSONSerialization.data(withJSONObject: ["type": "service", "service": response])
  }
}
