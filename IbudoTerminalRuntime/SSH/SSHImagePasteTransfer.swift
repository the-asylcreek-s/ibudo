import AppKit
import Foundation
import IbudoCore
import ImageIO

enum SSHImagePasteError: String, Error {
  case unsupportedImage = "image_paste_unsupported_image"
  case queueFull = "image_paste_queue_full"
  case imageTooLarge = "image_paste_image_too_large"
  case uploadFailed = "image_paste_upload_failed"
  case deliveryFailed = "image_paste_delivery_failed"
}

struct SSHImagePasteImage: Equatable, Sendable {
  static let maximumBytes = 64 << 20
  // Bound the decode separately from the encoded PNG. This fits an 8K frame at four bytes per pixel.
  private static let maximumPixels = 32 << 20

  let bytes: Data
  let metadata: SSHImagePasteClipboardMetadata

  static func checkDimensions(_ bytes: Data) throws {
    guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
      let width = properties[kCGImagePropertyPixelWidth as String] as? Int, width > 0,
      let height = properties[kCGImagePropertyPixelHeight as String] as? Int, height > 0
    else { throw SSHImagePasteError.unsupportedImage }
    guard width <= maximumPixels / height else { throw SSHImagePasteError.imageTooLarge }
  }

  @MainActor
  func pngData(isCurrent: () -> Bool) async throws -> Data {
    guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
    guard metadata.conversion == .convertedToPNG else { return bytes }

    let conversion = Task.detached(priority: .userInitiated) {
      try Task.checkCancellation()
      guard let bitmap = NSBitmapImageRep(data: bytes) else { throw SSHImagePasteError.unsupportedImage }
      try Task.checkCancellation()
      guard let png = bitmap.representation(using: .png, properties: [:]) else {
        throw SSHImagePasteError.unsupportedImage
      }
      guard png.count <= Self.maximumBytes else { throw SSHImagePasteError.imageTooLarge }
      return png
    }
    let png = try await withTaskCancellationHandler {
      try await conversion.value
    } onCancel: {
      conversion.cancel()
    }
    guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
    return png
  }
}

public struct SSHImagePasteTransfer {
  static func timestamp(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    return formatter.string(from: date)
  }

  /// What the user can do about a failed paste, or nil when the code calls for no particular advice.
  public static func failureMessage(_ code: String?) -> String? {
    switch code {
    case "file_paste_helperUnavailable": "Paste requires the remote file helper to be ready."
    case "file_paste_sourceNotRegular":
      "Paste supports regular files only, excluding folders, packages, and symbolic links."
    case "file_paste_sourceUnavailable":
      "A copied file is missing, unreadable, or a symbolic link. Copy regular files and retry."
    case "file_paste_sourceOnAnotherMac":
      "This file was copied on another Mac, and macOS does not let ibùdó read it. "
        + "Save it on this Mac, then copy it again."
    case "file_paste_sourceChanged":
      "A copied file changed during transfer. Copy it again and retry."
    case "file_paste_queueFull", SSHImagePasteError.queueFull.rawValue:
      "Too many pastes are waiting for this terminal. Retry when they finish."
    case "file_paste_tooManyFiles":
      "Paste supports up to 32 files at once. Copy fewer files and retry."
    case "file_paste_tooLarge":
      "Paste supports up to 256 MB at once in this terminal. Copy less and retry."
    case SSHImagePasteError.imageTooLarge.rawValue:
      "This image is too large to paste. Copy a smaller one and retry."
    case SSHImagePasteError.unsupportedImage.rawValue:
      "Clipboard image could not be decoded or converted to PNG."
    case "paste_connection_lost":
      "The connection was lost before the paste finished. Paste again when it is back."
    case "paste_terminal_ended": "The terminal ended before the paste finished. Paste again."
    default: nil
    }
  }

  static func diagnosticCode(_ error: Error) -> String {
    if let batch = error as? SSHFilePasteFailure {
      return diagnosticCode(batch.cause) + (batch.cleanupFailed ? "_cleanup_failed" : "")
    }
    if let image = error as? SSHImagePasteError { return image.rawValue }
    guard let file = error as? SSHFileUploadError else { return SSHImagePasteError.uploadFailed.rawValue }
    switch file {
    case .remote: return "file_paste_remote_failure"
    default: return "file_paste_\(String(describing: file))"
    }
  }

  static func quote(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
  }
}
