import AppKit
import IbudoCore
import UniformTypeIdentifiers

enum SSHImagePasteClipboard: Equatable {
  case none
  case unsupported(SSHImagePasteClipboardMetadata)
  case invalidImage(SSHImagePasteClipboardMetadata, SSHImagePasteError)
  case image(SSHImagePasteImage)
  case files([SSHLocalUploadFile], SSHImagePasteClipboardMetadata)
  case invalidFiles(SSHImagePasteClipboardMetadata, String)

  @MainActor
  static func capture(_ pasteboard: NSPasteboard, canReadImage: Bool = true) -> Self {
    let types = pasteboard.types ?? []
    let offeredTypes = types.map(\.rawValue)
    if types.contains(.fileURL) {
      let metadata = SSHImagePasteClipboardMetadata(
        offeredTypes: offeredTypes,
        sourceType: NSPasteboard.PasteboardType.fileURL.rawValue, conversion: .originalFiles)
      guard
        let urls = pasteboard.readObjects(
          forClasses: [NSURL.self],
          options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty,
        urls.count == pasteboard.pasteboardItems?.filter({ $0.types.contains(.fileURL) }).count
      else { return .invalidFiles(metadata, "file_paste_sourceUnavailable") }
      return captureFiles(urls, metadata: metadata)
    }
    let imageTypes = types.filter { UTType($0.rawValue)?.conforms(to: .image) == true }
    guard !imageTypes.isEmpty else { return .none }
    guard canReadImage else {
      return .invalidImage(.init(offeredTypes: offeredTypes, conversion: .unsupported), .queueFull)
    }
    if types.contains(.png), let bytes = pasteboard.data(forType: .png) {
      let metadata = SSHImagePasteClipboardMetadata(
        offeredTypes: offeredTypes, sourceType: NSPasteboard.PasteboardType.png.rawValue,
        conversion: .originalPNG)
      guard bytes.count <= SSHImagePasteImage.maximumBytes else {
        return .invalidImage(metadata, .imageTooLarge)
      }
      return .image(.init(bytes: bytes, metadata: metadata))
    }
    var oversized: SSHImagePasteClipboardMetadata?
    for type in imageTypes where type != .png {
      guard let bytes = pasteboard.data(forType: type) else { continue }
      let metadata = SSHImagePasteClipboardMetadata(
        offeredTypes: offeredTypes, sourceType: type.rawValue, conversion: .convertedToPNG)
      guard bytes.count <= SSHImagePasteImage.maximumBytes else {
        oversized = oversized ?? metadata
        continue
      }
      do { try SSHImagePasteImage.checkDimensions(bytes) } catch SSHImagePasteError.imageTooLarge {
        oversized = oversized ?? metadata
        continue
      } catch { continue }
      return .image(.init(bytes: bytes, metadata: metadata))
    }
    if let oversized { return .invalidImage(oversized, .imageTooLarge) }
    return .unsupported(.init(offeredTypes: offeredTypes, conversion: .unsupported))
  }
  @MainActor
  static func captureForwarded(_ pasteboard: NSPasteboard, canReadImage: Bool = true) -> Self {
    let offers = (pasteboard.pasteboardItems ?? []).compactMap { item
      -> (NSPasteboard.PasteboardType, URL?)? in
      if item.types.contains(.fileURL) {
        return (.fileURL, item.string(forType: .fileURL).flatMap(URL.init(string:)))
      }
      if let raw = item.string(forType: .URL), let url = URL(string: raw), url.isFileURL {
        return (.URL, url)
      }
      return nil
    }
    if let first = offers.first {
      let metadata = SSHImagePasteClipboardMetadata(
        offeredTypes: (pasteboard.types ?? []).map(\.rawValue),
        sourceType: first.0.rawValue, conversion: .originalFiles)
      let urls = offers.compactMap { _, url -> URL? in
        guard let url, url.isFileURL,
          url.host == nil || url.host == "" || url.host?.lowercased() == "localhost"
        else { return nil }
        return url
      }
      guard urls.count == offers.count, urls.count <= 32 else {
        return .invalidFiles(metadata, "file_paste_sourceUnavailable")
      }
      return captureFiles(urls, metadata: metadata)
    }
    if pasteboard.types?.contains(.fileURL) != true,
      pasteboard.string(forType: .string)?.isEmpty == false
    { return .none }
    return capture(pasteboard, canReadImage: canReadImage)
  }

  private static func captureFiles(
    _ urls: [URL], metadata: SSHImagePasteClipboardMetadata
  ) -> Self {
    do {
      let files = try urls.map { url in
        guard SSHFileUploadTransfer.validBasename(url.lastPathComponent),
          (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage != true
        else { throw SSHFileUploadError.sourceNotRegular }
        return try SSHLocalUploadFile.capture(url)
      }
      return .files(files, metadata)
    } catch { return .invalidFiles(metadata, SSHImagePasteTransfer.diagnosticCode(error)) }
  }
}

extension TerminalRuntimeRegistry {
  public func bindImagePasteLoadingObserver(_ observer: (@MainActor (PaneContentID, Bool) -> Void)?) {
    imagePasteCoordinator.loadingObserver = observer
  }

  public func bindImagePasteProgressObserver(_ observer: (@MainActor (PaneContentID, Int?) -> Void)?) {
    imagePasteCoordinator.progressObserver = observer
  }

  public func isImagePasteLoading(for pane: PaneContentID) -> Bool {
    imagePasteCoordinator.isLoading(pane)
  }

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
    if sshRemoteCWDBindings[pane]?.managedResource != nil {
      return captureManagedImagePaste(in: pane, pasteboard: pasteboard)
    }
    guard let binding = sshRemoteCWDBindings[pane], let connection = binding.ownedConnection,
      entries[pane]?.state == .running,
      let process = sshProcessLifecycleStore.snapshot(for: pane),
      process.generation == binding.processGeneration, process.state == .running
    else { return false }
    let origin = SSHImagePasteOrigin(
      paneContentID: pane, processGeneration: process.generation,
      workspaceTabID: entries[pane]?.workspaceTabID,
      windowID: hostViews[pane]?.window.map { String($0.windowNumber) })
    let image: SSHImagePasteImage
    switch SSHImagePasteClipboard.capture(
      pasteboard, canReadImage: imagePasteCoordinator.canCaptureImage(in: pane))
    {
    case .none:
      return false
    case .unsupported(let capturedMetadata):
      imagePasteCoordinator.reject(origin: origin, clipboardMetadata: capturedMetadata)
      return true
    case .invalidImage(let capturedMetadata, let error):
      imagePasteCoordinator.reject(origin: origin, clipboardMetadata: capturedMetadata, code: error.rawValue)
      return true
    case .invalidFiles(let capturedMetadata, let code):
      imagePasteCoordinator.reject(origin: origin, clipboardMetadata: capturedMetadata, code: code)
      return true
    case .files(let files, let capturedMetadata):
      enqueueFilePaste(
        files, metadata: capturedMetadata, origin: origin,
        connection: connection, environment: binding.capabilityEnvironment)
      return true
    case .image(let captured):
      image = captured
    }
    let isCurrent: @MainActor () -> Bool = { [weak self] in
      guard let self, self.entries[pane]?.state == .running,
        self.sshRemoteCWDBindings[pane]?.ownedConnection === connection,
        let current = self.sshProcessLifecycleStore.snapshot(for: pane)
      else { return false }
      return current.generation == origin.processGeneration && current.state == .running
    }
    imagePasteCoordinator.enqueue(.init(
      origin: origin, byteCount: image.bytes.count, fileCount: 1, clipboardMetadata: image.metadata,
      upload: { timestamp, _ in
        let png = try await image.pngData(isCurrent: isCurrent)
        return [try await SSHImagePasteTransfer.upload(
          png, origin: origin, connection: connection,
          environment: binding.capabilityEnvironment, timestamp: timestamp)]
      },
      cleanup: { _ in true }, isCurrent: isCurrent,
      deliver: { [weak self] path in
        self?.pasteText(path, to: pane).didDeliver == true
      }))
    return true
  }

  internal func endSSHProcessRemoteCapability(for paneContentID: PaneContentID) {
    imagePasteCoordinator.cancel(paneContentID)
    sshRemoteCWDBindings.removeValue(forKey: paneContentID)?.ownedConnection?.close()
    endSSHRemoteCapability(for: paneContentID)
  }
}
