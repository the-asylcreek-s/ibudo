import AppKit
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
final class RecordingTerminalRuntimeAdapter: TerminalRuntimeAdapter,
  TerminalLifecycleReportingAdapter,
  TerminalWorkingDirectoryReportingAdapter,
  TerminalCloseCancellationAdapter,
  TerminalMetadataReportingAdapter,
  TerminalProcessExitReportingAdapter,
  TerminalClosePreflightingAdapter,
  TerminalClipboardPasteDeliveringAdapter
{
  var prepareCallCount = 0
  var closeCallCount = 0
  var preflightRequests: [PaneContentID] = []
  var hostCreationCount = 0
  var lifecycleHandler:
    (@MainActor (PaneContentID, TerminalRuntimeState, TerminalRuntimeFailureCode?) -> Void)?
  var workingDirectoryHandler: (@MainActor (PaneContentID, String) -> Void)?
  var metadataHandler: TerminalMetadataHandler?
  var processExitHandler: (@MainActor (PaneContentID, TerminalProcessExitReport) -> Void)?
  var metadataSignalsDuringPrepare: [TerminalMetadataSignal] = []
  var prepareResults: [PaneContentID: TerminalAdapterPrepareResult] = [:]
  var closeResults: [PaneContentID: TerminalClosePolicyResult] = [:]
  var sessionsPreservedOnExit: Set<PaneContentID> = []

  func preservesSessionOnApplicationExit(_ paneContentID: PaneContentID) -> Bool {
    sessionsPreservedOnExit.contains(paneContentID)
  }
  var snapshots: [PaneContentID: TerminalRuntimeDebugSnapshot] = [:]
  var focusedPaneContentIDs: [PaneContentID] = []
  var blurredPaneContentIDs: [PaneContentID] = []
  var resizeRequests: [ResizeRequest] = []
  var hostViewRequests: [PaneContentID] = []
  var closedPaneContentIDs: [PaneContentID] = []
  var cancelledPaneContentIDs: [PaneContentID] = []
  var destroyedPaneContentIDs: [PaneContentID] = []
  var deliveredPasteTexts: [String] = []
  var pasteSucceeds = true
  var clipboardTextProvider: (() -> String?)?
  private var hosts: [PaneContentID: NSView] = [:]
  private var failedPaneContentIDs: Set<PaneContentID> = []
  private var failedHosts: [PaneContentID: NSView] = [:]

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    prepareCallCount += 1
    for signal in metadataSignalsDuringPrepare {
      metadataHandler?(request.paneContentID, signal)
    }
    return prepareResults[request.paneContentID] ?? .running(request.paneContentID)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView {
    hostViewRequests.append(paneContentID)
    if failedPaneContentIDs.contains(paneContentID) {
      return failedHost(for: paneContentID)
    }
    if let host = hosts[paneContentID] {
      return host
    }

    let host = NSView()
    hosts[paneContentID] = host
    hostCreationCount += 1
    return host
  }

  func focus(_ paneContentID: PaneContentID) {
    focusedPaneContentIDs.append(paneContentID)
  }

  func blur(_ paneContentID: PaneContentID) {
    blurredPaneContentIDs.append(paneContentID)
  }

  func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {
    resizeRequests.append(.init(paneContentID: paneContentID, size: size, scale: scale))
  }

  func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    closeCallCount += 1
    closedPaneContentIDs.append(paneContentID)
    let result = closeResults[paneContentID] ?? .closed(paneContentID)
    if case .failed = result {
      failedPaneContentIDs.insert(paneContentID)
    }
    return result
  }

  func preflightClose(
    _ paneContentID: PaneContentID, reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    preflightRequests.append(paneContentID)
    return closeResults[paneContentID] ?? .closed(paneContentID)
  }

  func destroy(_ paneContentID: PaneContentID) {
    destroyedPaneContentIDs.append(paneContentID)
  }

  func cancelClose(_ paneContentID: PaneContentID) {
    cancelledPaneContentIDs.append(paneContentID)
  }

  func emitLifecycle(
    _ paneContentID: PaneContentID,
    state: TerminalRuntimeState,
    failureCode: TerminalRuntimeFailureCode? = nil
  ) {
    if state == .failed {
      failedPaneContentIDs.insert(paneContentID)
    } else {
      failedPaneContentIDs.remove(paneContentID)
    }
    lifecycleHandler?(paneContentID, state, failureCode)
  }

  func emitWorkingDirectory(_ paneContentID: PaneContentID, cwd: String) {
    workingDirectoryHandler?(paneContentID, cwd)
  }

  func emitMetadata(_ paneContentID: PaneContentID, _ signal: TerminalMetadataSignal) {
    metadataHandler?(paneContentID, signal)
  }

  func emitProcessExit(_ paneContentID: PaneContentID, report: TerminalProcessExitReport) {
    processExitHandler?(paneContentID, report)
  }

  func pasteFromClipboard(to paneContentID: PaneContentID) -> Bool {
    if let text = clipboardTextProvider?() {
      deliveredPasteTexts.append(text)
    }
    return pasteSucceeds
  }

  func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    snapshots[paneContentID]
  }

  private func failedHost(for paneContentID: PaneContentID) -> NSView {
    if let host = failedHosts[paneContentID] {
      return host
    }
    let host = NSView()
    host.setAccessibilityIdentifier("ibudo-terminal-failed-\(paneContentID.rawValue)")
    failedHosts[paneContentID] = host
    return host
  }
}

