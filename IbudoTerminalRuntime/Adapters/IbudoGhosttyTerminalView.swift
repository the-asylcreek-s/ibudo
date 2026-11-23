import AppKit
import Foundation
import GhosttyTerminal
import IbudoCore
import UniformTypeIdentifiers

@MainActor
final class IbudoGhosttyTerminalView: TerminalView {
  private var connectionStatusView: NSView?
  private let paneContentID: PaneContentID
  private let isForwarded: Bool
  private static let transferUnavailable =
    "File, image and rich-text transfers are unavailable in remote workspaces. You can paste plain text."

  private weak var adapter: GhosttyTerminalRuntimeAdapter?

  init(
    frame: NSRect,
    paneContentID: PaneContentID,
    adapter: GhosttyTerminalRuntimeAdapter
  ) {
    self.paneContentID = paneContentID
    self.adapter = adapter
    isForwarded = !adapter.serverConnection.isLocal
    super.init(frame: frame)
    if isForwarded {
      acceptsFileDrops = false
      // Ghostty bindings can reach the clipboard without using AppKit's paste action.
      clipboardReadPolicy = { !Self.refusesTransfer(from: .general) }
    }
  }

  @available(*, unavailable)
  required init?(coder _: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func showConnectionStatus(_ statusView: NSView?) {
    connectionStatusView?.removeFromSuperview()
    connectionStatusView = statusView
    // Hide the stale Metal frame, so the status can share the window's theme
    // instead of covering terminal text with a solid background.
    isHidden = statusView != nil
    installConnectionStatusView()
  }

  override func viewWillMove(toSuperview newSuperview: NSView?) {
    connectionStatusView?.removeFromSuperview()
    super.viewWillMove(toSuperview: newSuperview)
  }

  override func viewDidMoveToSuperview() {
    super.viewDidMoveToSuperview()
    installConnectionStatusView()
  }

  private func installConnectionStatusView() {
    guard let statusView = connectionStatusView, let superview else { return }
    statusView.translatesAutoresizingMaskIntoConstraints = false
    superview.addSubview(statusView, positioned: .above, relativeTo: self)
    NSLayoutConstraint.activate([
      statusView.leadingAnchor.constraint(equalTo: leadingAnchor),
      statusView.trailingAnchor.constraint(equalTo: trailingAnchor),
      statusView.topAnchor.constraint(equalTo: topAnchor),
      statusView.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }

  override func keyDown(with event: NSEvent) {
    guard !Self.hostKeyEquivalentPolicy.shouldDeferToHost(event) else { return }
    if Self.isImagePasteKey(event), handleSpecialPaste() { return }
    super.keyDown(with: event)
  }

  override func paste(_ sender: Any?) {
    if handleSpecialPaste() { return }
    super.paste(sender)
  }

  private func handleSpecialPaste() -> Bool {
    if !isForwarded { return adapter?.imagePasteHandler?(paneContentID) == true }
    guard Self.refusesTransfer(from: .general) else { return false }
    presentTransferUnavailable()
    return true
  }

  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    guard isForwarded, Self.refusesTransfer(from: sender.draggingPasteboard) else {
      return super.draggingEntered(sender)
    }
    NSAccessibility.post(
      element: self, notification: .announcementRequested,
      userInfo: [.announcement: Self.transferUnavailable])
    return []
  }

  override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
    if isForwarded, Self.refusesTransfer(from: sender.draggingPasteboard) { return [] }
    return super.draggingUpdated(sender)
  }

  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    if isForwarded, Self.refusesTransfer(from: sender.draggingPasteboard) {
      presentTransferUnavailable()
      return false
    }
    return super.performDragOperation(sender)
  }

