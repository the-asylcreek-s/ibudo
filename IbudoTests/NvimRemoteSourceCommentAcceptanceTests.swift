import CryptoKit
import Foundation
@testable import IbudoAppShell
import IbudoCore
import IbudoDiagnostics
import IbudoStorage
@testable import IbudoTerminalRuntime
import XCTest

@MainActor
final class NvimRemoteSourceCommentAcceptanceTests: XCTestCase {
  func testRemoteTUICommentAcknowledgesComposerInOriginTab() async throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["IBUDO_SSH_REMOTE_CAPABILITY_ACCEPTANCE"] == "1")
    let fixture = try SSHOpenSSHFixture.make()
    addTeardownBlock { try fixture.cleanup() }
    let sessions = try fixture.makeRemoteCWDAcceptanceFixture()
    let capability = sessions.capability
    let resources = try resourceRoot(defaultRoot: capability.bundleRootURL)
    let adapter = sessions.makeAdapter()
    var projection: WorkspaceTabActionContextProjection?
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }), copyToPasteboard: { _ in },
      sessionPersistenceScheduler: EnvironmentSessionPersistenceScheduler(),
      defaultTerminalCWD: "/local",
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      sshRemoteCapabilityRuntimeFactory: {
        SSHRemoteCapabilityRuntimeCoordinator(
          bundleRootURL: resources,
          resolver: SSHCapabilityLaunchResolver(
            argvBuilder: SSHCapabilityArgvBuilder(executablePath: capability.sshExecutablePath)))
      }, workspaceProjectionInvalidationObserver: { projection?.refresh() })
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
    let shellTarget = try XCTUnwrap(
      runtime.refreshedTerminalLikeContext(paneID: paneID, tabID: originID)?
        .resolvedTerminalContext?.contextTarget)
    let remoteLocation = try RemoteFileLocation(
      sourcePaneContentID: paneID, launchIdentity: capability.profileIdentity,
      rootPath: try XCTUnwrap(shellTarget.path),
      path: home.appendingPathComponent("unsaved.swift").path)
    let remoteRuntime = try XCTUnwrap(runtime.filePreviewRuntimeStore.remoteRuntime)
    try remoteRuntime.capture(remoteLocation, target: shellTarget)
    let priorComment = try ComposerSourceComment(
      id: .init("prior-shell-preview"), location: .remote(remoteLocation),
      lineRange: .init(startLine: 1, endLine: 1), selectedText: "earlier snapshot",
      commentText: "earlier note", remoteTarget: shellTarget)
    store.addComposerSourceComment(priorComment, for: originID)
    guard case .created(let otherID) = store.createTab() else {
      return XCTFail("tab creation failed")
    }
    projection = WorkspaceTabActionContextProjection(workspaceTabStore: store)
    let focus = store.selectedTab?.focusState
    let localComment = try ComposerSourceComment(
      id: .init("same-path-local"),
      location: LocalFileLocation(path: home.appendingPathComponent("unsaved.swift").path),
      lineRange: .init(startLine: 1, endLine: 2), selectedText: "local snapshot",
      commentText: "local note")
    store.addComposerSourceComment(localComment, for: otherID)
    let marker = home.appendingPathComponent("comment-ack")
    let script = home.appendingPathComponent("comment-test.lua")
    try #"""
    vim.opt.runtimepath:prepend(vim.env.HOME .. '/.ibudo/integrations/ibudo.nvim')
    local remote = require('ibudo.remote')
    local capture = remote.capture_comment_transport
    local submission_count = 0
    remote.capture_comment_transport = function()
      local transport, message = capture()
      if not transport then vim.fn.writefile({message}, vim.env.HOME .. '/comment-error'); return nil, message end
      return function(payload, callback)
        submission_count = submission_count + 1
        if submission_count > 1 then
          transport(payload, function(ok, reason)
            vim.fn.writefile({ok and 'accepted' or tostring(reason)}, vim.env.HOME .. '/comment-restarted')
            callback(ok, reason)
          end)
          return
        end
        transport(payload, function(ok, reason)
          if not ok then
            vim.fn.writefile({'rejected:' .. tostring(reason)}, vim.env.HOME .. '/comment-ack')
            callback(false, reason)
            return
          end
          -- Explicitly retry the same captured submission, then reject a changed ID collision.
          transport(payload, function(retry_ok, retry_reason)
            if not retry_ok then error(tostring(retry_reason)) end
            local collision = vim.deepcopy(payload)
            collision.comment_text = 'different text with the same ID'
            transport(collision, function(collision_ok, collision_reason)
              local rejected = not collision_ok and tostring(collision_reason):find('nvim_comment_id_collision', 1, true)
              vim.fn.writefile({rejected and 'accepted' or 'collision check failed'}, vim.env.HOME .. '/comment-ack')
              callback(true)
              vim.defer_fn(function()
                require('ibudo').unload()
                transport(payload, function(stale_ok)
                  vim.fn.writefile({stale_ok and 'unexpected-accepted' or 'rejected'}, vim.env.HOME .. '/comment-stale')
                end)
                vim.fn.writefile({'unloaded'}, vim.env.HOME .. '/comment-unloaded')
                require('ibudo').setup()
                vim.defer_fn(function()
                  vim.ui.input = function(_, answer) answer('replacement note') end
                  require('ibudo.comments').comment(2, 2)
                end, 1000)
              end, 2000)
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
    let comments = try XCTUnwrap(store.tabs.first { $0.id == originID }).composerState.composerDraft
      .sourceComments
    let comment = try XCTUnwrap(comments.first { $0.commentText == "remote note" })
    XCTAssertEqual(comments.count, 2)
    XCTAssertEqual(
      projection?.composerProjection(for: originID)?.composerDraft.sourceComments, comments)
    XCTAssertEqual(comments.first { $0.id == priorComment.id }, priorComment)
    XCTAssertEqual(comment.remoteTarget, shellTarget)
    let firstRegistration = try XCTUnwrap(
      runtime.refreshedTerminalLikeContext(paneID: paneID, tabID: originID)?
        .resolvedTerminalContext?.selectedRemoteTool)
    XCTAssertEqual(comment.selectedText, "unsaved first\nunsaved second")
    XCTAssertEqual(comment.commentText, "remote note")
    XCTAssertEqual(comment.location.remote?.sourcePaneContentID, paneID)
    XCTAssertEqual(comment.location.remote?.launchIdentity, capability.profileIdentity)
    XCTAssertNil(comment.location.local)
    XCTAssertEqual(
      comment.remoteTarget?.remoteCapabilitySessionID,
      runtime.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: paneID)?.sessionID)
    XCTAssertTrue(runtime.composerCommentSourceIsAvailable(comment, tabID: originID))
    XCTAssertEqual(store.selectedTabID, otherID)
    XCTAssertEqual(store.selectedTab?.focusState, focus)
    XCTAssertEqual(store.selectedTab?.composerState.composerDraft.sourceComments, [localComment])
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: home.appendingPathComponent("unsaved.swift").path))
    try await wait("Neovim unload") {
      FileManager.default.fileExists(atPath: home.appendingPathComponent("comment-unloaded").path)
    }
    XCTAssertEqual(
      try String(contentsOf: home.appendingPathComponent("comment-stale"), encoding: .utf8),
      "rejected\n")
    XCTAssertTrue(runtime.composerCommentSourceIsAvailable(comment, tabID: originID))
    try await wait("replacement Neovim registration ACK") {
      FileManager.default.fileExists(atPath: home.appendingPathComponent("comment-restarted").path)
    }
    XCTAssertEqual(
      try String(contentsOf: home.appendingPathComponent("comment-restarted"), encoding: .utf8),
      "accepted\n")
    let replacementRegistration = try XCTUnwrap(
      runtime.refreshedTerminalLikeContext(paneID: paneID, tabID: originID)?
        .resolvedTerminalContext?.selectedRemoteTool)
    XCTAssertNotEqual(firstRegistration.registrationID, replacementRegistration.registrationID)
    let finalComments = try XCTUnwrap(store.tabs.first { $0.id == originID })
      .composerState.composerDraft.sourceComments
    XCTAssertEqual(finalComments.count, 3)
    XCTAssertEqual(
      projection?.composerProjection(for: originID)?.composerDraft.sourceComments, finalComments)
    let replacement = try XCTUnwrap(finalComments.first { $0.commentText == "replacement note" })
    XCTAssertEqual(replacement.remoteTarget, shellTarget)
    XCTAssertTrue(runtime.composerCommentSourceIsAvailable(priorComment, tabID: originID))
    XCTAssertTrue(runtime.composerCommentSourceIsAvailable(comment, tabID: originID))
    XCTAssertTrue(runtime.composerCommentSourceIsAvailable(replacement, tabID: originID))
    XCTAssertEqual(
      try String(contentsOf: home.appendingPathComponent("comment-unloaded"), encoding: .utf8),
      "unloaded\n")
    runtime.terminalRuntimeRegistry.destroy(paneID)
    XCTAssertFalse(runtime.composerCommentSourceIsAvailable(comment, tabID: originID))
    try await sessions.waitUntilEnded(paneID: paneID, registry: runtime.terminalRuntimeRegistry)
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
