import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoTerminalRuntime
import SwiftUI

/// Owns one retained native sheet and its captured transport, independently of terminal focus.
@MainActor
final class UploadPickerCoordinator: NSObject, NSWindowDelegate {
  private let registry: TerminalRuntimeRegistry
  private(set) var model: UploadPickerModel?
  private(set) var panel: NSPanel?
  private weak var parent: NSWindow?
  private weak var previousResponder: NSResponder?
  private var parentCloseObserver: NSObjectProtocol?
  private var closing = false
  private var finishFocus: (@MainActor () -> Void)?
  var observation: (@MainActor (UploadPickerObservation) -> Void)?
  var isVisible: Bool { panel?.isVisible == true && panel?.sheetParent != nil }

  init(registry: TerminalRuntimeRegistry) { self.registry = registry }

  func present(
    context: ActionContextSnapshot, parent: NSWindow?,
    target: UploadPickerTarget? = nil, finishFocus: (@MainActor () -> Void)? = nil
  ) {
    guard panel == nil, let parent, parent.attachedSheet == nil else {
      finishFocus?()
      return
    }
    if let target,
      !registry.uploadSessionOptions().contains(where: {
        $0.id == target.paneID && $0.profileID == target.profileID
      })
    {
      finishFocus?()
      return
    }
    self.parent = parent
    previousResponder = parent.firstResponder
    self.finishFocus = finishFocus
    let transport = UploadPickerTransport(registry: registry)
    let model = UploadPickerModel(
      originWindowID: context.focusedWindowID,
      home: { try await transport.home($0, endpoint: $1) },
      list: { try await transport.list($0, endpoint: $1, path: $2) },
      resetSources: { await transport.reset() },
      prepare: { await transport.prepare(source: $0, destination: $1, path: $2, entries: $3) },
      transfer: { entry, _, attempt, policy, progress, finalizing in
        try await transport.copy(
          entry, attempt: attempt, policy: policy,
          progress: progress, finalizing: finalizing)
      })
    model.sessions = registry.uploadSessionOptions().map {
      UploadPickerSession(id: $0.id, label: $0.label, profileID: $0.profileID)
    }
    model.observation = { [weak self] in self?.observation?($0) }
    model.close = { [weak self] in self?.close() }
    self.model = model
    let panel = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 920, height: 620),
      styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    panel.title = "Copy files"
    panel.isReleasedWhenClosed = false
    panel.delegate = self
    panel.contentViewController = NSHostingController(rootView: UploadPickerView(model: model))
    self.panel = panel
    parentCloseObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.willCloseNotification, object: parent, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in await self?.shutdown() }
    }
    parent.beginSheet(panel) { [weak self] _ in
      MainActor.assumeIsolated { self?.didClose() }
    }
    if let origin = target?.paneID ?? context.commandDeliveryTargetPane?.id
      ?? context.selectedPane?.id,
      model.sessions.contains(where: { $0.id == origin })
    {
      model.chooseDestination(.remote(origin), initialFolder: target?.destination)
    }
  }

  func resultIsVisible(pickerID: UUID, batchID: UUID) -> Bool {
    isVisible && NSApp.isActive && (panel?.isKeyWindow == true || parent?.isKeyWindow == true)
      && model?.id == pickerID && model?.batchID == batchID
  }

  func reveal(pickerID: UUID, batchID: UUID? = nil, attemptID: UUID? = nil) -> Bool {
    guard isVisible, let model, model.id == pickerID, let panel,
      batchID == nil || model.batchID == batchID
    else { return false }
    if let attemptID {
      guard model.results.contains(where: { $0.attemptID == attemptID }) else { return false }
      model.revealedAttemptID = attemptID
    }
    NSApp.activate()
    if parent?.isMiniaturized == true { parent?.deminiaturize(nil) }
    parent?.makeKeyAndOrderFront(nil)
    panel.makeKeyAndOrderFront(nil)
    return true
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    guard model?.running != true else { return false }
    close()
    return false
  }
  func close() {
    guard model?.running != true, let panel else { return }
    if let parent, parent.attachedSheet === panel { parent.endSheet(panel) } else { didClose() }
  }
  func shutdown() async {
    await model?.shutdown()
    close()
  }
  private func didClose() {
    guard !closing else { return }
    closing = true
    if model?.running == true {
      Task { [weak self] in
        await self?.model?.shutdown()
        self?.completeClose()
      }
    } else {
      completeClose()
    }
  }
  private func completeClose() {
    if let parentCloseObserver {
      NotificationCenter.default.removeObserver(parentCloseObserver)
      self.parentCloseObserver = nil
    }
    panel?.orderOut(nil)
    if let finishFocus {
      finishFocus()
    } else if let previousResponder {
      parent?.makeFirstResponder(previousResponder)
    }
    closing = false
    self.finishFocus = nil
    previousResponder = nil
    parent = nil
    panel = nil
    model = nil
  }
}