  private nonisolated static func refusesTransfer(from pasteboard: NSPasteboard) -> Bool {
    let types = pasteboard.types ?? []
    if types.contains(.fileURL) { return true }
    if types.contains(.URL),
      let urls = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL],
      urls.contains(where: \.isFileURL) { return true }
    if types.contains(where: { UTType($0.rawValue)?.conforms(to: .image) == true }) {
      return true
    }
    // Rich text can supply its plain-text representation through the usual paste binding.
    return !types.contains(.string) && types.contains { $0 == .rtf || $0 == .rtfd || $0 == .html }
  }

  private func presentTransferUnavailable() {
    guard let window, window.isVisible, window.attachedSheet == nil else { return }
    let alert = NSAlert()
    alert.messageText = Self.transferUnavailable
    alert.beginSheetModal(for: window)
  }

  static func isImagePasteKey(_ event: NSEvent) -> Bool {
    event.type == .keyDown
      && event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command
      && event.charactersIgnoringModifiers?.lowercased() == "v"
  }

  override func viewDidMoveToWindow() {
    // A released surface is skipped on purpose, so this is not a failed creation attempt.
    guard !isSurfaceReleased else {
      super.viewDidMoveToWindow()
      return
    }
    performSurfaceCreationOperation {
      super.viewDidMoveToWindow()
    }
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    adapter?.scheduleDeferredResize(for: paneContentID)
    retrySurfaceCreationIfReady()
  }

  override func layout() {
    super.layout()
    adapter?.scheduleDeferredResize(for: paneContentID)
    retrySurfaceCreationIfReady()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    adapter?.scheduleDeferredResize(for: paneContentID)
    retrySurfaceCreationIfReady()
  }

  override func becomeFirstResponder() -> Bool {
    let result = super.becomeFirstResponder()
    if result {
      adapter?.terminalObservedFocusChanged(paneContentID, focused: true)
    }
    return result
  }

  override func resignFirstResponder() -> Bool {
    let result = super.resignFirstResponder()
    if result {
      adapter?.terminalObservedFocusChanged(paneContentID, focused: false)
    }
    return result
  }

  private func performSurfaceCreationOperation(_ operation: () -> Void) {
    operation()
    adapter?.surfaceCreationAttemptFinished(for: paneContentID)
  }

  private func retrySurfaceCreationIfReady() {
    guard adapter?.shouldAttemptSurfaceCreation(for: paneContentID) == true else {
      return
    }

    adapter?.scheduleSurfaceCreationRetryIfReady(for: paneContentID)
  }

  func retrySurfaceCreationFromAdapter() {
    guard adapter?.shouldAttemptSurfaceCreation(for: paneContentID) == true else {
      return
    }

    performSurfaceCreationOperation {
      super.viewDidMoveToWindow()
    }
  }

  func applyDeferredResizeFromAdapter() {
    layoutSubtreeIfNeeded()
    fitToSize()
    retrySurfaceCreationIfReady()
  }
}

extension TerminalProgressState {
  var ibudoMetadataState: TerminalMetadataProgressState {
    switch self {
    case .remove:
      .none
    case .set:
      .set
    case .error:
      .error
    case .indeterminate:
      .indeterminate
    case .pause:
      .paused
    }
  }
}

