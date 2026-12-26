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
  private var opening = false
  private(set) var model: UploadPickerModel?
  private(set) var panel: NSPanel?
  private weak var parent: NSWindow?
  private weak var previousResponder: NSResponder?
  private var parentCloseObserver: NSObjectProtocol?
  private var closing = false
  private var finishFocus: (@MainActor () -> Void)?
  var observation: (@MainActor (UploadPickerObservation) -> Void)?
  /// This Mac's noise names, read when a sheet opens.
  var noiseNames: @MainActor () -> [String] = { FileTreePolicy.defaultNoiseNames }
  var beginSheetForTesting: (@MainActor (NSWindow, NSPanel, @escaping @MainActor () -> Void) -> Void)?
  var endSheetForTesting: (@MainActor (NSWindow, NSPanel) -> Void)?
  var isVisible: Bool {
    if beginSheetForTesting != nil { return panel != nil }
    return panel?.isVisible == true && panel?.sheetParent != nil
  }

  init(registry: TerminalRuntimeRegistry) { self.registry = registry }

  func present(
    context: ActionContextSnapshot, parent: NSWindow?, origin: UploadPickerOrigin,
    servers: [UploadPickerServer] = [], localSSH: ManagedSSHCopyInventory? = nil,
    finishFocus: (@MainActor () -> Void)? = nil
  ) async {
    guard !opening, panel == nil, let parent, parent.attachedSheet == nil else {
      finishFocus?()
      return
    }
    opening = true
    defer { opening = false }
    let ssh = await loadManagedSessions(servers: servers, local: localSSH)
    let model = makeModel(
      originWindowID: context.focusedWindowID, origin: origin, servers: servers,
      managedSSH: ssh.sessions, unlistedSSH: ssh.unlisted)
    guard let selection = model.endpoints.defaults(
      owner: origin.owner, sshPane: origin.sshPane, folder: origin.folder),
      origin.profileID == nil || model.endpoints[origin.endpoint]?.profileID == origin.profileID
    else {
      GestureFailurePresenter.report(
        SSHFileUploadError.staleSession, "Files cannot be copied: this SSH session is not available.")
      finishFocus?()
      return
    }
    let server = servers.first { $0.endpoint == origin.owner.filesystem }
    if let pane = origin.explicitPane, origin.profileID == nil,
      server?.terminal?.id != pane || server?.terminal?.isCurrent() != true
    {
      finishFocus?()
      return
    }
    let location = selection.folder == nil && origin.pane?.kind == .terminal
      ? try? await server?.destination(for: origin.pane?.id) : nil
    guard parent.isVisible, parent.attachedSheet == nil, server?.isCurrent() != false,
      origin.explicitPane == nil || origin.profileID != nil || server?.terminal?.isCurrent() == true
    else {
      finishFocus?()
      return
    }
    let folder = selection.folder ?? (location?.directory.isEmpty == false ? location?.directory : nil)
    model.chooseDestination(
      selection.destination, initialFolder: folder, requiresSelection: location?.source == "unusable")
    model.launchDestinationFolder = location?.source == "launch" ? folder : nil
    self.parent = parent
    previousResponder = parent.firstResponder
    self.finishFocus = finishFocus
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
    if let beginSheetForTesting {
      beginSheetForTesting(parent, panel) { [weak self] in self?.didClose() }
    } else {
      parent.beginSheet(panel) { [weak self] _ in
        MainActor.assumeIsolated { self?.didClose() }
      }
    }
  }

  /// An owner whose SSH sessions could not be listed gets a disabled row that says so.
  private func loadManagedSessions(
    servers: [UploadPickerServer], local: ManagedSSHCopyInventory?
  ) async -> (sessions: [UploadPickerManagedSession], unlisted: [CopyPickerEndpointOption]) {
    await withTaskGroup(of: (CopyPickerOwner, [UploadPickerManagedSession]?).self) { group in
      if let local {
        group.addTask {
          (.local, try? await UploadPickerManagedSession.load(from: local, owner: .local))
        }
      }
      for server in servers {
        let owner = server.endpoint.owner
        group.addTask {
          (owner, try? await UploadPickerManagedSession.load(
            from: server.managedSSHInventory, owner: owner, methods: server.methods))
        }
      }
      var sessions: [UploadPickerManagedSession] = []
      var unlisted: [CopyPickerEndpointOption] = []
      for await (owner, listed) in group {
        sessions += listed ?? []
        if listed == nil {
          unlisted.append(CopyPickerEndpointOption(
            id: .ssh(owner, "unlisted-ssh"), label: "SSH sessions",
            disabledReason: "The SSH sessions could not be listed. Reopen Copy files to try again."))
        }
      }
      return (sessions, unlisted)
    }
  }

  private func makeModel(
    originWindowID: String?, origin: UploadPickerOrigin? = nil, servers: [UploadPickerServer] = [],
    managedSSH: [UploadPickerManagedSession] = [], unlistedSSH: [CopyPickerEndpointOption] = [],
    transport: UploadPickerTransport? = nil
  ) -> UploadPickerModel {
    let transport = transport ?? UploadPickerTransport(
      registry: registry, servers: servers, managedSSH: managedSSH)
    let managedOptions = managedSSH.map(\.option)
    let managedIDs = Set(managedOptions.map(\.id))
    var options = [CopyPickerEndpointOption(id: .local, label: "This Mac")]
      + servers.map(\.option) + managedOptions + unlistedSSH
    options += registry.uploadSessionOptions().compactMap {
      let key = CopyPickerEndpoint.remote($0.id)
      guard !managedIDs.contains(key),
        origin == nil || registry.managedSSHResource(for: $0.id) == nil
      else { return nil }
      return CopyPickerEndpointOption(id: key, label: $0.label, profileID: $0.profileID)
    }
    if let origin, origin.profileID == nil, let pane = origin.pane, pane.kind == .sshTerminal,
      !options.contains(where: { $0.id == origin.endpoint })
    {
      options.append(CopyPickerEndpointOption(
        id: origin.endpoint, label: pane.title, disabledReason: "This SSH session is unavailable."))
    }
    let endpoints = CopyPickerEndpoints(options)
    var showProgress: @MainActor (UploadPickerSide, String) -> Void = { _, _ in }
    let model = UploadPickerModel(
      originWindowID: originWindowID, endpoints: endpoints,
      home: { side, endpoint in
        try await transport.home(
          side, endpoint: endpoint, profileID: endpoints[endpoint]?.profileID,
          progress: { showProgress(side, $0) })
      },
      list: { try await transport.list($0, endpoint: $1, path: $2) },
      create: { try await transport.createFolder(endpoint: $0, path: $1) },
      resetSources: { await transport.reset() },
      prepare: { await transport.prepare(source: $0, destination: $1, path: $2, entries: $3) },
      transfer: { entry, directory, inFolder, policy, progress, finalizing in
        try await transport.copy(
          entry, to: directory, inFolder: inFolder, policy: policy, progress: progress,
          finalizing: finalizing)
      })
    showProgress = { [weak model] side, message in
      (side == .source ? model?.source : model?.target)?.showProgress(message)
    }
    let noise = noiseNames()
    model.source.filters.noise = noise
    model.target.filters.noise = noise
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
    if let parent, let endSheetForTesting {
      endSheetForTesting(parent, panel)
    } else if let parent, parent.attachedSheet === panel {
      parent.endSheet(panel)
    } else {
      didClose()
    }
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
    model?.ticks.stopCounting()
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
