import Darwin
import Foundation
import IbudoCore
import OSLog

/// An opened folder pins local publication to the destination selected by the user.
public final class SSHLocalCopyFolder: @unchecked Sendable {
  public let url: URL
  let descriptor: Int32
  private let device: Int32
  private let inode: UInt64

  private init(url: URL, descriptor: Int32, value: stat) {
    self.url = url
    self.descriptor = descriptor
    device = value.st_dev
    inode = value.st_ino
  }

  deinit { close(descriptor) }

  public static func capture(_ url: URL) throws -> SSHLocalCopyFolder {
    guard url.isFileURL else { throw SSHFileUploadError.invalidDestination }
    let descriptor = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard descriptor >= 0 else { throw SSHFileUploadError.destinationUnavailable }
    var value = stat()
    guard fstat(descriptor, &value) == 0 else {
      close(descriptor)
      throw SSHFileUploadError.destinationUnavailable
    }
    return SSHLocalCopyFolder(url: url, descriptor: descriptor, value: value)
  }

  /// One level only, with the same outcomes as the servers' `mkdir`.
  public static func create(_ url: URL) throws {
    guard url.isFileURL, SSHFileUploadTransfer.validBasename(url.lastPathComponent) else {
      throw SSHFileUploadError.invalidDestination
    }
    guard mkdir(url.path, 0o777) != 0 else { return }
    switch errno {
    case EEXIST:
      var value = stat()
      guard lstat(url.path, &value) == 0 else { throw SSHFileUploadError.destinationUnavailable }
      throw value.st_mode & S_IFMT == S_IFDIR
        ? SSHFileUploadError.folderExists : SSHFileUploadError.nameTaken
    case ENOTDIR: throw SSHFileUploadError.nameTaken
    case EACCES, EPERM: throw SSHFileUploadError.permissionDenied
    case ENOSPC, EDQUOT, EROFS: throw SSHFileUploadError.writeFailed
    default: throw SSHFileUploadError.destinationUnavailable
    }
  }

  func validate() throws {
    var value = stat()
    guard lstat(url.path, &value) == 0, value.st_dev == device, value.st_ino == inode,
      value.st_mode & S_IFMT == S_IFDIR
    else { throw SSHFileUploadError.destinationUnavailable }
  }
}

/// Owns only its exclusive partial entry. Publication never follows a destination symlink.
final class SSHLocalCopyWriter {
  private let folder: SSHLocalCopyFolder
  private let partial = ".ibudo-copy-\(UUID().uuidString).partial"
  private let descriptor: Int32
  private var bytes: Int64 = 0

  init(folder: SSHLocalCopyFolder, executable: Bool = false) throws {
    try folder.validate()
    self.folder = folder
    descriptor = openat(
      folder.descriptor, partial, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
      executable ? 0o700 : 0o600)
    guard descriptor >= 0 else { throw SSHFileUploadError.writeFailed }
  }

  deinit {
    if ownsPartial() { unlinkat(folder.descriptor, partial, 0) }
    close(descriptor)
  }

  private func ownsPartial() -> Bool {
    // exFAT gives a file another inode at its first write, so this asks for the current one.
    var own = stat()
    var value = stat()
    return fstat(descriptor, &own) == 0
      && fstatat(folder.descriptor, partial, &value, AT_SYMLINK_NOFOLLOW) == 0
      && value.st_ino == own.st_ino && value.st_dev == own.st_dev
  }

  func write(_ data: Data) throws {
    try folder.validate()
    var written = 0
    while written < data.count {
      try Task.checkCancellation()
      let count = data.withUnsafeBytes {
        Darwin.write(descriptor, $0.baseAddress!.advanced(by: written), data.count - written)
      }
      if count < 0, errno == EINTR { continue }
      guard count > 0 else { throw SSHFileUploadError.writeFailed }
      written += count
    }
    bytes += Int64(written)
  }

  func verify(expectedSize: Int64) throws {
    var value = stat()
    guard bytes == expectedSize, fsync(descriptor) == 0,
      fstat(descriptor, &value) == 0, value.st_size == expectedSize
    else { throw SSHFileUploadError.writeFailed }
  }

