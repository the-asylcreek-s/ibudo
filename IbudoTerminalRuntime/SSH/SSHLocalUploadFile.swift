import Darwin
import Foundation
import IbudoCore

/// A queue entry retains metadata, never the file's contents.
public struct SSHLocalUploadFile: Sendable, Equatable {
  public let url: URL
  public var basename: String { url.lastPathComponent }
  public let size: Int64
  public let isExecutable: Bool
  private let device: Int32
  private let inode: UInt64
  private let modifiedSeconds: Int
  private let modifiedNanoseconds: Int
  private let changedSeconds: Int
  private let changedNanoseconds: Int

  public static func capture(_ url: URL) throws -> Self {
    let descriptor = try openRegular(url)
    defer { close(descriptor) }
    var value = stat()
    guard fstat(descriptor, &value) == 0 else { throw SSHFileUploadError.sourceUnavailable }
    return Self(
      url: url, size: value.st_size, isExecutable: value.st_mode & S_IXUSR != 0,
      device: value.st_dev, inode: value.st_ino,
      modifiedSeconds: value.st_mtimespec.tv_sec, modifiedNanoseconds: value.st_mtimespec.tv_nsec,
      changedSeconds: value.st_ctimespec.tv_sec, changedNanoseconds: value.st_ctimespec.tv_nsec)
  }

  func isInside(_ folder: SSHLocalCopyFolder) -> Bool {
    var value = stat()
    return fstatat(folder.descriptor, basename, &value, AT_SYMLINK_NOFOLLOW) == 0
      && value.st_dev == device && value.st_ino == inode
  }

  public func validateIdentity() throws {
    close(try openValidated())
  }

  func openValidated() throws -> Int32 {
    let descriptor = try Self.openRegular(url)
    do {
      try validate(descriptor)
      return descriptor
    } catch {
      close(descriptor)
      throw error
    }
  }

  func validate(_ descriptor: Int32) throws {
    var value = stat()
    guard fstat(descriptor, &value) == 0,
      value.st_dev == device, value.st_ino == inode, value.st_size == size,
      value.st_mtimespec.tv_sec == modifiedSeconds,
      value.st_mtimespec.tv_nsec == modifiedNanoseconds,
      value.st_ctimespec.tv_sec == changedSeconds, value.st_ctimespec.tv_nsec == changedNanoseconds
    else { throw SSHFileUploadError.sourceChanged }
    var pathValue = stat()
    guard lstat(url.path, &pathValue) == 0, pathValue.st_dev == device, pathValue.st_ino == inode
    else {
      throw SSHFileUploadError.sourceChanged
    }
  }

  private static func openRegular(_ url: URL) throws -> Int32 {
    guard url.isFileURL else { throw SSHFileUploadError.sourceUnavailable }
    let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { throw SSHFileUploadError.sourceUnavailable }
    var value = stat()
    guard fstat(descriptor, &value) == 0, value.st_mode & S_IFMT == S_IFREG else {
      close(descriptor)
      throw SSHFileUploadError.sourceNotRegular
    }
    return descriptor
  }
}
