import CryptoKit
import Foundation

/// The digest prevents redaction or truncation from turning a confirmed path into a different copy target.
public enum UploadedFileRetainedPath {
  public static func metadata(path: String) -> [String: ActivityMetadataValue] {
    guard valid(path) else { return [:] }
    return ["upload_remote_path": .string(path), "upload_path_sha256": .string(digest(path))]
  }

  public static func path(in draft: ActivityEventDraft) -> String? {
    guard draft.eventType == "ssh.file_upload", draft.status == .succeeded,
      draft.metadata["upload_outcome"] == .string("uploaded"),
      case .string(let path) = draft.metadata["upload_remote_path"], valid(path),
      draft.metadata["upload_path_sha256"] == .string(digest(path)) else { return nil }
    return path
  }

  private static func valid(_ path: String) -> Bool {
    path.hasPrefix("/") && path.utf8.count <= 2_000
      && !path.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
      && !path.split(separator: "/").contains { $0 == ".." || $0 == "." }
  }
  private static func digest(_ path: String) -> String {
    SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
  }
}
