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
  private var headlessTransfer: UploadPickerModel?
  private var startingTransfer = false
  private var openingForwarded = false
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

  func presentForwarded(
    _ target: ForwardedUploadPickerTarget, context: ActionContextSnapshot, parent: NSWindow?,
    finishFocus: (@MainActor () -> Void)? = nil
  ) async {
    guard !openingForwarded, panel == nil, parent?.attachedSheet == nil, parent != nil,
      target.isCurrent()
    else { finishFocus?(); return }
    openingForwarded = true
    defer { openingForwarded = false }
    guard let destination = try? await target.upload.destination(), target.isCurrent()
    else { finishFocus?(); return }
    let transport = UploadPickerTransport(
      registry: registry, forwarded: target, forwardedHome: destination.home)
    let model = makeModel(originWindowID: context.focusedWindowID, transport: transport)
    model.sessions = [UploadPickerSession(id: target.paneID, label: target.label)]
    model.fixedDestination = target.endpoint
    model.launchDestinationFolder = destination.source == "launch" ? destination.directory : nil
    model.chooseDestination(
      target.endpoint, initialFolder: destination.directory.isEmpty ? nil : destination.directory,
      requiresSelection: destination.source == "unusable")
    present(context: context, parent: parent, finishFocus: finishFocus, forwardedModel: model)
  }

  func present(
    context: ActionContextSnapshot, parent: NSWindow?,
    target: UploadPickerTarget? = nil, finishFocus: (@MainActor () -> Void)? = nil,
    forwardedModel: UploadPickerModel? = nil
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
    let model = forwardedModel ?? makeModel(originWindowID: context.focusedWindowID)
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
    if forwardedModel == nil, let origin = target?.paneID ?? context.commandDeliveryTargetPane?.id
      ?? context.selectedPane?.id,
      model.sessions.contains(where: { $0.id == origin })
    {
      model.chooseDestination(.remote(origin), initialFolder: target?.destination)
    }
  }

  private func makeModel(
    originWindowID: String?, transport: UploadPickerTransport? = nil
  ) -> UploadPickerModel {
    let transport = transport ?? UploadPickerTransport(registry: registry)
    let model = UploadPickerModel(
      originWindowID: originWindowID,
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
    return model
  }

  func startTransfer(
    paths: [String], destination: String, paneID: PaneContentID,
    policy: SSHFileUploadCollisionPolicy, originWindowID: String?,
    capturedSession: SSHCapturedUploadSession? = nil,
    approve: (([UploadPickerEntry]) async throws -> Void)? = nil
  ) async throws -> UUID? {
    guard !startingTransfer, headlessTransfer?.running != true else { return nil }
    startingTransfer = true
    defer { startingTransfer = false }
    let transport = UploadPickerTransport(registry: registry)
    let model = makeModel(originWindowID: originWindowID, transport: transport)
    let endpoint = UploadPickerEndpoint.remote(paneID)
    let files: [UploadPickerEntry]
    if let approve {
      guard let capturedSession else { throw SSHFileUploadError.staleSession }
      files = try await transport.captureAndApproveLocalSources(paths) { entries in
        try await approve(entries)
        _ = try await transport.home(.destination, endpoint: endpoint, capturedSession: capturedSession)
      }
      // Source validation awaited; recheck the session with no suspension before the batch starts.
      try registry.validateUploadSession(capturedSession)
    } else {
      _ = try await transport.home(.destination, endpoint: endpoint)
      files = try await transport.captureLocalSources(paths)
    }
    try Task.checkCancellation()
    model.target.endpoint = endpoint
    guard let id = model.startTransfer(files: files, destination: destination, policy: policy)
    else {
      return nil
    }
    headlessTransfer = model
    return id
  }

  func transfer(id: UUID) -> UploadPickerModel? {
    if headlessTransfer?.batchID == id { return headlessTransfer }
    if model?.batchID == id { return model }
    return nil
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
    await headlessTransfer?.shutdown()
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