@MainActor
final class WindowFocusTerminalRuntimeAdapter: TerminalRuntimeAdapter,
  TerminalFocusRealizingAdapter
{
  private var hosts: [PaneContentID: NSView] = [:]

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    .running(request.paneContentID)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView {
    if let host = hosts[paneContentID] {
      return host
    }
    let host = FocusableTerminalHostView()
    hosts[paneContentID] = host
    return host
  }

  func focus(_ paneContentID: PaneContentID) {
    _ = realizeFocus(paneContentID)
  }

  func realizeFocus(_ paneContentID: PaneContentID) -> Bool {
    guard let host = hosts[paneContentID] else {
      return false
    }
    guard let window = host.window else {
      return false
    }
    guard window.makeFirstResponder(host), window.firstResponder === host else {
      return false
    }
    return true
  }

  func blur(_: PaneContentID) {}
  func resize(_: PaneContentID, to _: CGSize, scale _: CGFloat) {}

  func close(
    _ paneContentID: PaneContentID,
    reason _: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    .closed(paneContentID)
  }

  func destroy(_: PaneContentID) {}
  func debugSnapshot(for _: PaneContentID) -> TerminalRuntimeDebugSnapshot? { nil }
}

final class FocusableTerminalHostView: NSView {
  override var acceptsFirstResponder: Bool { true }
}

struct ResizeRequest: Equatable {
  var paneContentID: PaneContentID
  var size: CGSize
  var scale: CGFloat
}

@MainActor
final class RecordingTerminalPasteboard: TerminalPasteboard {
  enum Operation: Equatable {
    case snapshot
    case canRestore(String?)
    case write(String)
    case restore(String?)
  }

  var string: String?
  var itemData: [RecordingPasteboardItemData]
  var snapshotSucceeds = true
  var writeSucceeds = true
  var restoreSucceeds = true
  var restoreFailureType: String?
  var operations: [Operation] = []

  init(initialText: String?, itemData: [RecordingPasteboardItemData] = []) {
    string = initialText
    self.itemData = itemData
  }

  func snapshot() -> TerminalPasteboardSnapshot? {
    operations.append(.snapshot)
    guard snapshotSucceeds else { return nil }
    let items = itemData.map {
      TerminalPasteboardItemSnapshot.snapshot(
        RecordingPasteboardReadableItem(declaredTypes: $0.declaredTypes, dataByType: $0.types)
      )
    }
    guard !items.contains(nil) else { return nil }
    return TerminalPasteboardSnapshot(string: string, items: items.compactMap(\.self))
  }

  func writeString(_ string: String) -> Bool {
    operations.append(.write(string))
    guard writeSucceeds else { return false }
    self.string = string
    itemData = []
    return true
  }

  func canRestore(_ snapshot: TerminalPasteboardSnapshot) -> Bool {
    operations.append(.canRestore(snapshot.string))
    guard restoreSucceeds else { return false }
    guard !snapshot.items.isEmpty else {
      return true
    }
    for item in snapshot.items {
      let writer = RecordingPasteboardWritableItem(failingType: restoreFailureType)
      guard item.restore(to: writer) else { return false }
    }
    return true
  }

  func restore(_ snapshot: TerminalPasteboardSnapshot) -> Bool {
    operations.append(.restore(snapshot.string))
    guard restoreSucceeds else { return false }
    guard !snapshot.items.isEmpty else {
      string = snapshot.string
      itemData = []
      return true
    }
    var restoredItemData: [RecordingPasteboardItemData] = []
    for item in snapshot.items {
      let writer = RecordingPasteboardWritableItem(failingType: restoreFailureType)
      guard item.restore(to: writer) else { return false }
      restoredItemData.append(
        RecordingPasteboardItemData(
          declaredTypes: writer.declaredTypes,
          types: writer.dataByType
        )
      )
    }
    string = snapshot.string
    itemData = restoredItemData
    return true
  }
}

struct RecordingPasteboardItemData: Equatable {
  var declaredTypes: [String]
  var types: [String: Data]

  init(types: [String: Data]) {
    self.declaredTypes = types.keys.sorted()
    self.types = types
  }

  init(declaredTypes: [String], types: [String: Data]) {
    self.declaredTypes = declaredTypes
    self.types = types
  }
}

final class RecordingPasteboardReadableItem: TerminalPasteboardItemReading {
  let declaredTypes: [String]
  let dataByType: [String: Data]

  init(declaredTypes: [String], dataByType: [String: Data]) {
    self.declaredTypes = declaredTypes
    self.dataByType = dataByType
  }

  var pasteboardTypeNames: [String] {
    declaredTypes
  }

  func data(forTypeName typeName: String) -> Data? {
    dataByType[typeName]
  }
}

final class RecordingPasteboardWritableItem: TerminalPasteboardItemWriting {
  let failingType: String?
  private(set) var declaredTypes: [String] = []
  private(set) var dataByType: [String: Data] = [:]

  init(failingType: String? = nil) {
    self.failingType = failingType
  }

  func setData(_ data: Data, forTypeName typeName: String) -> Bool {
    guard typeName != failingType else {
      return false
    }
    declaredTypes.append(typeName)
    dataByType[typeName] = data
    return true
  }
}

final class FailingPasteboardItem: NSPasteboardItem {
  let failingType: String

  init(failingType: String) {
    self.failingType = failingType
    super.init()
  }

  required init?(pasteboardPropertyList propertyList: Any, ofType type: NSPasteboard.PasteboardType)
  {
    failingType = ""
    super.init(pasteboardPropertyList: propertyList, ofType: type)
  }

  override func setData(_ data: Data, forType type: NSPasteboard.PasteboardType) -> Bool {
    guard type.rawValue != failingType else {
      return false
    }
    return super.setData(data, forType: type)
  }
}

@MainActor
final class RecordingTerminalBindingInvoker {
  private let result: Bool
  private(set) var actions: [String] = []

  init(result: Bool) {
    self.result = result
  }

  func performBindingAction(_ action: String) -> Bool {
    actions.append(action)
    return result
  }
}
