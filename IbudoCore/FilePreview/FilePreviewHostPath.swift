import Foundation

/// Resolves a markdown link or image destination against the file that contains it,
/// on that file's own host. It is lexical only and never touches this Mac's filesystem.
public enum FilePreviewHostPath {
  /// Returns the target inside the base's root, or nil for web, unsupported and out-of-root targets.
  public static func resolve(
    _ destination: String, relativeTo base: FilePreviewLocation
  ) -> FilePreviewLocation? {
    guard let path = absolutePath(for: destination, baseFilePath: base.path) else { return nil }
    switch base {
    case .local(let local):
      guard let location = try? LocalFileLocation(path: path, rootPath: local.rootPath) else {
        return nil
      }
      return .local(location)
    case .remote(let remote):
      guard
        let location = try? RemoteFileLocation(
          sourcePaneContentID: remote.sourcePaneContentID, launchIdentity: remote.launchIdentity,
          rootPath: remote.rootPath, path: path, sourceName: remote.sourceName)
      else { return nil }
      return .remote(location)
    }
  }

  private static func absolutePath(for destination: String, baseFilePath: String) -> String? {
    if let url = URL(string: destination), let scheme = url.scheme?.lowercased() {
      guard scheme == "file", url.host() == nil || url.host() == "" || url.host() == "localhost"
      else { return nil }
      return normalized(url.path)
    }
    guard !hasSchemePrefix(destination), !destination.hasPrefix("//"),
      let components = URLComponents(string: destination),
      components.scheme == nil, components.host == nil, !components.path.isEmpty
    else { return nil }
    if components.path.hasPrefix("/") { return normalized(components.path) }
    let folder = baseFilePath.split(separator: "/", omittingEmptySubsequences: false).dropLast()
      .joined(separator: "/")
    return normalized(folder + "/" + components.path)
  }

  private static func normalized(_ path: String) -> String? {
    guard path.hasPrefix("/") else { return nil }
    var parts: [Substring] = []
    for part in path.split(separator: "/", omittingEmptySubsequences: true) {
      switch part {
      case ".": continue
      case "..":
        guard !parts.isEmpty else { return nil }
        parts.removeLast()
      default: parts.append(part)
      }
    }
    return "/" + parts.joined(separator: "/")
  }

  private static func hasSchemePrefix(_ destination: String) -> Bool {
    guard let colon = destination.firstIndex(of: ":") else { return false }
    if let slash = destination.firstIndex(of: "/"), slash < colon { return false }
    let scheme = destination[..<colon]
    guard let first = scheme.first, first.isLetter else { return false }
    return scheme.allSatisfy { $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == "." }
  }
}
