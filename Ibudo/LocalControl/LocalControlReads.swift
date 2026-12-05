import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices

typealias LocalControlPaletteSearch =
  @MainActor (RootSearchQuery, ActionContextSnapshot, Int, PaletteScope?) async throws
    -> [RootSearchRow]

/// The palette's forwarded search, read through the graph's owner.
typealias LocalControlForwardedSearch =
  @MainActor (RootSearchQuery, ForwardedWorkspaceGraph, ActionContextSnapshot, Int, PaletteScope?)
  async -> LocalControlForwardedSearchOutcome

/// Rows, or why nothing was searched: a refusal is never an empty result.
enum LocalControlForwardedSearchOutcome {
  case rows([RootSearchRow])
  case unavailable(ActionUnavailable)
}

@MainActor
final class LocalControlReads {
  weak var gitStore: GitFocusedRepoRuntimeStore?
  var search: LocalControlPaletteSearch?
  var forwardedSearch: LocalControlForwardedSearch?
  private let localGit = GitRepositoryRefreshService(repositoryStore: GitRepositoryStore())

  /// A control request addresses a pane, which need not be the focused one.
  static func addressed(_ context: ActionContextSnapshot) -> ActionContextSnapshot {
    var addressed = context
    addressed.selectedPane = context.deliveryTargetPane ?? context.selectedPane
    return addressed
  }

  func gitStatus(context raw: ActionContextSnapshot) async throws -> [String: LocalControlJSONValue] {
    let context = Self.addressed(raw)
    guard !Self.isRemote(context) else {
      return LocalControlReadProjection.gitUnavailable(reason: "remote_git_unavailable")
    }
    let cwd: String
    if let gitStore {
      switch gitStore.focusedSource(context) {
      case .unavailable(let reason):
        return LocalControlReadProjection.gitUnavailable(reason: reason.rawValue)
      case .source(let source):
        guard source.remote == nil else {
          return LocalControlReadProjection.gitUnavailable(reason: "remote_git_unavailable")
        }
        cwd = source.cwd
      }
    } else {
      guard let pane = context.lastTerminalLikePane, pane.id == context.selectedPane?.id,
        let localCWD = pane.localCWD
      else { return LocalControlReadProjection.gitUnavailable(reason: "no_terminal_context") }
      cwd = localCWD
    }
    let requestID = GitRequestID(UUID().uuidString)
    if let store = gitStore,
      let workspaceID = context.workspace?.id, let tabID = context.workspaceTab?.id
    {
      if let model = store.models[tabID], store.sourceActionContext(context, matches: model),
        let bundle = model.executionBundle, bundle.repositoryID.endpoint == .local
      {
        return try await status(bundle.repositoryID, service: bundle.refresh, requestID: requestID)
      }
      if let runtime = store.executionRuntime,
        let target = store.target(from: context, workspaceID: workspaceID, workspaceTabID: tabID),
        target.endpoint == nil || target.endpoint == .local
      {
        let execution = try await runtime.resolveForRead(target, requestID: requestID)
        if let bundle = execution.bundle {
          return try await status(
            bundle.repositoryID, service: bundle.refresh, requestID: requestID)
        }
        return unavailable(execution.discovery)
      }
    }
    let discovery = try await GitRepositoryDiscoveryService().discover(
      in: GitRepositoryDiscoveryContext(path: cwd, endpoint: .local), requestID: requestID)
    guard let repositoryID = discovery.selectedRepositoryID else {
      return unavailable(discovery)
    }
    return try await status(repositoryID, service: localGit, requestID: requestID)
  }

  static func isRemote(_ context: ActionContextSnapshot) -> Bool {
    guard let selected = context.selectedPane else { return false }
    let pane = context.lastTerminalLikePane?.id == selected.id ? context.lastTerminalLikePane : nil
    return selected.kind == .sshTerminal
      || pane?.resolvedTerminalContext?.paneKind == .sshTerminal
      || pane?.resolvedTerminalContext?.remoteCWD != nil || pane?.remoteCWD != nil
  }

  private func unavailable(
    _ discovery: GitRepositoryDiscoveryResult
  ) -> [String: LocalControlJSONValue] {
    LocalControlReadProjection.gitUnavailable(
      reason: discovery.error?.code.rawValue
        ?? (discovery.repositories.isEmpty ? "not_a_repository" : "repository_selection_required"))
  }

