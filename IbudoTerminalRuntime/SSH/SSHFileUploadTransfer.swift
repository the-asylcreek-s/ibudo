import Foundation
import IbudoCore

public enum SSHFileUploadTransfer {
  static func validDirectory(_ path: String) -> Bool {
    path == "/"
      || (SSHRemoteFilesRequest.isValidPath(path) && !path.hasSuffix("/")
        && !path.contains("//") && !path.split(separator: "/").contains("."))
  }

  static func validResultName(
    _ name: String, original: String, policy: SSHFileUploadCollisionPolicy
  ) -> Bool {
    if name.utf8.elementsEqual(original.utf8) { return true }
    guard policy == .keepBoth else { return false }
    var extensionPart =
      original.utf8.lastIndex(of: 46).map {
        String(decoding: original.utf8[$0...], as: UTF8.self)
      } ?? ""
    if extensionPart.utf8.count > 64 { extensionPart = "" }
    let originalStem = String(
      decoding: original.utf8.dropLast(extensionPart.utf8.count), as: UTF8.self)
    guard name.utf8.suffix(extensionPart.utf8.count).elementsEqual(extensionPart.utf8) else {
      return false
    }
    let withoutExtension = String(
      decoding: name.utf8.dropLast(extensionPart.utf8.count), as: UTF8.self)
    guard withoutExtension.hasSuffix(")"),
      let marker = withoutExtension.range(of: " (", options: .backwards),
      let number = Int(withoutExtension[marker.upperBound...].dropLast()),
      (1...9999).contains(number)
    else { return false }
    let suffix = " (\(number))"
    let limit = 255 - suffix.utf8.count - extensionPart.utf8.count
    var scalars = originalStem.unicodeScalars
    while String(scalars).utf8.count > limit { scalars.removeLast() }
    return name.utf8.elementsEqual((String(scalars) + suffix + extensionPart).utf8)
  }

  static func validBasename(_ name: String) -> Bool {
    !name.isEmpty && name.utf8.count <= 255 && name != "." && name != ".."
      && !name.contains("/")
      && !name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
  }
}

final class UploadProgressClock: @unchecked Sendable {
  private let lock = NSLock()
  private var lastProgress = ContinuousClock.now
  private var commit = false
  var committed: Bool { lock.withLock { commit } }
  func touch() { lock.withLock { lastProgress = .now } }
  func beginCommit() {
    lock.withLock {
      commit = true
      lastProgress = .now
    }
  }
  func expired(idle: Duration, finalization: Duration) -> Bool {
    lock.withLock { lastProgress.duration(to: .now) >= (commit ? finalization : idle) }
  }
}

extension SSHFileUploadError {
  /// A server's or helper's `mkdir` error code as one of the outcomes every destination shares.
  static func folderCreation(code: String) -> Self {
    switch code {
    case "exists": .folderExists
    case "not_directory": .nameTaken
    case "permission_denied": .permissionDenied
    case "invalid_path": .invalidDestination
    // Such as a full or read-only disk.
    case "internal_error": .writeFailed
    default: .destinationUnavailable
    }
  }
}
