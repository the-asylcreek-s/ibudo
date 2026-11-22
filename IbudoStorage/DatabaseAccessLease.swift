import Foundation

#if canImport(Darwin)
  import Darwin
#else
  import Glibc
#endif

/// The lock lives beside the database so recovery can replace the database inode.
public final class DatabaseAccessLease {
  private let descriptor: Int32

  public init(databaseURL: URL) throws {
    let path = databaseURL.path + ".access-lock"
    descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC, S_IRUSR | S_IWUSR)
    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    while flock(descriptor, LOCK_EX) != 0 {
      if errno == EINTR { continue }
      let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      close(descriptor)
      throw error
    }
  }

  deinit {
    flock(descriptor, LOCK_UN)
    close(descriptor)
  }
}
