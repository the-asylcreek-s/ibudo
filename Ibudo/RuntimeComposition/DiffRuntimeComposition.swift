import AppKit
import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoDiffRuntime
import IbudoWebAssets

struct UnavailableDiffDocumentProvider: DiffDocumentProviding {
  func beginDocumentRequest(
    _ request: DiffDocumentRequest
  ) -> any DiffDocumentProviderOperation {
    let operation = DiffDocumentProviderOperationTicket(request: request)
    let reason =
      "Repository diff content is unavailable until the Git Changes workflow provides it."
    let file = DiffFile(
      fileID: "unavailable",
      displayPath: "Changes",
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
        renderPolicy: DiffRendererBridgeBudgets.default.renderPolicy,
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
      do {
        let catalog = try inputs.assetCatalog()
        sessionFactory = DiffRendererWebKitRuntimeSessionFactory(
          source: DiffRendererSchemeAssetSource(catalog: catalog),
          budgets: inputs.budgets,
          intentConsumer: RuntimeDiffRendererIntentConsumer(
            runtimeReference: foundation.runtimeReference,
            fallback: inputs.intentConsumer),
          diagnostics: diagnostics,
          webViewFactory: inputs.webViewFactory
        )
      } catch {
        sessionFactory = UnavailableDiffRendererRuntimeSessionFactory()
      }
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

    guard let draft = DiffRuntimeActivityDraftFactory.draft(for: event) else { return }
    _ = try? foundation.activityEventStore.append(draft)
  }
}

private struct RuntimeDiffRendererIntentConsumer: DiffRendererIntentConsuming {
  let runtimeReference: RuntimeReference
  let fallback: any DiffRendererIntentConsuming

  func consume(_ intent: DiffRendererIntent, identity: DiffRendererIdentity) async {
    let routed = await MainActor.run {
      guard let runtime = runtimeReference.runtime else { return nil as Bool? }
      return runtime.consumeChangesRendererIntent(intent, identity: identity)
    }
    if routed == nil { await fallback.consume(intent, identity: identity) }
  }
}

@MainActor
private struct UnavailableDiffRendererRuntimeSessionFactory:
  DiffRendererRuntimeSessionCreating
{
  func makeSession(paneID _: String) -> any DiffRendererRuntimeSession {
    UnavailableDiffRendererRuntimeSession()
  }
}

@MainActor
private final class UnavailableDiffRendererRuntimeSession: DiffRendererRuntimeSession {
  let hostView = NSView()
  var contentProcessTerminationHandler: (@MainActor () -> Void)?

  func render(_: DiffDocument, identity _: DiffRendererIdentity) async throws {
    throw DiffRendererBridgeError.unavailableDocument
  }

  func setVisible(_: Bool) {}

  func focus() -> DiffRendererFocusOutcome { .rejected }

  func release() async {}
}

enum DiffRuntimeActivityDraftFactory {
  static func draft(for event: DiffRendererDiagnosticEvent) -> ActivityEventDraft? {
    guard event.phase == .failure || event.phase == .recovery else { return nil }
    return ActivityEventDraft(
      category: .git,
      eventType: "git.diff_renderer.\(event.phase.rawValue)",
      severity: event.phase == .failure ? .error : .success,
      status: event.phase == .failure ? .failed : .recovered,
      summary: event.phase == .failure
        ? "Changes renderer entered a degraded state."
        : "Changes renderer recovered.",
      diagnosticCode: event.failureCode,
      recovery: event.phase == .failure ? .retryable : .autoRecovered,
      attentionState: event.phase == .failure ? .unread : .none
    )
  }
}
