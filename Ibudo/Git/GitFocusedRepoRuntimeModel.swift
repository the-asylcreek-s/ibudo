import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import Observation

typealias GitFocusedRepoRuntimeResolver =
  @Sendable (String, GitRequestID) async -> GitRepositoryResolution

extension GitFocusedRepoState {
  var resolvedContext: GitFocusedRepoContext? {
    switch self {
    case .resolved(let context):
      context
    case .refreshFailed(let context, _):
      context
    case .unavailable, .resolving:
      nil
    }
  }
}

@MainActor
@Observable
final class GitFocusedRepoRuntimeModel {
  private(set) var workspaceID: WorkspaceID
  private(set) var workspaceTabID: WorkspaceTabID
  private(set) var state: GitFocusedRepoState = .unavailable(
    GitFocusedRepoUnavailableState(reason: .noTerminalContext)
  )
  private(set) var isClosed = false

  @ObservationIgnored private let resolver: GitFocusedRepoRuntimeResolver
  @ObservationIgnored private let traceRecorder: RuntimeTraceRecorder?
  @ObservationIgnored private var target: GitFocusedRepoTarget?
  @ObservationIgnored private var currentRequestID: GitRequestID?
  @ObservationIgnored private var contextGeneration = 0

  init(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    resolver: @escaping GitFocusedRepoRuntimeResolver,
    traceRecorder: RuntimeTraceRecorder?
  ) {
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    self.resolver = resolver
    self.traceRecorder = traceRecorder
  }

  func markUnavailable(
    _ reason: GitFocusedRepoUnavailableReason,
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID
  ) {
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    target = nil
    currentRequestID = nil
    state = .unavailable(GitFocusedRepoUnavailableState(reason: reason))
    traceState(.unavailable(reason), target: nil, requestID: nil, repoRoot: nil)
  }

  func close() {
    isClosed = true
    target = nil
    currentRequestID = nil
    state = .unavailable(GitFocusedRepoUnavailableState(reason: .noTerminalContext))
  }

  #if DEBUG
    func replaceStateForTesting(_ state: GitFocusedRepoState) {
      self.state = state
    }
  #endif

  func retargetAndResolve(_ target: GitFocusedRepoTarget) async {
    isClosed = false
    workspaceID = target.workspaceID
    workspaceTabID = target.workspaceTabID

    if let currentTarget = self.target, currentTarget.hasSameRetargetIdentity(as: target) {
      self.target = target
      return
    }

    self.target = target
    contextGeneration += 1
    let requestID = GitRequestID(UUID().uuidString)
    currentRequestID = requestID
    state = .resolving(target: target, requestID: requestID)
    traceState(.resolving, target: target, requestID: requestID, repoRoot: nil)

    let result = await resolver(target.localCWD, requestID)
    apply(result, target: target, requestID: requestID, contextGeneration: contextGeneration)
  }

  private func apply(
    _ result: GitRepositoryResolution,
    target: GitFocusedRepoTarget,
    requestID: GitRequestID,
    contextGeneration: Int
  ) {
    guard
      !isClosed,
      currentRequestID == requestID,
      self.contextGeneration == contextGeneration,
      self.target?.hasSameRetargetIdentity(as: target) == true
    else {
      traceState(.stale, target: target, requestID: requestID, repoRoot: result.repoRoot)
      return
    }

    guard
      result.availability.state == .available,
      let repositoryID = result.repositoryID,
      let repoRoot = result.repoRoot
    else {
      let reason =
        result.error?.focusedRepoUnavailableReason
        ?? result.availability.reason?.focusedRepoUnavailableReason
        ?? .repoUnavailable
      currentRequestID = nil
      state = .unavailable(
        GitFocusedRepoUnavailableState(
          reason: reason,
          target: target,
          requestID: requestID,
          diagnosticCode: result.error?.diagnosticCode ?? reason.rawValue
        )
      )
      traceState(.unavailable(reason), target: target, requestID: requestID, repoRoot: nil)
      return
    }

    currentRequestID = nil
    let context = GitFocusedRepoContext(
      workspaceID: target.workspaceID,
      workspaceTabID: target.workspaceTabID,
      sourcePaneContentID: target.sourcePaneContentID,
      sourcePaneTitle: target.sourcePaneTitle,
      sourcePaneIndex: target.sourcePaneIndex,
      localCWD: target.localCWD,
      cwdSource: target.cwdSource,
      terminalProviderGeneration: target.terminalProviderGeneration,
      repositoryID: repositoryID,
      repoRoot: repoRoot,
      pathKind: result.pathKind.map(GitFocusedRepoPathKind.init),
      snapshot: nil,
      resolvedAt: Date(),
      requestID: requestID,
      contextGeneration: contextGeneration
    )
    state = .resolved(context)
    traceState(.resolved, target: target, requestID: requestID, repoRoot: context.repoRoot)
  }

  private enum TraceState {
    case resolving
    case resolved
    case unavailable(GitFocusedRepoUnavailableReason)
    case stale

    var name: String {
      switch self {
      case .resolving:
        "git.focused_repo.resolving"
      case .resolved:
        "git.focused_repo.resolved"
      case .unavailable:
        "git.focused_repo.unavailable"
      case .stale:
        "git.focused_repo.stale_result_discarded"
      }
    }
  }

  private func traceState(
    _ traceState: TraceState,
    target: GitFocusedRepoTarget?,
    requestID: GitRequestID?,
    repoRoot: String?
  ) {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "panel.mode": .string(PanelModeID.git.rawValue),
      "workspace.id": .string(workspaceID.rawValue),
      "workspace_tab.id": .string(workspaceTabID.rawValue),
    ]
    if let target {
      attributes["pane.id"] = .string(target.sourcePaneContentID.rawValue)
      attributes["cwd.path"] = .string(displayPath(target.localCWD))
      attributes["cwd.source"] = .string(target.cwdSource.rawValue)
      if let providerGeneration = target.terminalProviderGeneration {
        attributes["provider.generation"] = .number(Double(providerGeneration))
      }
    }
    if let requestID {
      attributes["request.id"] = .string(requestID.rawValue)
    }
    attributes["context.generation"] = .number(Double(contextGeneration))
    if let repoRoot {
      attributes["repo.root"] = .string(displayPath(repoRoot))
    }
    if case .unavailable(let reason) = traceState {
      attributes["diagnostic.code"] = .string(reason.rawValue)
    }
    traceRecorder?.startSpan(
      name: traceState.name,
      category: .asyncService,
      attributes: attributes
    ).finish()
  }

  private func displayPath(_ path: String) -> String {
    let canonical = URL(fileURLWithPath: path).standardizedFileURL.path
    guard canonical.count > 160 else {
      return canonical
    }
    return "..." + canonical.suffix(157)
  }
}

extension GitFocusedRepoTarget {
  fileprivate func hasSameRetargetIdentity(as other: GitFocusedRepoTarget) -> Bool {
    workspaceID == other.workspaceID
      && workspaceTabID == other.workspaceTabID
      && sourcePaneContentID == other.sourcePaneContentID
      && localCWD == other.localCWD
      && cwdSource == other.cwdSource
      && terminalProviderGeneration == other.terminalProviderGeneration
  }
}

extension GitFocusedRepoPathKind {
  fileprivate init(_ pathKind: GitRepositoryResolvedPathKind) {
    switch pathKind {
    case .repositoryRoot:
      self = .repositoryRoot
    case .directory:
      self = .directory
    case .file:
      self = .file
    }
  }
}
