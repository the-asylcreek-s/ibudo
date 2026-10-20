import Foundation
import IbudoCore
import Testing

@testable import IbudoCommands

@MainActor
struct FileTreeActionSwiftPMTests {
  @Test
  func descriptorsRegisterFileTreeActionsWithExpectedSchemasAndSideEffects() throws {
    let registry = try ActionRegistry.builtIns(fileTreeActions: Self.handlers())

    let refresh = try #require(registry.descriptor(for: "file_tree.refresh"))
    let copyPath = try #require(registry.descriptor(for: "file_tree.copy_path"))
    let copyRelative = try #require(registry.descriptor(for: "file_tree.copy_relative_path"))
    let reveal = try #require(registry.descriptor(for: "file_tree.reveal_in_finder"))
    let openExternal = try #require(registry.descriptor(for: "file_tree.open_externally"))
    let dotfiles = try #require(registry.descriptor(for: "file_tree.toggle_dotfiles"))
    let noise = try #require(registry.descriptor(for: "file_tree.toggle_noise"))

    for descriptor in [refresh, copyPath, copyRelative, reveal, openExternal, dotfiles, noise] {
      #expect(descriptor.category == .fileTree)
      #expect(descriptor.context == .fileTreePanel)
      #expect(!descriptor.requiresConfirmation)
    }

    #expect(refresh.payloadSchema.fields == [
      "path": ActionPayloadField(.string, required: false),
      "remote_root_id": ActionPayloadField(.string, required: false),
    ])
    #expect(refresh.sideEffects.isEmpty)

    for descriptor in [copyPath, reveal, openExternal] {
      #expect(descriptor.payloadSchema.fields == [
        "path": ActionPayloadField(.string),
        "remote_root_id": ActionPayloadField(.string, required: false),
      ])
      #expect(descriptor.sideEffects.contains(.mutatesExternalState))
    }

    #expect(
      copyRelative.payloadSchema.fields == [
        "path": ActionPayloadField(.string),
        "root_path": ActionPayloadField(.string),
        "remote_root_id": ActionPayloadField(.string, required: false),
      ])
    #expect(copyRelative.sideEffects.contains(.mutatesExternalState))

    #expect(dotfiles.payloadSchema == .empty)
    #expect(dotfiles.sideEffects.isEmpty)
    #expect(noise.payloadSchema == .empty)
    #expect(noise.sideEffects.isEmpty)
  }

  @Test
  func handlersDispatchToInjectedOperations() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)
    let context = fileTreeContext()

    _ = handlers.refresh(ActionRequest(id: "file_tree.refresh"), context)
    _ = handlers.copyPath(
      ActionRequest(id: "file_tree.copy_path", payload: ["path": .string("/repo/README.md")]),
      context
    )
    _ = handlers.copyRelativePath(
      ActionRequest(
        id: "file_tree.copy_relative_path",
        payload: ["path": .string("/repo/Sources/App.swift"), "root_path": .string("/repo")]
      ),
      context
    )
    _ = handlers.revealInFinder(
      ActionRequest(id: "file_tree.reveal_in_finder", payload: ["path": .string("/repo")]),
      context
    )
    _ = handlers.openExternally(
      ActionRequest(id: "file_tree.open_externally", payload: ["path": .string("/repo")]),
      context
    )
    _ = handlers.toggleDotfiles(ActionRequest(id: "file_tree.toggle_dotfiles"), context)
    _ = handlers.toggleNoise(ActionRequest(id: "file_tree.toggle_noise"), context)

    #expect(recorder.events == [
      "refresh:nil",
      "copy_path:/repo/README.md",
      "copy_relative_path:/repo/Sources/App.swift:/repo",
      "reveal:/repo",
      "open_external:/repo",
      "toggle_dotfiles",
      "toggle_noise",
    ])
  }

  @Test
  func invalidPayloadsFailBeforeCallingInjectedOperations() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)

    let copy = handlers.copyPath(ActionRequest(id: "file_tree.copy_path"), fileTreeContext())
    let relative = handlers.copyRelativePath(
      ActionRequest(
        id: "file_tree.copy_relative_path",
        payload: ["path": .string("/repo/file.md")]
      ),
      fileTreeContext()
    )

    expectFailure(copy, code: "invalid_file_tree_action_payload")
    expectFailure(relative, code: "invalid_file_tree_action_payload")
    #expect(recorder.events.isEmpty)
  }

  @Test
  func rootActionAvailabilityRequiresActiveFilesPanelWithLocalRoot() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns(fileTreeActions: Self.handlers()))

    for request in rootActionRequests() {
      #expect(dispatcher.availability(request, context: fileTreeContext(rootPath: "/repo")) == .available)
      #expect(dispatcher.canDispatch(request, context: fileTreeContext(rootPath: "/repo")))
      #expect(
        dispatcher.availability(request, context: fileTreeContext(activePanelMode: .git))
          == .unavailable(
            ActionUnavailable(
              reason: "The Files panel is not active.",
              diagnosticCode: "inactive_file_tree_panel"
            )))
      #expect(!dispatcher.canDispatch(request, context: fileTreeContext(activePanelMode: .git)))
      #expect(
        dispatcher.availability(request, context: fileTreeContext())
          == .unavailable(
            ActionUnavailable(
              reason: "No local Files panel root is available.",
              diagnosticCode: "missing_file_tree_root"
            )))
      #expect(!dispatcher.canDispatch(request, context: fileTreeContext()))
      let remoteUnavailable = ActionUnavailable(
        reason: "Authenticated remote context is unavailable.",
        diagnosticCode: "remote_file_tree_unavailable")
      let localOnly = request.id == "file_tree.reveal_in_finder"
        || request.id == "file_tree.open_externally"
      #expect(
        dispatcher.availability(request, context: remoteFileTreeContext())
          == (localOnly ? .hidden(remoteUnavailable) : .unavailable(remoteUnavailable)))
      #expect(!dispatcher.canDispatch(request, context: remoteFileTreeContext()))
    }
  }

  @Test
  func toggleAvailabilityRequiresOnlyActiveFilesPanel() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns(fileTreeActions: Self.handlers()))

    for request in [
      ActionRequest(id: "file_tree.toggle_dotfiles"),
      ActionRequest(id: "file_tree.toggle_noise"),
    ] {
      #expect(dispatcher.availability(request, context: fileTreeContext()) == .available)
      #expect(dispatcher.availability(request, context: remoteFileTreeContext()) == .available)
      #expect(
        dispatcher.availability(request, context: fileTreeContext(activePanelMode: .git))
          == .unavailable(
            ActionUnavailable(
              reason: "The Files panel is not active.",
              diagnosticCode: "inactive_file_tree_panel"
            )))
    }
  }

  @Test
  func defaultFileTreeRuntimeIsUnavailable() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())

    let result = dispatcher.dispatch(
      ActionRequest(id: "file_tree.toggle_dotfiles"),
      context: fileTreeContext()
    )

    #expect(
      result == .unavailable(
        ActionUnavailable(
          reason: "File tree runtime is not available.",
          diagnosticCode: "missing_file_tree_runtime"
        )))
  }

  private static func handlers(recorder: Recorder = Recorder()) -> FileTreeActionHandlers {
    FileTreeActionHandlers(
      refresh: { target, _ in
        recorder.events.append("refresh:\(target.path ?? "nil")")
        return .succeeded
      },
      copyPath: { target, _ in
        recorder.events.append("copy_path:\(target.path ?? "nil")")
        return .succeeded
      },
      copyRelativePath: { target, _ in
        recorder.events.append("copy_relative_path:\(target.path ?? "nil"):\(target.rootPath ?? "nil")")
        return .succeeded
      },
      revealInFinder: { target, _ in
        recorder.events.append("reveal:\(target.path ?? "nil")")
        return .succeeded
      },
      openExternally: { target, _ in
        recorder.events.append("open_external:\(target.path ?? "nil")")
        return .succeeded
      },
      toggleDotfiles: { _, _ in
        recorder.events.append("toggle_dotfiles")
        return .succeeded
      },
      toggleNoise: { _, _ in
        recorder.events.append("toggle_noise")
        return .succeeded
      }
    )
  }
}

