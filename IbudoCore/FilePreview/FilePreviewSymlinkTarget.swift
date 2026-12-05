import Foundation

/// Previews keep every file inside the folder they were opened from, symlinks included. A link
/// the user chose to open is the one exception: when its target is outside the root, the
/// preview is rooted at the target's own folder and opened at the target.
public enum FilePreviewSymlinkTarget {
  /// The target and its folder for a link that leaves `root`; nil when the path stays inside the
  /// root, or when either cannot be resolved here.
  public static func escaping(path: String, root: String) -> (path: String, root: String)? {
    guard let resolvedPath = realPath(path), let resolvedRoot = realPath(root) else { return nil }
    return escaping(resolvedPath: resolvedPath, resolvedRoot: resolvedRoot)
  }

  public static func escaping(
    resolvedPath: String, resolvedRoot: String
  ) -> (path: String, root: String)? {
    let contained =
      resolvedRoot == "/" || resolvedPath == resolvedRoot
      || resolvedPath.hasPrefix(resolvedRoot + "/")
    guard !contained else { return nil }
    return (resolvedPath, containingFolder(of: resolvedPath))
  }

  public static func containingFolder(of path: String) -> String {
    let folder = (path as NSString).deletingLastPathComponent
    return folder.isEmpty ? "/" : folder
  }

  private static func realPath(_ path: String) -> String? {
    guard let resolved = realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
  }
}
