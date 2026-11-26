import Foundation
import IbudoCore

enum SSHImagePasteError: String, Error {
  case unsupportedImage = "image_paste_unsupported_image"
  case queueFull = "image_paste_queue_full"
  case uploadFailed = "image_paste_upload_failed"
  case invalidAcknowledgement = "image_paste_invalid_acknowledgement"
  case deliveryFailed = "image_paste_delivery_failed"
}

struct SSHImagePasteTransfer {
  static func timestamp(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    return formatter.string(from: date)
  }

  // The EXIT trap only owns this mktemp directory. Successful files outlive the pane.
  static let script = #"""
    set -eu
    umask 077
    dir=
    cleanup() { [ -z "$dir" ] || rm -rf -- "$dir"; }
    trap cleanup EXIT
    trap 'exit 130' HUP INT TERM
    dir=$(mktemp -d "/tmp/ibudo-paste-$1-XXXXXXXXXX")
    chmod 700 "$dir"
    cat > "$dir/image.png"
    chmod 600 "$dir/image.png"
    actual=$(wc -c < "$dir/image.png" | tr -d '[:space:]')
    [ "$actual" = "$2" ] || exit 1
    printf '%s\n' "$dir/image.png"
    dir=
    """#

  static func command(timestamp: String, byteCount: Int) -> String {
    "sh -c \(quote(script)) sh \(quote(timestamp)) \(byteCount)"
  }

  static func acknowledgedPath(_ data: Data, timestamp: String) throws -> String {
    guard data.count < 256, let text = String(data: data, encoding: .utf8),
      text.range(
        of: "\\A/tmp/ibudo-paste-" + NSRegularExpression.escapedPattern(for: timestamp)
          + "-[A-Za-z0-9]{10}/image\\.png\\n\\z", options: .regularExpression) != nil
    else { throw SSHImagePasteError.invalidAcknowledgement }
    return String(text.dropLast())
  }

  static func upload(
    _ data: Data, origin: SSHImagePasteOrigin, connection: SSHOwnedConnection,
    environment: [String: String], timestamp: String
  ) async throws -> String {
    let prepared = connection.imagePasteDestination(
      paneContentID: origin.paneContentID, environment: environment,
      command: command(timestamp: timestamp, byteCount: data.count))
    let result = try await SSHCapabilityProcessAdapter().run(prepared, stdin: data)
    try Task.checkCancellation()
    guard result.exitCode == 0, !result.timedOut, !result.cancelled, !result.stdoutTruncated else {
      throw SSHImagePasteError.uploadFailed
    }
    return try acknowledgedPath(result.stdout, timestamp: timestamp)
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
