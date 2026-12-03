import AppKit
import IbudoAppShell
import IbudoCommands
import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoDiffRuntime

struct UnavailableDiffDocumentProvider: DiffDocumentProviding {
  func beginDocumentRequest(
    _ request: DiffDocumentRequest
  ) -> any DiffDocumentProviderOperation {
    let operation = DiffDocumentProviderOperationTicket(request: request)
    let reason =
      "Repository diff content is unavailable until the Git Diff workflow provides it."
    let file = DiffFile(
      fileID: "unavailable",
      displayPath: "Diff",
      oldDisplayPath: nil,
      status: .unknown,
      stats: DiffStats(additions: 0, deletions: 0),
      language: nil,
      isBinary: false,
      isGenerated: false,
      sizeClass: .unrenderable,
      sizeReasons: [],
      hunks: nil,
      fallback: .unavailable(reason: reason)
    )
    operation.succeed(
      document: DiffDocument(
        documentID: request.documentID,
        sourceKey: "unavailable",
        generation: request.generation,
        files: [file],
        summary: DiffDocumentSummary(filesChanged: 1, additions: 0, deletions: 0),
        renderPolicy: DiffRenderPolicy(boundedFallbackBytes: 262_144),
        capabilities: .disabled
      ),
      failure: nil
    )
    return operation
  }
}

@MainActor
struct DiffRuntimeAssembly {
  let runtimeStore: DiffRendererRuntimeStore
  let documentProviderFactory: DiffRuntimeCoordinator.DocumentProviderFactory?
}

@MainActor
enum DiffRuntimeComposition {
  static func makeAssembly(
    inputs: RuntimeLaunchInputs.Diff,
    foundation: RuntimeLaunchFoundationAssembly
  ) -> DiffRuntimeAssembly {
    let diagnostics = DiffRendererDiagnostics { event in
      Task { @MainActor in
        record(event, foundation: foundation)
      }
    }
    let sessionFactory: any DiffRendererRuntimeSessionCreating
    if let supplied = inputs.sessionFactory {
      sessionFactory = supplied
    } else {
      sessionFactory = NativeDiffPaneSessionFactory(
        intentConsumer: RuntimeDiffRendererIntentConsumer(
          runtimeReference: foundation.runtimeReference,
          fallback: inputs.intentConsumer),
        dispatch: { request in
          foundation.runtimeReference.runtime?.dispatchDiffPaneToolbarAction(request)
            ?? .unavailable(DiffPaneActionHandlers.missingRuntime())
        },
        supportProvider: { identity in
          foundation.runtimeReference.runtime?.diffRuntimeCoordinator.nativeDiffSupport(identity: identity)
        }, connectionProvider: { paneID in
          foundation.runtimeReference.runtime?.diffRuntimeCoordinator.nativeDiffConnection(paneID: paneID)
        }, scopeProvider: { paneID in
          foundation.runtimeReference.runtime?.diffRuntimeCoordinator.nativeDiffScope(paneID: paneID)
        })
    }
    let store = DiffRendererRuntimeStore { paneID, provider in
      let handle = DiffRendererRuntimeHandle(
        paneID: paneID,
        sessionFactory: sessionFactory,
        documentProvider: provider,
        diagnostics: diagnostics
      )
      handle.setFocusRealizedHandler { paneID, windowID in
        foundation.runtimeReference.runtime?.focusTransitionCoordinator.realizePendingPaneFocus(
          PaneContentID(paneID), windowID: windowID)
      }
      return handle
    }
    return DiffRuntimeAssembly(
      runtimeStore: store,
      documentProviderFactory: inputs.documentProviderFactory)
  }

  private static func record(
    _ event: DiffRendererDiagnosticEvent,
    foundation: RuntimeLaunchFoundationAssembly
  ) {
    foundation.traceRecorder.startSpan(
      name: "diff.renderer.\(event.phase.rawValue)",
      category: .paneLifecycle,
      attributes: [
        "diff.phase": .string(event.phase.rawValue),
        "diff.failure_code": event.failureCode.map {
          RuntimeTraceAttributeValue.string($0)
        } ?? .null,
        "diff.generation": event.generation.map {
          RuntimeTraceAttributeValue.number(Double($0))
        } ?? .null,
      ]
    ).finish(status: event.phase == .failure ? .failed : .succeeded)

    let paneID = PaneContentID(event.paneID)
    let runtime = foundation.runtimeReference.runtime
    let owner = runtime?.paneOwner(for: paneID)
    let pane = owner?.tabStore.tabs.first { $0.id == owner?.workspaceTabID }?
      .paneContents.first { $0.id == paneID }
    let changes = runtime?.diffRuntimeCoordinator.diffContext(for: paneID) ?? pane?.diffContext
    let isLocal = changes?.repositoryID.endpoint == .local
    let hostAlias: String?
    if case .ssh(let identity) = changes?.repositoryID.endpoint { hostAlias = identity.displayLabel }
    else { hostAlias = nil }
    let context = ActivityEventContext(
      workspaceID: owner?.workspaceID, workspaceTabID: owner?.workspaceTabID,
      paneID: paneID, paneKind: .diff,
      paneTitle: isLocal ? pane?.effectiveTitle : nil, repoPath: isLocal ? changes?.repoRoot : nil,
      hostAlias: hostAlias,
      scopeType: .pane, scopeID: event.paneID)
    guard let draft = DiffRuntimeActivityDraftFactory.draft(for: event, context: context) else { return }
    try? foundation.activityEventStore.submit(draft)
  }
}

private struct RuntimeDiffRendererIntentConsumer: DiffRendererIntentConsuming {
  let runtimeReference: RuntimeReference
  let fallback: any DiffRendererIntentConsuming

  func consume(_ intent: DiffRendererIntent, identity: DiffRendererIdentity) async {
    let routed = await MainActor.run {
      guard let runtime = runtimeReference.runtime else { return nil as Bool? }
      return runtime.consumeDiffRendererIntent(intent, identity: identity)
    }
    if routed == nil { await fallback.consume(intent, identity: identity) }
  }
}

enum DiffRuntimeActivityDraftFactory {
  static func draft(for event: DiffRendererDiagnosticEvent,
    context: ActivityEventContext? = nil) -> ActivityEventDraft? {
    guard event.phase == .failure || event.phase == .recovery else { return nil }
    return ActivityEventDraft(
      category: .git,
      eventType: "git.diff_renderer.\(event.phase.rawValue)",
      severity: event.phase == .failure ? .error : .success,
      status: event.phase == .failure ? .failed : .recovered,
      summary: event.phase == .failure
        ? "Diff renderer entered a degraded state."
        : "Diff renderer recovered.",
      diagnosticCode: event.failureCode,
      recovery: event.phase == .failure ? .retryable : .autoRecovered,
      attentionState: event.phase == .failure ? .unread : .none,
      context: context ?? ActivityEventContext(paneID: PaneContentID(event.paneID), paneKind: .diff,
        scopeType: .pane, scopeID: event.paneID)
    )
  }
}
