import AppKit
import IbudoCore
import UniformTypeIdentifiers

enum SSHImagePasteClipboard: Equatable {
  case none
  case unsupported
  case png(Data)

  @MainActor
  static func capture(_ pasteboard: NSPasteboard) -> Self {
    let types = pasteboard.types ?? []
    if types.contains(.png), let bytes = pasteboard.data(forType: .png) { return .png(bytes) }
    return types.contains(where: { UTType($0.rawValue)?.conforms(to: .image) == true })
      ? .unsupported : .none
  }
}

extension TerminalRuntimeRegistry {
  public func bindImagePasteObserver(_ observer: (@MainActor (SSHImagePasteEvent) -> Void)?) {
    imagePasteCoordinator.observer = observer
  }

  internal func bindImagePasteInput() {
    (adapter as? GhosttyTerminalRuntimeAdapter)?.imagePasteHandler = { [weak self] pane in
      self?.captureImagePaste(in: pane) ?? false
    }
  }

  @discardableResult
  internal func captureImagePaste(in pane: PaneContentID, pasteboard: NSPasteboard = .general)
    -> Bool
  {
    guard let binding = sshRemoteCWDBindings[pane], let connection = binding.ownedConnection,
      entries[pane]?.state == .running,
      let process = sshProcessLifecycleStore.snapshot(for: pane),
      process.generation == binding.processGeneration, process.state == .running
    else { return false }
    let origin = SSHImagePasteOrigin(
      paneContentID: pane, processGeneration: process.generation,
      workspaceTabID: entries[pane]?.workspaceTabID,
      windowID: hostViews[pane]?.window.map { String($0.windowNumber) })
    let bytes: Data
    switch SSHImagePasteClipboard.capture(pasteboard) {
    case .none:
      return false
    case .unsupported:
      imagePasteCoordinator.reject(origin: origin)
      return true
    case .png(let captured):
      bytes = captured
    }
    imagePasteCoordinator.enqueue(
      origin: origin, bytes: bytes,
      upload: { bytes, origin, timestamp in
        try await SSHImagePasteTransfer.upload(
          bytes, origin: origin, connection: connection,
          environment: binding.capabilityEnvironment, timestamp: timestamp)
      },
      isCurrent: { [weak self] in
        guard let self, self.entries[pane]?.state == .running,
          self.sshRemoteCWDBindings[pane]?.ownedConnection === connection,
          let current = self.sshProcessLifecycleStore.snapshot(for: pane)
        else { return false }
        return current.generation == origin.processGeneration && current.state == .running
      },
      deliver: { [weak self] path in
        guard let self else { return false }
        return self.pasteText(path, to: pane) == .delivered(pane)
      })
    return true
  }

  internal func endSSHProcessRemoteCapability(for paneContentID: PaneContentID) {
    imagePasteCoordinator.cancel(paneContentID)
    sshRemoteCWDBindings.removeValue(forKey: paneContentID)?.ownedConnection?.close()
    endSSHRemoteCapability(for: paneContentID)
  }
}