  private func status(
    _ repositoryID: GitRepositoryID, service: GitRepositoryRefreshService, requestID: GitRequestID
  ) async throws -> [String: LocalControlJSONValue] {
    let snapshot = try await service.readWorkingTree(
      repoRoot: repositoryID.root, requestID: requestID
    ).get()
    return LocalControlReadProjection.gitStatus(
      repositoryID: repositoryID, branch: snapshot.branch, workingTree: snapshot.workingTree)
  }
}

extension LocalControlEndpoint {
  private func gitStatusResponse(
    _ status: [String: LocalControlJSONValue], requestID: String, target: [String: String]
  ) -> LocalControlResponse {
    var body = status
    var response = LocalControlResponse.success(requestID: requestID, data: body, target: target)
    let pathKeys = ["staged", "unstaged", "untracked", "conflicted"]
    while response.encoded().count > LocalControlSocketServer.maxResponseBytes {
      var removedPaths = false
      for key in pathKeys {
        guard case .array(let paths) = body[key], !paths.isEmpty else { continue }
        body[key] = .array(Array(paths.prefix(paths.count / 2)))
        removedPaths = true
      }
      guard removedPaths else { break }
      body["truncated"] = .bool(true)
      response = .success(requestID: requestID, data: body, target: target)
    }
    return response
  }

  func readResponse(
    request: LocalControlRequest, intent: LocalControlEndpointIntent
  ) async -> (response: LocalControlResponse, targetHandles: [String: String]) {
    guard LocalControlActionAllowlist.allowsEndpointIntent(intent),
      let payload = request.readPayload
    else {
      return (.failure(requestID: request.requestID, code: .controlUnavailable), [:])
    }
    let target: LocalControlResolvedTarget
    switch bridge.resolver.resolve(address: request.address, freshness: .none) {
    case .failure(let error):
      return (failure(requestID: request.requestID, error: error), [:])
    case .success(let resolved):
      target = resolved
    }
    let handles = target.canonicalTargetHandles
    let appBootID = identity.appBootID
    let contextGeneration = identity.contextGeneration
    let context: ActionContextSnapshot
    if payload == .gitStatus && LocalControlReads.isRemote(LocalControlReads.addressed(target.actionContext)) {
      context = target.actionContext
    } else if let contextPreflight {
      context = await contextPreflight(target.actionContext)
    } else {
      context = target.actionContext
    }
    do {
      let body: [String: LocalControlJSONValue]
      switch payload {
      case .gitStatus:
        let status = try await reads.gitStatus(context: context)
        return (gitStatusResponse(status, requestID: request.requestID, target: handles), handles)
      case .searchQuery(let query, let limit, let scope):
        let paletteScope = scope.flatMap(PaletteScopes.scope(id:))
        let rows: [RootSearchRow]
        if case .forwarded(let graph) = RemoteServersRuntime.actionTarget {
          guard let forwardedSearch = reads.forwardedSearch else {
            return (.failure(requestID: request.requestID, code: .controlUnavailable), handles)
          }
          switch await forwardedSearch(RootSearchQuery(query), graph, context, limit, paletteScope) {
          case .rows(let found): rows = found
          case .unavailable(let refusal):
            return (
              .localControlDispatchResponse(
                requestID: request.requestID, result: .unavailable(refusal)), handles
            )
          }
        } else if let search = reads.search {
          rows = try await search(RootSearchQuery(query), context, limit, paletteScope)
        } else {
          return (.failure(requestID: request.requestID, code: .controlUnavailable), handles)
        }
        body = LocalControlReadProjection.searchResults(
          rows, registry: bridge.dispatcher.registry
        ) { actionID in
          bridge.replayAddress(
            for: actionID, target: target, appBootID: appBootID,
            contextGeneration: contextGeneration)
        }
      }
      return (.success(requestID: request.requestID, data: body, target: handles), handles)
    } catch let error as GitContractError {
      return (
        .failure(
          requestID: request.requestID, code: .controlUnavailable,
          diagnosticCode: error.code.rawValue
        ), handles
      )
    } catch {
      let code: LocalControlErrorCode = error is CancellationError ? .timeout : .internalError
      return (.failure(requestID: request.requestID, code: code), handles)
    }
  }
}
