import AppKit
import Foundation
import GhosttyTerminal
import IbudoCore

@MainActor
public protocol TerminalPaneHostView: AnyObject {
  func updatePaneFrame(_ bounds: NSRect, flipped: Bool)
  func claimSizeForUserInput()
  func claimSizeForDividerResize(to size: CGSize)
}

@MainActor
final class IbudoGhosttyTerminalView: TerminalView, TerminalPaneHostView {
  private var connectionStatusView: NSView?
  /// The status hid this view while it had the keyboard. AppKit takes the keyboard from a hidden
  /// view and does not give it back when the view is shown again.
  private var returnsKeyboardWhenShown = false
  private let paneContentID: PaneContentID
  private let isForwarded: Bool
  /// The shell runs on another machine, where a path on this Mac means nothing.
  private let isRemote: Bool
  private let pasteboard: NSPasteboard
  private static let transferUnavailable =
    "File, image and rich-text transfers are unavailable in this remote terminal. You can paste plain text."

  private weak var adapter: GhosttyTerminalRuntimeAdapter?
  private var paneBounds: NSRect?
  private var paneIsFlipped = false
  private var handlingKeyDown = false
  private var serverSession: LocalServerTerminalSession? {
    adapter?.handles[paneContentID]?.localServerSession
  }

  init(
    frame: NSRect,
    paneContentID: PaneContentID,
    adapter: GhosttyTerminalRuntimeAdapter, pasteboard: NSPasteboard = .general,
    isSSH: Bool = false
  ) {
    self.paneContentID = paneContentID
    self.adapter = adapter
    self.pasteboard = pasteboard
    isForwarded = !adapter.serverConnection.isLocal
    isRemote = isSSH || isForwarded
    super.init(frame: frame)
    if isRemote {
      // Ghostty then rejects file drops and drops text instead of staging an image.
      acceptsFileDrops = false
      // Ghostty bindings can reach the clipboard without using AppKit's paste action.
      clipboardReadPolicy = { !Self.refusesTransfer(from: .general) }
    }
  }

  @available(*, unavailable)
  required init?(coder _: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  /// `overScreen` keeps the last screen readable, with the status across the top of the pane.
  /// Otherwise the status replaces the terminal.
  func showConnectionStatus(_ statusView: NSView?, overScreen: Bool = false) {
    connectionStatusView?.removeFromSuperview()
    connectionStatusView = statusView
    let replacesScreen = statusView != nil && !overScreen
    if replacesScreen, window?.firstResponder === self { returnsKeyboardWhenShown = true }
    // Hide the stale Metal frame, so the status can share the window's theme
    // instead of covering terminal text with a solid background.
    isHidden = replacesScreen
    installConnectionStatusView()
    guard !replacesScreen, returnsKeyboardWhenShown else { return }
    returnsKeyboardWhenShown = false
    // Whatever took the keyboard during the outage keeps it.
    if let window, window.firstResponder === window { window.makeFirstResponder(self) }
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
    // A follower's terminal can be smaller than its pane; the strip spans the pane.
    let area = isHidden ? self : superview
    NSLayoutConstraint.activate([
      statusView.leadingAnchor.constraint(equalTo: area.leadingAnchor),
      statusView.trailingAnchor.constraint(equalTo: area.trailingAnchor),
      statusView.topAnchor.constraint(equalTo: area.topAnchor),
    ])
    if isHidden { statusView.bottomAnchor.constraint(equalTo: bottomAnchor).isActive = true }
  }

  override func keyDown(with event: NSEvent) {
    guard !Self.hostKeyEquivalentPolicy.shouldDeferToHost(event) else { return }
    claimSizeForUserInput()
    if Self.isImagePasteKey(event), handleSpecialPaste(pasteboard) { return }
    let wasHandlingKeyDown = handlingKeyDown
    handlingKeyDown = true
    defer { handlingKeyDown = wasHandlingKeyDown }
    super.keyDown(with: event)
  }

  override func insertText(_ string: Any, replacementRange: NSRange) {
    if !handlingKeyDown { claimSizeForUserInput() }
    super.insertText(string, replacementRange: replacementRange)
  }

  override func paste(_ sender: Any?) {
    claimSizeForUserInput()
    if handleSpecialPaste(pasteboard) { return }
    super.paste(sender)
  }

  // Ghostty would drop a Mac path or stage the picture on this Mac, so remote panes upload instead.
  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    uploads(sender) ? .copy : super.draggingEntered(sender)
  }

