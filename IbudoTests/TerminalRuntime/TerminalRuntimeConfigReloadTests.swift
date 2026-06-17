import AppKit
import CoreGraphics
import IbudoCore
import XCTest

@testable import IbudoTerminalRuntime

@MainActor
final class TerminalRuntimeConfigReloadTests: XCTestCase {
  func testReloadUpdatesLiveHandleWithoutReprepare() {
    let adapter = RecordingReloadingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let paneID = PaneContentID("pane-1")
    _ = registry.prepareLocalTerminal(.fixture(paneContentID: paneID))

    let result = registry.reloadConfiguration(
      EffectiveTerminalConfiguration(
        contents: "font-size = 19\n",
        fingerprint: "font-19",
        layerNames: ["ibudo_toml"]
      ),
      for: paneID,
      source: .explicitAction
    )

    XCTAssertEqual(result, .applied(paneID, fingerprint: "font-19"))
    XCTAssertEqual(adapter.prepareCallCount, 1)
    XCTAssertEqual(adapter.reloadCallCount, 1)
  }

  func testFailedReloadKeepsPreviousConfig() {
    let adapter = RecordingReloadingTerminalRuntimeAdapter(
      reloadResult: .failed(
        TerminalConfigReloadFailure(
          paneContentID: "pane-1",
          diagnosticCode: "terminal_config_runtime_rejected",
          message: "invalid config"
        )))
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let paneID = PaneContentID("pane-1")
    _ = registry.prepareLocalTerminal(
      .fixture(
        paneContentID: paneID,
        effectiveConfiguration: EffectiveTerminalConfiguration(
          contents: "font-size = 14\n",
          fingerprint: "font-14",
          layerNames: ["ibudo_toml"]
        )))

    let result = registry.reloadConfiguration(
      EffectiveTerminalConfiguration(
        contents: "not-a-real-option = true\n",
        fingerprint: "bad",
        layerNames: ["ibudo_toml"]
      ),
      for: paneID,
      source: .explicitAction
    )

    XCTAssertEqual(result.failure?.diagnosticCode, "terminal_config_runtime_rejected")
    XCTAssertEqual(adapter.lastAcceptedFingerprint, "font-14")
    XCTAssertEqual(adapter.lastAcceptedContents, "font-size = 14\n")
  }

  func testReloadTraceDoesNotRecordFullConfigContents() {
    var events: [TerminalRuntimeTraceEvent] = []
    let registry = TerminalRuntimeRegistry(adapter: RecordingReloadingTerminalRuntimeAdapter()) {
      events.append($0)
    }
    let paneID = PaneContentID("pane-1")
    _ = registry.prepareLocalTerminal(.fixture(paneContentID: paneID))

    _ = registry.reloadConfiguration(
      EffectiveTerminalConfiguration(
        contents: "env = SECRET_TOKEN=value\nfont-size = 20\n",
        fingerprint: "fingerprint-20",
        layerNames: ["ibudo_toml", "runtime_overrides"]
      ),
      for: paneID,
      source: .explicitAction
    )

    let text = events.flatMap(\.attributes.values).joined(separator: " ")
    XCTAssertTrue(text.contains("fingerprint-20"))
    XCTAssertTrue(text.contains("ibudo_toml"))
    XCTAssertTrue(text.contains("runtime_overrides"))
    XCTAssertFalse(text.contains("SECRET_TOKEN"))
    XCTAssertFalse(text.contains("font-size = 20"))
  }

  func testFailedReloadTraceRecordsSpecificDiagnosticWithoutConfigContents() {
    var events: [TerminalRuntimeTraceEvent] = []
    let registry = TerminalRuntimeRegistry(
      adapter: RecordingReloadingTerminalRuntimeAdapter(
        reloadResult: .failed(
          TerminalConfigReloadFailure(
            paneContentID: "pane-1",
            diagnosticCode: "terminal_config_reload_unsupported",
            message: "unsupported reload"
          )))
    ) {
      events.append($0)
    }
    let paneID = PaneContentID("pane-1")
    _ = registry.prepareLocalTerminal(.fixture(paneContentID: paneID))

    _ = registry.reloadConfiguration(
      EffectiveTerminalConfiguration(
        contents: "env = SECRET_TOKEN=value\nfont-size = 20\n",
        fingerprint: "fingerprint-20",
        layerNames: ["ibudo_toml"]
      ),
      for: paneID,
      source: .explicitAction
    )

    let event = events.first { $0.name == "terminal.config.reload" }
    XCTAssertEqual(event?.attributes["diagnostic.code"], "terminal_config_reload_unsupported")
    let text = events.flatMap(\.attributes.values).joined(separator: " ")
    XCTAssertFalse(text.contains("SECRET_TOKEN"))
    XCTAssertFalse(text.contains("font-size = 20"))
  }
}

extension LocalTerminalLaunchRequest {
  fileprivate static func fixture(
    paneContentID: PaneContentID,
    effectiveConfiguration: EffectiveTerminalConfiguration? = nil
  ) -> Self {
    Self(
      workspaceTabID: WorkspaceTabID("tab-1"),
      paneContentID: paneContentID,
      paneIndex: 0,
      requestedCWD: "/tmp/project",
      environment: ["TERM": "xterm-256color"],
      profileID: "default",
      effectiveConfiguration: effectiveConfiguration
    )
  }
}

@MainActor
private final class RecordingReloadingTerminalRuntimeAdapter: TerminalRuntimeAdapter,
  TerminalRuntimeConfigurationReloadingAdapter
{
  private let reloadResult: TerminalConfigReloadResult?
  private var handles: Set<PaneContentID> = []
  private var hostViews: [PaneContentID: NSView] = [:]
  private(set) var prepareCallCount = 0
  private(set) var reloadCallCount = 0
  private(set) var lastAcceptedFingerprint: String?
  private(set) var lastAcceptedContents: String?

  init(reloadResult: TerminalConfigReloadResult? = nil) {
    self.reloadResult = reloadResult
  }

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    prepareCallCount += 1
    handles.insert(request.paneContentID)
    lastAcceptedFingerprint = request.effectiveConfiguration?.fingerprint
    lastAcceptedContents = request.effectiveConfiguration?.contents
    return .running(request.paneContentID)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView {
    if let hostView = hostViews[paneContentID] {
      return hostView
    }

    let hostView = NSView()
    hostViews[paneContentID] = hostView
    return hostView
  }

  func focus(_ paneContentID: PaneContentID) {}

  func blur(_ paneContentID: PaneContentID) {}

  func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {}

  func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    handles.remove(paneContentID)
    return .closed(paneContentID)
  }

  func destroy(_ paneContentID: PaneContentID) {
    handles.remove(paneContentID)
  }

  func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    guard handles.contains(paneContentID) else {
      return nil
    }

    return TerminalRuntimeDebugSnapshot(paneContentID: paneContentID, state: .running)
  }

  func reloadConfiguration(
    _ configuration: EffectiveTerminalConfiguration,
    for paneContentID: PaneContentID,
    source: TerminalConfigReloadSource
  ) -> TerminalConfigReloadResult {
    reloadCallCount += 1
    if let reloadResult {
      return reloadResult
    }

    lastAcceptedFingerprint = configuration.fingerprint
    lastAcceptedContents = configuration.contents
    return .applied(paneContentID, fingerprint: configuration.fingerprint)
  }
}
