import AppKit
import IbudoCore
import IbudoServices

@MainActor
struct ForwardedPaste {
  let upload: HostFileUpload
  let coordinator: SSHImagePasteCoordinator

  func enqueue(
    from board: NSPasteboard, pane: PaneContentID, attachment: SSHProcessGeneration,
    isCurrent: @escaping @MainActor @Sendable () -> Bool,
    deliver: @escaping @MainActor (String) -> Bool,
    onFailure: @escaping @MainActor (String) -> Void,
    onAbandoned: (@MainActor (Bool) -> Void)? = nil
  ) -> Bool {
    let origin = SSHImagePasteOrigin(
      paneContentID: pane, processGeneration: attachment, workspaceTabID: nil, windowID: nil)
    let metadata: SSHImagePasteClipboardMetadata
    let makeReaders: @MainActor () async throws -> [SSHFileCopyReader]
    let byteCount: Int
    let fileCount: Int
    let kind: String
    switch SSHImagePasteClipboard.capture(board, canCapture: coordinator.canCapture(in: pane)) {
    case .none: return false
    case .unsupported(let unsupported):
      coordinator.reject(origin: origin, clipboardMetadata: unsupported)
      onFailure(SSHImagePasteError.unsupportedImage.rawValue)
      return true
    case .invalidImage(let invalid, let error):
      coordinator.reject(origin: origin, clipboardMetadata: invalid, code: error.rawValue)
      onFailure(error.rawValue)
      return true
    case .invalidFiles(let invalid, let code):
      coordinator.reject(origin: origin, clipboardMetadata: invalid, code: code)
      onFailure(code)
      return true
    case .image(let image):
      metadata = image.metadata
      kind = "png"
      byteCount = image.bytes.count
      fileCount = 1
      makeReaders = {
        let bytes = try await image.pngData(isCurrent: isCurrent)
        return [
          SSHFileCopyReader(
            basename: "image.png", size: Int64(bytes.count),
            chunkSize: SSHFileCopyReader.maximumChunkSize, validate: {},
            readChunk: { offset, count in
              let start = Int(offset)
              return bytes.subdata(in: start..<start + count)
            })
        ]
      }
    case .files(let files, let captured):
      let limit: Int64 = 256 << 20
      guard files.allSatisfy({ $0.size <= limit }),
        files.reduce(Int64(0), { $0 + $1.size }) <= limit
      else {
        onFailure("file_paste_tooLarge")
        return true
      }
      metadata = captured
      kind = "files"
      byteCount = files.reduce(0) { $0 + Int($1.size) }
      fileCount = files.count
      makeReaders = { files.map(SSHFileCopyReader.local) }
    }

    var stageID: String?
    let operation = SSHImagePasteCoordinator.Operation(
      origin: origin, byteCount: byteCount, fileCount: fileCount, clipboardMetadata: metadata,
      upload: { _, progress in
        let readers = try await makeReaders()
        let staged = try await upload.stagePaste(
          readers, kind: kind, isCurrent: isCurrent, progress: progress)
        stageID = staged.id
        return staged.paths
      },
      cleanup: { _ in
        guard let stageID else { return false }
        return await upload.abortPaste(stageID)
      },
      isCurrent: isCurrent, deliver: deliver, stagedBatch: true, quotePaths: true, onFailure: onFailure,
      onAbandoned: onAbandoned)
    coordinator.enqueue(operation)
    return true
  }
}

extension TerminalRuntimeRegistry {
  /// New pastes need the displayed server. A started one needs only `isCurrent`, and says nothing
  /// when it cannot arrive if `endsSilently`.
  public func bindForwardedPaste(
    client: ServerServiceClient, identity: ServerIdentity, methods: Set<String>,
    isDisplayed: @escaping @MainActor () -> Bool,
    isCurrent: @escaping @MainActor @Sendable (PaneContentID) -> Bool,
    endsSilently: @escaping @MainActor (PaneContentID) -> Bool,
    onHiddenFailure: @escaping @MainActor (String) -> Void,
    connection: @escaping @MainActor @Sendable () -> UUID? = { nil }
  ) {
    guard let adapter = adapter as? GhosttyTerminalRuntimeAdapter else { return }
    let servesShells = HostFileUpload.pasteMethods.isSubset(of: methods)
    let showFailure: @MainActor (PaneContentID, String) -> Void = { [weak adapter] pane, code in
      let message =
        SSHImagePasteTransfer.failureMessage(code) ?? "Could not paste into this remote terminal."
      let view = adapter?.handles[pane]?.view as? IbudoGhosttyTerminalView
      if view?.presentPasteFailure(message) != true { onHiddenFailure(message) }
    }
    let abandon: @MainActor (PaneContentID, Bool) -> Void = { pane, lostConnection in
      guard !endsSilently(pane) else { return }
      showFailure(pane, lostConnection ? "paste_connection_lost" : "paste_terminal_ended")
    }
    adapter.forwardedPasteHandler = { [weak self, weak adapter] pane, board in
      guard let self, let adapter, isDisplayed(), isCurrent(pane) else { return false }
      // A managed SSH pane uploads through the owner's SSH session, as on This Mac. The transfer
      // request is bound only when the owner advertises the methods it needs.
      if sshRemoteCWDBindings[pane]?.managedResource != nil {
        return managedSSHTransferRequest != nil
          && captureManagedImagePaste(
            in: pane, pasteboard: board, onFailure: { showFailure(pane, $0) },
            onAbandoned: { _ in abandon(pane, true) })
      }
      guard servesShells, let attachment = adapter.forwardedUploadAttachment(pane, requireInput: true)
      else { return false }
      let route = ForwardedPaste(
        upload: HostFileUpload(
          client: client, identity: identity, terminalID: pane.rawValue,
          supportsFolders: methods.contains("files.mkdir")),
        coordinator: imagePasteCoordinator)
      let startedOn = connection()
      return route.enqueue(
        from: board, pane: pane, attachment: attachment,
        isCurrent: { [weak adapter] in
          // A paste never crosses a reconnect, although the shell it started in can.
          connection() == startedOn && isCurrent(pane)
            && adapter?.forwardedUploadAttachment(pane, requireInput: true) == attachment
        },
        deliver: { [weak adapter] text in
          guard let handle = adapter?.handles[pane], handle.state == .running else { return false }
          return handle.viewState.paste(text: text)
        },
        onFailure: { showFailure(pane, $0) },
        onAbandoned: { [weak adapter] lostConnection in
          // The same shell still being there means only the way to it is gone.
          abandon(
            pane,
            lostConnection || !isCurrent(pane)
              || adapter?.forwardedUploadAttachment(pane, requireInput: false) == attachment)
        })
    }
  }
}
