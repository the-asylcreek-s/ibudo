import Foundation

public enum LocalControlDiscoverySecurity {
  public static func isTrustedDirectory(_ url: URL, currentUserID: Int) -> Bool {
    var info = stat()
    return lstat(url.path, &info) == 0
      && info.st_mode & S_IFMT == S_IFDIR
      && Int(info.st_uid) == currentUserID
      && info.st_mode & 0o022 == 0
  }

  public static func prepareDirectory(_ url: URL, currentUserID: Int) throws {
    var info = stat()
    if lstat(url.path, &info) != 0 {
      guard errno == ENOENT else { throw POSIXError(.EACCES) }
      try FileManager.default.createDirectory(
        at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }
    guard lstat(url.path, &info) == 0,
      info.st_mode & S_IFMT == S_IFDIR, Int(info.st_uid) == currentUserID
    else { throw POSIXError(.EACCES) }
    guard chmod(url.path, 0o700) == 0,
      isTrustedDirectory(url, currentUserID: currentUserID)
    else { throw POSIXError(.EACCES) }
  }

  public static func isTrustedRecord(_ url: URL, currentUserID: Int) -> Bool {
    let directory = url.deletingLastPathComponent()
    let root = directory.deletingLastPathComponent()
    guard isTrustedDirectory(directory, currentUserID: currentUserID),
      root.lastPathComponent != "ibudo-\(currentUserID)"
        || isTrustedDirectory(root, currentUserID: currentUserID)
    else { return false }
    var info = stat()
    return lstat(url.path, &info) == 0
      && info.st_mode & S_IFMT == S_IFREG
      && info.st_mode & 0o022 == 0
      && Int(info.st_uid) == currentUserID
  }
}
