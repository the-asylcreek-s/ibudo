import AppKit
import IbudoCommands
import IbudoCore
import IbudoStorage

/// Where the usage report reads from and writes to. Set at launch; nil leaves the action unavailable.
struct UsageReportSource {
  let store: ActionUsageStore
  /// Nil when recording is off (debug builds, tests); the report then shows what the database already holds.
  let recorder: ActionUsageRecorder?
  let reportURL: URL
}

extension IbudoRuntime {
  func showUsageReport(context: ActionContextSnapshot) -> ActionDispatchResult {
    let actionID: ActionID = "usage.show_report"
    guard let source = usageReportSource else {
      return .unavailable(
        ActionUnavailable(
          reason: "Usage report is not available.", diagnosticCode: "missing_usage_report"))
    }
    source.recorder?.flush()
    do {
      let shortcuts = commandRoutingRuntime.shortcutMap
      let markdown = UsageReport.markdown(
        rows: try source.store.allRows(),
        titles: commandRoutingRuntime.actionTitles(),
        bindings: ShortcutDisplayLabel.actionLabels(from: shortcuts) {
          ShortcutDisplayLabel.keys(for: $0).joined()
        })
      try FileManager.default.createDirectory(
        at: source.reportURL.deletingLastPathComponent(), withIntermediateDirectories: true)
      try markdown.write(to: source.reportURL, atomically: true, encoding: .utf8)
    } catch {
      return .failed(
        ActionDispatchFailure(
          message: "Could not write the usage report.",
          diagnostic: ActionDispatchDiagnostic(
            actionID: actionID, domain: .storage, severity: .error, recovery: .retryable,
            message: "Could not write the usage report: \(error.localizedDescription)",
            diagnosticCode: "usage_report_write_failed")))
    }
    openUsageReport(at: source.reportURL, context: context)
    return .succeeded(ActionDispatchReceipt(actionID: actionID))
  }

  /// A preview pane needs a local tab to live in. In a forwarded workspace the file preview action
  /// would read the owner's disk, so hand the viewer-side file to the default app instead.
  private func openUsageReport(at url: URL, context: ActionContextSnapshot) {
    if workspaceServices.isLocal, context.workspaceTab != nil {
      let request = ActionRequest(id: "file_preview.open", payload: ["path": .string(url.path)])
      let result = actionDispatcher.dispatch(request, context: context)
      if case .succeeded = result { return }
    }
    NSWorkspace.shared.open(url)
  }
}

extension IbudoRuntime {
  /// Wires usage counting and the report. Only the production app records; see `UsageRecordingPolicy`.
  /// Returns the recorder so quit can flush it.
  func installUsageTracking(
    clientDatabase: AppDatabase, storageRoot: URL, underXCTest: Bool
  ) -> ActionUsageRecorder? {
    let store = ActionUsageStore(database: clientDatabase)
    let enabled = UsageRecordingPolicy.isEnabled(
      namespace: AppStorageNamespace.resolve(from: Bundle.main.infoDictionary),
      underXCTest: underXCTest)
    let recorder = enabled ? ActionUsageRecorder(store: store, flushInterval: 30) : nil
    RuntimeLaunchBootstrap.usageRecorder = recorder
    usageReportSource = UsageReportSource(
      store: store, recorder: recorder,
      reportURL: storageRoot.appendingPathComponent("reports/usage-report.md"))
    return recorder
  }
}
