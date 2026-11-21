import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices

typealias LocalControlPaletteSearch =
  @MainActor (RootSearchQuery, ActionContextSnapshot, Int) async throws -> [RootSearchRow]

@MainActor
final class LocalControlReads {
  weak var gitStore: GitFocusedRepoRuntimeStore?
  var search: LocalControlPaletteSearch?
  private let localGit = GitRepositoryRefreshService(repositoryStore: GitRepositoryStore())

  func gitStatus(
    path: String?, context: ActionContextSnapshot?
  ) async throws -> [String: LocalControlJSONValue] {
    let requestID = GitRequestID(UUID().uuidString)
    if let path {
      let local = await GitRepositoryResolver().resolve(path: path, requestID: requestID)
      guard let localRepositoryID = local.repositoryID else {
        return LocalControlReadProjection.gitUnavailable(
          reason: local.error?.code.rawValue ?? "not_a_repository")
      }
      // The owning server supplies the same canonical identity used by the sidebar.
      let resolved = await gitStore?.resolver(localRepositoryID.root, requestID) ?? local
      guard let repositoryID = resolved.repositoryID else {
        return LocalControlReadProjection.gitUnavailable(
          reason: resolved.error?.code.rawValue ?? "not_a_repository")
      }
      let service = try await gitStore?.executionRuntime?.localReadService(for: repositoryID)
      return try await status(repositoryID, service: service ?? localGit, requestID: requestID)
    }

    guard let context, let pane = context.lastTerminalLikePane else {
      return LocalControlReadProjection.gitUnavailable(reason: "no_terminal_context")
    }
    if let store = gitStore,
      let workspaceID = context.workspace?.id, let tabID = context.workspaceTab?.id
    {
      if let model = store.models[tabID], store.sourceActionContext(context, matches: model),
        let bundle = model.executionBundle
      {
        return try await status(bundle.repositoryID, service: bundle.refresh, requestID: requestID)
      }
      if let runtime = store.executionRuntime,
        let target = store.target(from: context, workspaceID: workspaceID, workspaceTabID: tabID)
      {
        let execution = try await runtime.resolveForRead(target, requestID: requestID)
        if let bundle = execution.bundle {
          return try await status(
            bundle.repositoryID, service: bundle.refresh, requestID: requestID)
        }
        return unavailable(execution.discovery)
      }
    }
    guard pane.resolvedTerminalContext?.paneKind != .sshTerminal, pane.remoteCWD == nil else {
      return LocalControlReadProjection.gitUnavailable(reason: "remote_git_unavailable")
    }
    guard let cwd = pane.localCWD else {
      return LocalControlReadProjection.gitUnavailable(reason: "no_terminal_context")
    }
    let discovery = try await GitRepositoryDiscoveryService().discover(
      in: GitRepositoryDiscoveryContext(path: cwd, endpoint: .local), requestID: requestID)
    guard let repositoryID = discovery.selectedRepositoryID else {
      return unavailable(discovery)
    }
    return try await status(repositoryID, service: localGit, requestID: requestID)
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
  func readResponse(
    request: LocalControlRequest, intent: LocalControlEndpointIntent
  ) async -> (response: LocalControlResponse, targetHandles: [String: String]) {
    guard LocalControlActionAllowlist.allowsEndpointIntent(intent),
      let payload = request.readPayload
    else {
      return (.failure(requestID: request.requestID, code: .controlUnavailable), [:])
    }
    var context: ActionContextSnapshot?
    var handles: [String: String] = [:]
    if request.address != nil {
      switch bridge.resolver.resolve(address: request.address, freshness: .none) {
      case .failure(let error):
        return (failure(requestID: request.requestID, error: error), [:])
      case .success(let target):
        handles = target.canonicalTargetHandles
        if let contextPreflight {
          context = await contextPreflight(target.actionContext)
        } else {
          context = target.actionContext
        }
      }
    }
    do {
      let body: [String: LocalControlJSONValue]
      switch payload {
      case .gitStatus(let path):
        body = try await reads.gitStatus(path: path, context: context)
      case .searchQuery(let query, let limit):
        guard let context, let search = reads.search else {
          return (.failure(requestID: request.requestID, code: .controlUnavailable), handles)
        }
        body = try await LocalControlReadProjection.searchResults(
          search(RootSearchQuery(query), context, limit))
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
