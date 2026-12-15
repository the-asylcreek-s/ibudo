import Foundation

/// Finds a tool on PATH. Empty and relative entries are skipped: they would resolve against the
/// repository, so a checked-out `gh` or `ssh` could be run in place of the user's.
enum PathExecutableLookup {
  static func find(_ name: String, in path: String?) -> URL? {
    guard let path else { return nil }
    for entry in path.split(separator: ":", omittingEmptySubsequences: true)
    where entry.hasPrefix("/") {
      let url = URL(fileURLWithPath: String(entry)).appendingPathComponent(name)
      if FileManager.default.isExecutableFile(atPath: url.path) { return url }
    }
    return nil
  }
}
