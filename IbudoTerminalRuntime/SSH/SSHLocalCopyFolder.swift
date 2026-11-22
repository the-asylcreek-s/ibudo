import CryptoKit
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
  private var digest = SHA256()
  private let inode: UInt64
  private let device: Int32

  init(folder: SSHLocalCopyFolder) throws {
    try folder.validate()
    self.folder = folder
    descriptor = openat(folder.descriptor, partial, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { throw SSHFileUploadError.writeFailed }
    var value = stat()
    guard fstat(descriptor, &value) == 0 else {
      close(descriptor)
      unlinkat(folder.descriptor, partial, 0)
      throw SSHFileUploadError.writeFailed
    }
    inode = value.st_ino
    device = value.st_dev
  }

  deinit {
    if ownsPartial() { unlinkat(folder.descriptor, partial, 0) }
    close(descriptor)
  }

  private func ownsPartial() -> Bool {
    var value = stat()
    return fstatat(folder.descriptor, partial, &value, AT_SYMLINK_NOFOLLOW) == 0
      && value.st_ino == inode && value.st_dev == device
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
    digest.update(data: data)
  }

  func verify(expectedSize: Int64, progress: () -> Void = {}) throws {
    guard bytes == expectedSize, fsync(descriptor) == 0 else {
      throw SSHFileUploadError.writeFailed
    }
    var stored = SHA256()
    var offset: Int64 = 0
    var buffer = [UInt8](repeating: 0, count: SSHFileUploadTransfer.chunkSize)
    while offset < expectedSize {
      try Task.checkCancellation()
      let count = pread(descriptor, &buffer, min(buffer.count, Int(clamping: expectedSize - offset)), offset)
      if count < 0, errno == EINTR { continue }
      guard count > 0 else { throw SSHFileUploadError.checksumMismatch }
      stored.update(data: Data(buffer.prefix(count)))
      offset += Int64(count)
      progress()
    }
    var value = stat()
    guard fstat(descriptor, &value) == 0, value.st_size == expectedSize,
      stored.finalize() == digest.finalize()
    else { throw SSHFileUploadError.checksumMismatch }
  }

  func publish(name: String, policy: SSHFileUploadCollisionPolicy) throws -> SSHFileUploadResult {
    try folder.validate()
    try Task.checkCancellation()
    guard ownsPartial(), SSHFileUploadTransfer.validBasename(name) else {
      throw SSHFileUploadError.invalidDestination
    }
    try applyQuarantine()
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
      if linkat(folder.descriptor, partial, folder.descriptor, candidate, 0) == 0 {
        unlinkat(folder.descriptor, partial, 0)
        return result(name: candidate, outcome: .uploaded)
      }
      guard errno == EEXIST else { throw SSHFileUploadError.writeFailed }
      if policy == .skip { return result(name: name, outcome: .skipped) }
    }
    throw SSHFileUploadError.remote("collision_limit")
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
