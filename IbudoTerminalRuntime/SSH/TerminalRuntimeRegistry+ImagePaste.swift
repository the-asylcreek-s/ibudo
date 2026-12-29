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

  /// Files are pasted as files, then text as text, and only then an image as an upload.
  @MainActor
  static func capture(_ pasteboard: NSPasteboard, canCapture: Bool = true) -> Self {
    let types = pasteboard.types ?? []
    let offeredTypes = types.map(\.rawValue)
    let offers = fileOffers(pasteboard)
    // An unofficial Universal Clipboard marker, so it only explains a file that could not be read.
    let unreadableCode =
      offeredTypes.contains("com.apple.is-remote-clipboard")
      ? "file_paste_sourceOnAnotherMac" : "file_paste_sourceUnavailable"
    if let first = offers.first {
      let metadata = SSHImagePasteClipboardMetadata(
        offeredTypes: offeredTypes, sourceType: first.0.rawValue, conversion: .originalFiles)
      guard canCapture else { return .invalidFiles(metadata, "file_paste_queueFull") }
      let urls = offers.compactMap { _, url -> URL? in
        guard let url, url.isFileURL,
          url.host == nil || url.host == "" || url.host?.lowercased() == "localhost"
        else { return nil }
        return url
      }
      guard urls.count == offers.count else {
        return .invalidFiles(metadata, unreadableCode)
      }
      guard urls.count <= 32 else { return .invalidFiles(metadata, "file_paste_tooManyFiles") }
      return captureFiles(urls, metadata: metadata, unreadableCode: unreadableCode)
    }
    let imageTypes = types.filter { UTType($0.rawValue)?.conforms(to: .image) == true }
    guard !imageTypes.isEmpty, !holdsText(pasteboard) else { return .none }
    guard canCapture else {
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
  static func holdsFiles(_ pasteboard: NSPasteboard) -> Bool {
    !fileOffers(pasteboard).isEmpty
  }

  static func holdsText(_ pasteboard: NSPasteboard) -> Bool {
    guard let text = pasteboard.string(forType: .string), !text.isEmpty else { return false }
    // A browser's picture can carry its own address as text; that is still only the picture.
    return !holdsImage(pasteboard) || text != pasteboard.string(forType: .URL)
  }

  static func holdsImage(_ pasteboard: NSPasteboard) -> Bool {
    pasteboard.types?.contains { UTType($0.rawValue)?.conforms(to: .image) == true } == true
  }

  private static func fileOffers(_ pasteboard: NSPasteboard)
    -> [(NSPasteboard.PasteboardType, URL?)]
  {
    (pasteboard.pasteboardItems ?? []).compactMap { item in
      if item.types.contains(.fileURL) {
        return (.fileURL, item.string(forType: .fileURL).flatMap(URL.init(string:)))
      }
      if let raw = item.string(forType: .URL), let url = URL(string: raw), url.isFileURL {
        return (.URL, url)
      }
      return nil
    }
  }

  private static func captureFiles(
    _ urls: [URL], metadata: SSHImagePasteClipboardMetadata, unreadableCode: String
  ) -> Self {
    do {
      let files = try urls.map { url in
        guard SSHFileUploadTransfer.validBasename(url.lastPathComponent),
          (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage != true
        else { throw SSHFileUploadError.sourceNotRegular }
        return try SSHLocalUploadFile.capture(url)
      }
      return .files(files, metadata)
    } catch SSHFileUploadError.sourceUnavailable {
      return .invalidFiles(metadata, unreadableCode)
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

  public func cancelImagePaste(for pane: PaneContentID) {
    imagePasteCoordinator.cancel(pane)
  }

  public func bindImagePasteObserver(_ observer: (@MainActor (SSHImagePasteEvent) -> Void)?) {
    imagePasteCoordinator.observer = observer
  }

  internal func bindImagePasteInput() {
    guard let adapter = adapter as? GhosttyTerminalRuntimeAdapter else { return }
    adapter.imagePasteHandler = { [weak self] pane, board in
      self?.captureImagePaste(in: pane, pasteboard: board) ?? false
    }
    // A hidden surface is released after a while, and an upload can take longer than that.
    // A minimised popup's row reads its terminal's screen over the surface's stream.
    adapter.keepsHiddenSurface = { [imagePasteCoordinator, popup] in
      imagePasteCoordinator.isLoading($0) || popup.paneIDs.contains($0)
    }
  }

  @discardableResult
  internal func captureImagePaste(in pane: PaneContentID, pasteboard: NSPasteboard) -> Bool {
    guard sshRemoteCWDBindings[pane]?.managedResource != nil else { return false }
    return captureManagedImagePaste(in: pane, pasteboard: pasteboard)
  }

  internal func endSSHProcessRemoteCapability(for paneContentID: PaneContentID) {
    imagePasteCoordinator.cancel(paneContentID)
    sshRemoteCWDBindings.removeValue(forKey: paneContentID)
    endSSHRemoteCapability(for: paneContentID)
  }
}
