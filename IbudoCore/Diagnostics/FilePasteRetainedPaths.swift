import CryptoKit
import Foundation

/// Recovery is available only when the persisted batch remains intact after sanitization.
public enum FilePasteRetainedPaths {
  public static func metadata(_ paths: [String]) -> [String: ActivityMetadataValue] {
    guard valid(paths), let data = try? JSONEncoder().encode(paths),
      let json = String(data: data, encoding: .utf8) else { return [:] }
    let directory = (paths[0] as NSString).deletingLastPathComponent
    var values: [String: ActivityMetadataValue] = ["file_paste_directory": .string(directory)]
    if json.count <= 2_000 {
      values["file_paste_paths"] = .string(json)
      values["file_paste_paths_sha256"] = .string(digest(json))
    }
    return values
  }

  public static func copyText(in draft: ActivityEventDraft) -> String? {
    guard draft.eventType == "ssh.image_paste", draft.status == .failed,
      draft.metadata["paste_content_kind"] == .string("files"),
      case .string(let json) = draft.metadata["file_paste_paths"],
      draft.metadata["file_paste_paths_sha256"] == .string(digest(json)),
      let paths = try? JSONDecoder().decode([String].self, from: Data(json.utf8)), valid(paths)
    else { return nil }
    return paths.map { "'" + $0.replacingOccurrences(of: "'", with: "'\"'\"'") + "'" }.joined(separator: " ")
  }

  public static func directory(in draft: ActivityEventDraft) -> String? {
    guard draft.eventType == "ssh.image_paste", draft.status == .failed,
      draft.metadata["paste_content_kind"] == .string("files"),
      case .string(let directory) = draft.metadata["file_paste_directory"],
      valid([directory + "/file"]) else { return nil }
    return directory
  }

  private static func valid(_ paths: [String]) -> Bool {
    guard let first = paths.first else { return false }
    let directory = (first as NSString).deletingLastPathComponent
    guard directory.range(of: #"\A/tmp/ibudo-paste-[0-9]{8}-[0-9]{6}-[A-Za-z0-9]{10}\z"#,
      options: .regularExpression) != nil else { return false }
    return paths.allSatisfy { path in
      let name = (path as NSString).lastPathComponent
      return path == directory + "/" + name && !name.isEmpty && name != "." && name != ".."
        && name.utf8.count <= 255
        && !path.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
  }

  private static func digest(_ value: String) -> String {
    SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
  }
}
