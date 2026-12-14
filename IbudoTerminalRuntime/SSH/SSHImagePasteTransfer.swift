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

struct SSHImagePasteTransfer {
  static func timestamp(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    return formatter.string(from: date)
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