@MainActor
final class GhosttyTerminalDelegate: TerminalSurfaceTitleDelegate,
  TerminalSurfaceGridResizeDelegate,
  TerminalSurfaceFocusDelegate,
  TerminalSurfaceCloseDelegate,
  TerminalSurfaceChildExitDelegate,
  TerminalSurfaceBellDelegate,
  TerminalSurfaceProgressReportDelegate,
  TerminalSurfaceCommandFinishedDelegate,
  TerminalSurfaceDesktopNotificationDelegate,
  TerminalSurfacePwdDelegate,
  TerminalSurfaceLifecycleDelegate
{
  private weak var adapter: GhosttyTerminalRuntimeAdapter?
  private weak var handle: GhosttyTerminalHandle?
  private weak var viewState: TerminalViewState?

  init(
    adapter: GhosttyTerminalRuntimeAdapter,
    handle: GhosttyTerminalHandle,
    viewState: TerminalViewState
  ) {
    self.adapter = adapter
    self.handle = handle
    self.viewState = viewState
  }

  func terminalDidChangeTitle(_ title: String) {
    guard let handle, isCurrent else { return }
    viewState?.terminalDidChangeTitle(title)
    adapter?.terminalDidChangeTitle(handle.paneContentID, title: title)
  }

  func terminalDidResize(_ size: TerminalGridMetrics) {
    guard isCurrent else { return }
    viewState?.terminalDidResize(size)
    handle?.localServerSession?.resizeRequested(size)
  }

  func terminalDidChangeFocus(_ focused: Bool) {
    guard isCurrent else { return }
    viewState?.terminalDidChangeFocus(focused)
  }

  func terminalDidClose(processAlive: Bool) {
    guard let handle, acceptsTerminalCloseCallback else {
      return
    }
    viewState?.terminalDidClose(processAlive: processAlive)
    adapter?.terminalDidClose(handle.paneContentID, processAlive: processAlive)
  }

  func terminalDidRingBell() {
    guard isCurrent else { return }
    viewState?.terminalDidRingBell()
  }

  func terminalDidFinishCommand(exitCode: Int?, durationNanos: UInt64) {
    guard let handle, isCurrent else { return }
    viewState?.terminalDidFinishCommand(exitCode: exitCode, durationNanos: durationNanos)
    adapter?.terminalDidFinishCommand(
      handle.paneContentID,
      exitCode: exitCode,
      durationNanos: durationNanos
    )
  }

  func terminalDidReceiveChildExit(exitCode: UInt32, runtimeMilliseconds: UInt64) {
    guard let handle, acceptsTerminalCloseCallback else {
      return
    }
    viewState?.terminalDidReceiveChildExit(
      exitCode: exitCode,
      runtimeMilliseconds: runtimeMilliseconds
    )
    adapter?.terminalDidReceiveChildExit(
      handle.paneContentID,
      exitCode: Int32(clamping: exitCode),
      runtimeMilliseconds: runtimeMilliseconds
    )
  }

  func terminalDidRequestDesktopNotification(title: String, body: String) {
    guard let handle, isCurrent else { return }
    viewState?.terminalDidRequestDesktopNotification(title: title, body: body)
    adapter?.terminalDidRequestDesktopNotification(
      handle.paneContentID,
      title: title,
      body: body
    )
  }

  func terminalDidReportProgress(state: TerminalProgressState, percent: Int?) {
    guard let handle, isCurrent else { return }
    adapter?.terminalDidReportProgress(handle.paneContentID, state: state, percent: percent)
  }

  func terminalDidChangeWorkingDirectory(_ path: String) {
    guard let handle, isCurrent else { return }
    viewState?.terminalDidChangeWorkingDirectory(path)
    adapter?.terminalDidChangeWorkingDirectory(handle.paneContentID, path: path)
  }

  func terminalDidAttachSurface(_ surface: TerminalSurface) {
    guard let handle, isCurrent else {
      return
    }
    viewState?.terminalDidAttachSurface(surface)
    adapter?.terminalDidAttachSurface(handle.paneContentID)
  }

  func terminalDidDetachSurface() {
    guard let handle, isCurrent else {
      return
    }
    viewState?.terminalDidDetachSurface()
    adapter?.terminalDidDetachSurface(handle.paneContentID)
  }

  private var isCurrent: Bool {
    handle?.isLive == true
  }

  private var acceptsTerminalCloseCallback: Bool {
    handle?.acceptsTerminalCloseCallback == true
  }
}

extension GhosttyTerminalDelegate: TerminalSurfaceClipboardConfirmationDelegate,
  TerminalSurfaceOpenURLHandlingDelegate
{
  func terminalDidRequestClipboardConfirmation(_ request: TerminalClipboardConfirmationRequest) {
    // An OSC 52 read would disclose the clipboard; programs never get it.
    guard request.kind == .paste else {
      request.respond(allow: false)
      return
    }
    // Prompt after Ghostty's callback unwinds.
    DispatchQueue.main.async {
      request.respond(allow: terminalConfirmUnsafePaste(request.contents))
    }
  }

  func terminalShouldHandleOpenURL(_ url: String, kind: TerminalOpenURLKind) -> Bool {
    // Only text and html files come from Ghostty itself; unknown and OSC 8
    // links come from terminal output. Link clicks arrive with Ghostty's
    // renderer lock held, so never prompt inline.
    let ghosttyFile = kind == .text || kind == .html
    DispatchQueue.main.async {
      terminalOpenExternalURL(url, ghosttyFile: ghosttyFile)
    }
    // Declined and invalid URLs count as handled so Ghostty's own opener never runs.
    return true
  }
}

extension TerminalKeyInputModifiers {
  var ghosttyModifiers: TerminalInputModifiers {
    var modifiers = TerminalInputModifiers()
    if contains(.shift) {
      modifiers.insert(.shift)
    }
    if contains(.control) {
      modifiers.insert(.ctrl)
    }
    if contains(.option) {
      modifiers.insert(.alt)
    }
    if contains(.command) {
      modifiers.insert(.super_)
    }
    return modifiers
  }
}