  override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
    uploads(sender) ? .copy : super.draggingUpdated(sender)
  }

  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    guard uploads(sender) else { return super.performDragOperation(sender) }
    claimSizeForUserInput()
    return handleSpecialPaste(sender.draggingPasteboard)
  }

  private func uploads(_ drag: any NSDraggingInfo) -> Bool {
    let board = drag.draggingPasteboard
    return isRemote
      && (SSHImagePasteClipboard.holdsFiles(board)
        || !SSHImagePasteClipboard.holdsText(board) && SSHImagePasteClipboard.holdsImage(board))
  }

  override func mouseDown(with event: NSEvent) {
    claimSizeForUserInput()
    super.mouseDown(with: event)
  }

  override func rightMouseDown(with event: NSEvent) {
    claimSizeForUserInput()
    super.rightMouseDown(with: event)
  }

  override func otherMouseDown(with event: NSEvent) {
    claimSizeForUserInput()
    super.otherMouseDown(with: event)
  }

  func claimSizeForUserInput() {
    serverSession?.claimSizeForUserInput()
  }

  func claimSizeForDividerResize(to size: CGSize) {
    guard let metrics = gridMetrics(forViewSize: size) else { return }
    serverSession?.resizeRequested(metrics, claimOwnership: true)
  }

  func updatePaneFrame(_ bounds: NSRect, flipped: Bool) {
    paneBounds = bounds
    paneIsFlipped = flipped
    applyPaneFrame()
  }

  func applyPaneFrame() {
    guard let paneBounds else { return }
    var target = paneBounds
    if let grid = serverSession?.presentationGrid,
      let size = viewSize(forColumns: grid.columns, rows: grid.rows)
    {
      autoresizingMask = []
      target.size = size
      if !paneIsFlipped { target.origin.y = paneBounds.maxY - size.height }
      if let metrics = gridMetrics(forViewSize: paneBounds.size) {
        serverSession?.resizeRequested(metrics)
      }
    } else {
      autoresizingMask = [.width, .height]
    }
    if frame != target { frame = target }
  }

  private func handleSpecialPaste(_ board: NSPasteboard) -> Bool {
    // An offline pane keeps the keyboard.
    if connectionStatusView != nil { return true }
    let handler = isForwarded ? adapter?.forwardedPasteHandler : adapter?.imagePasteHandler
    if handler?(paneContentID, board) == true { return true }
    guard isRemote, Self.refusesTransfer(from: board) else { return false }
    presentPasteFailure(Self.transferUnavailable)
    return true
  }

  private nonisolated static func refusesTransfer(from pasteboard: NSPasteboard) -> Bool {
    if SSHImagePasteClipboard.holdsFiles(pasteboard) { return true }
    // Text is delivered even when the same copy also offers an image or rich text.
    if SSHImagePasteClipboard.holdsText(pasteboard) { return false }
    return SSHImagePasteClipboard.holdsImage(pasteboard)
      || pasteboard.types?.contains { $0 == .rtf || $0 == .rtfd || $0 == .html } == true
  }

  @discardableResult
  func presentPasteFailure(_ message: String) -> Bool {
    guard let window, window.isVisible else { return false }
    let alert = NSAlert()
    alert.messageText = message
    alert.beginSheetModal(for: window.attachedSheet ?? window)
    return true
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
    adapter?.scheduleDeferredResizeIfFrameChanged(for: paneContentID)
    retrySurfaceCreationIfReady()
  }

  override func layout() {
    super.layout()
    adapter?.scheduleDeferredResizeIfFrameChanged(for: paneContentID)
    retrySurfaceCreationIfReady()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    applyPaneFrame()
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
    applyPaneFrame()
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
  var capturePasteConfirmation: ((TerminalClipboardConfirmationRequest) -> Void)?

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
    if let handle, handle.localServerSession?.presentationGrid != nil {
      adapter?.scheduleDeferredResize(for: handle.paneContentID)
      return
    }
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
    // An OSC 52 read would disclose the clipboard; programs never get it. A paste into an offline
    // pane must not wait in the prompt until the server is back.
    guard request.kind == .paste, handle?.localServerSession?.acceptsInput != false else {
      request.respond(allow: false)
      return
    }
    if let capturePasteConfirmation {
      capturePasteConfirmation(request)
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
    let adapter = adapter
    let pane = handle?.paneContentID
    DispatchQueue.main.async {
      guard let adapter, let pane else {
        terminalOpenExternalURL(url, ghosttyFile: ghosttyFile)
        return
      }
      adapter.openTerminalLink(url, in: pane, ghosttyFile: ghosttyFile)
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