  /// `original` is the source of a copy within this Mac.
  func publish(
    name: String, policy: SSHFileUploadCollisionPolicy, attributesOf original: SSHLocalUploadFile? = nil
  ) throws -> SSHFileUploadResult {
    try folder.validate()
    try Task.checkCancellation()
    guard ownsPartial(), SSHFileUploadTransfer.validBasename(name) else {
      throw SSHFileUploadError.invalidDestination
    }
    if let original { try copyAttributes(of: original) } else { try applyQuarantine() }
    if policy == .replace {
      var value = stat()
      let status = fstatat(folder.descriptor, name, &value, AT_SYMLINK_NOFOLLOW)
      if status == 0, value.st_mode & S_IFMT == S_IFDIR {
        throw SSHFileUploadError.remote("destination_is_directory")
      }
      guard status == 0 || errno == ENOENT,
        renameat(folder.descriptor, partial, folder.descriptor, name) == 0
      else { throw SSHFileUploadError.writeFailed }
      return result(name: name, outcome: .uploaded)
    }
    for attempt in 0..<10_000 {
      let candidate = attempt == 0 ? name : Self.numberedName(name, number: attempt)
      if try publish(asFree: candidate) { return result(name: candidate, outcome: .uploaded) }
      if policy == .skip { return result(name: name, outcome: .skipped) }
    }
    throw SSHFileUploadError.remote("collision_limit")
  }

  /// False when `name` is taken.
  private func publish(asFree name: String) throws -> Bool {
    if linkat(folder.descriptor, partial, folder.descriptor, name, 0) == 0 {
      unlinkat(folder.descriptor, partial, 0)
      return true
    }
    if errno != EEXIST {
      // exFAT has no hard links: an empty file claims the name, and the partial replaces it.
      let claim = openat(folder.descriptor, name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
      if claim >= 0 {
        close(claim)
        if renameat(folder.descriptor, partial, folder.descriptor, name) == 0 { return true }
        unlinkat(folder.descriptor, name, 0)
        throw SSHFileUploadError.writeFailed
      }
    }
    guard errno == EEXIST else { throw SSHFileUploadError.writeFailed }
    return false
  }

  /// Goes on when the volume cannot hold an attribute, as exFAT refuses a resource fork, unless that
  /// loses the quarantine.
  private func copyAttributes(of original: SSHLocalUploadFile) throws {
    let source = try original.openValidated()
    defer { close(source) }
    let status = fcopyfile(source, descriptor, nil, copyfile_flags_t(COPYFILE_XATTR))
    guard status == 0 || errno == EINVAL || errno == ENOTSUP else {
      throw SSHFileUploadError.writeFailed
    }
    let quarantine = "com.apple.quarantine"
    let expected = fgetxattr(source, quarantine, nil, 0, 0, 0) >= 0
    guard !expected || fgetxattr(descriptor, quarantine, nil, 0, 0, 0) >= 0 else {
      throw SSHFileUploadError.writeFailed
    }
  }

  private func applyQuarantine() throws {
    // Use the open inode so a path swap cannot redirect the metadata write.
    // Never publish remote bytes without quarantine; the partial is removed on failure.
    let timestamp = String(Int64(Date().timeIntervalSince1970), radix: 16)
    let value = Array("0081;\(timestamp);Ibudo;\(UUID().uuidString)".utf8)
    let status = value.withUnsafeBytes {
      fsetxattr(descriptor, "com.apple.quarantine", $0.baseAddress, $0.count, 0, 0)
    }
    if status != 0 {
      let code = errno
      Logger(subsystem: "com.ibudo.app", category: "ssh-files")
        .warning("Could not quarantine SSH download (errno \(code)).")
      throw SSHFileUploadError.writeFailed
    }
  }

  private func result(name: String, outcome: SSHFileUploadResult.Outcome) -> SSHFileUploadResult {
    .init(outcome: outcome, basename: name, path: folder.url.appendingPathComponent(name).path, bytes: bytes)
  }

  static func numberedName(_ name: String, number: Int) -> String {
    var ext = name.utf8.lastIndex(of: 46).map { String(decoding: name.utf8[$0...], as: UTF8.self) } ?? ""
    if ext.utf8.count > 64 { ext = "" }
    let suffix = " (\(number))"
    var stem = String(decoding: name.utf8.dropLast(ext.utf8.count), as: UTF8.self).unicodeScalars
    while String(stem).utf8.count > 255 - suffix.utf8.count - ext.utf8.count { stem.removeLast() }
    return String(stem) + suffix + ext
  }
}