private final class Recorder: @unchecked Sendable {
  var events: [String] = []
}

private func rootActionRequests() -> [ActionRequest] {
  [
    ActionRequest(id: "file_tree.open_preview", payload: ["path": .string("/repo/README.md")]),
    ActionRequest(id: "file_tree.refresh"),
    ActionRequest(id: "file_tree.copy_path", payload: ["path": .string("/repo/README.md")]),
    ActionRequest(
      id: "file_tree.copy_relative_path",
      payload: ["path": .string("/repo/README.md"), "root_path": .string("/repo")]
    ),
    ActionRequest(id: "file_tree.reveal_in_finder", payload: ["path": .string("/repo/README.md")]),
    ActionRequest(id: "file_tree.open_externally", payload: ["path": .string("/repo/README.md")]),
  ]
}

private func fileTreeContext(
  rootPath: String? = nil,
  activePanelMode: PanelModeID? = .files
) -> ActionContextSnapshot {
  let resolved = rootPath.map {
    ResolvedTerminalContextSnapshot(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneContentID: "pane-1",
      paneKind: .terminal,
      resolvedAt: Date(timeIntervalSince1970: 0),
      localCWD: $0
    )
  }
  return ActionContextSnapshot(
    workspace: WorkspaceActionContext(id: "workspace-1", index: 0, name: "Workspace"),
    workspaceTab: WorkspaceTabContext(id: "tab-1", index: 0, title: "Main"),
    lastTerminalLikePane: resolved.map {
      TerminalLikeActionContext(
        id: "pane-1",
        sourcePaneTitle: "Terminal",
        sourcePaneIndex: 0,
        localCWD: $0.localCWD,
        remoteCWD: $0.remoteCWD?.path,
        resolvedTerminalContext: $0
      )
    },
    activePanelMode: activePanelMode
  )
}

private func remoteFileTreeContext() -> ActionContextSnapshot {
  let remote = RemoteLocation(authority: "server", path: "/srv/app", trust: .reported)
  let resolved = ResolvedTerminalContextSnapshot(
    workspaceID: "workspace-1",
    workspaceTabID: "tab-1",
    paneContentID: "pane-1",
    paneKind: .sshTerminal,
    resolvedAt: Date(timeIntervalSince1970: 0),
    remoteCWD: remote
  )
  return ActionContextSnapshot(
    workspace: WorkspaceActionContext(id: "workspace-1", index: 0, name: "Workspace"),
    workspaceTab: WorkspaceTabContext(id: "tab-1", index: 0, title: "Main"),
    lastTerminalLikePane: TerminalLikeActionContext(
      id: "pane-1",
      sourcePaneTitle: "SSH",
      sourcePaneIndex: 0,
      localCWD: resolved.localCWD,
      remoteCWD: resolved.remoteCWD?.path,
      resolvedTerminalContext: resolved
    ),
    activePanelMode: .files
  )
}

private func expectFailure(
  _ result: ActionDispatchResult,
  code: String,
  sourceLocation: SourceLocation = #_sourceLocation
) {
  guard case .failed(let failure) = result else {
    Issue.record("Expected failure, got \(result)", sourceLocation: sourceLocation)
    return
  }
  #expect(failure.diagnostic.diagnosticCode == code, sourceLocation: sourceLocation)
}
