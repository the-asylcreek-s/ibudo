import Darwin
import Foundation
import IbudoCore

/// Pins the parent chain and leaf without following symlinks. The final check bounds stale-write
/// protection; an external editor can still race the final check and rename.
final class GitConflictLocalFile: @unchecked Sendable {
  let directories: [Int32]
  let descriptor: Int32
  let name: String
  let relativePath: String
  let identity: Data
  let metadata: stat
  let directoryIdentity: String
  let extendedAttributes: [String: Data]
  let data: Data
  var parent: Int32 { directories.last! }

  init(root: String, path: String) throws {
    guard RepositoryRelativePath(rawValue: path) != nil, root.hasPrefix("/") else {
      throw GitConflictServiceError.unsupported("Invalid repository-relative path.")
    }
    var directories: [Int32] = []
    var descriptor: Int32 = -1
    do {
      var current = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
      guard current >= 0 else { throw Self.failure() }
      directories.append(current)
      let components = try Self.physicalPath(root).split(separator: "/").map(String.init) + path.split(separator: "/").dropLast().map(String.init)
      for component in components {
        guard component != ".", component != ".." else { throw Self.failure() }
        current = openat(current, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard current >= 0 else { throw Self.failure() }
        directories.append(current)
      }
      let name = String(path.split(separator: "/").last!)
      descriptor = openat(current, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
      guard descriptor >= 0 else { throw Self.failure() }
      var info = stat()
      guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
        info.st_nlink == 1, info.st_uid == getuid(), info.st_flags == 0,
        info.st_mode & 0o222 != 0, info.st_mode & 0o7000 == 0,
        info.st_size <= GitConflictFileCapture.byteLimit else {
        throw GitConflictServiceError.unsupported("Resolve this file in an editor. Only writable regular text files up to 4 MiB, without hard links or special permissions, are supported.")
      }
      let attributes = try Self.attributes(descriptor)
      if let acl = acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) {
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        guard acl_get_entry(acl, Int32(ACL_FIRST_ENTRY.rawValue), &entry) != 0 else {
          throw GitConflictServiceError.unsupported("This file has an access control list. Resolve it in an editor to preserve its permissions.")
        }
      }
      let data = try Self.read(descriptor)
      var after = stat()
      guard fstat(descriptor, &after) == 0, Self.signature(info) == Self.signature(after) else {
        throw GitConflictServiceError.staleSnapshot
      }
      self.directories = directories
      self.descriptor = descriptor
      self.name = name
      self.relativePath = path
      self.metadata = info
      self.data = data
      self.extendedAttributes = attributes
      self.directoryIdentity = try directories.map { fd -> String in
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw Self.failure() }
        return "\(info.st_dev):\(info.st_ino)"
      }.joined(separator: "/")
      self.identity = try Self.identity(directory: directoryIdentity, metadata: info, attributes: attributes)
    } catch {
      if descriptor >= 0 { close(descriptor) }
      directories.forEach { close($0) }
      throw error
    }
  }

  deinit {
    close(descriptor)
    directories.forEach { close($0) }
  }

  func validate() throws {
    var info = stat()
    guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
      Self.signature(info) == Self.signature(metadata), try Self.read(descriptor) == data,
      try Self.attributes(descriptor) == extendedAttributes else {
      throw GitConflictServiceError.staleSnapshot
    }
  }

  func replace(with replacement: Data, recoveryDirectory: String, validateContext: () async throws -> Void) async throws -> Data {
    let temporary = ".ibudo-conflict-" + UUID().uuidString
    let recovery = UUID().uuidString
    let recoveryParent = try Self.openRecoveryDirectory(recoveryDirectory)
    defer { close(recoveryParent) }
    let temporaryFD = openat(parent, temporary, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard temporaryFD >= 0 else { throw Self.failure() }
    defer { close(temporaryFD); unlinkat(parent, temporary, 0) }
    try Self.write(replacement, to: temporaryFD)
    for (name, value) in extendedAttributes {
      let result = value.withUnsafeBytes { fsetxattr(temporaryFD, name, $0.baseAddress, $0.count, 0, 0) }
      guard result == 0 else { throw Self.failure() }
    }
    let temporaryAttributes = try Self.attributes(temporaryFD)
    guard Self.preservesAttributes(extendedAttributes, in: temporaryAttributes) else { throw Self.failure() }
    guard fchown(temporaryFD, metadata.st_uid, metadata.st_gid) == 0,
      fchmod(temporaryFD, metadata.st_mode & 0o777) == 0, fsync(temporaryFD) == 0 else { throw Self.failure() }
    let recoveryFD = openat(recoveryParent, recovery, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard recoveryFD >= 0 else { throw Self.failure() }
    do {
      try Self.write(data, to: recoveryFD)
      guard fsync(recoveryFD) == 0 else { throw Self.failure() }
      let manifestFD = openat(recoveryParent, recovery + ".path", O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
      guard manifestFD >= 0 else { throw Self.failure() }
      defer { close(manifestFD) }
      try Self.write(Data(relativePath.utf8), to: manifestFD)
      guard fsync(manifestFD) == 0, fsync(recoveryParent) == 0 else { throw Self.failure() }
    } catch {
      close(recoveryFD)
      unlinkat(recoveryParent, recovery, 0)
      throw error
    }
    close(recoveryFD)
    // Keep the checked prewrite bytes as a private recovery copy, even when the final check refuses.
    try await validateContext()
    try validate()
    guard renameat(parent, temporary, parent, name) == 0 else { throw Self.failure() }
    guard fsync(parent) == 0 else { throw GitConflictServiceError.outcomeUncertain }
    var published = stat()
    guard fstat(temporaryFD, &published) == 0 else { throw GitConflictServiceError.outcomeUncertain }
    return try Self.identity(directory: directoryIdentity, metadata: published, attributes: temporaryAttributes)
  }

  private static func openRecoveryDirectory(_ gitDirectory: String) throws -> Int32 {
    var current = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard current >= 0 else { throw failure() }
    for component in try physicalPath(gitDirectory).split(separator: "/") {
      let next = openat(current, String(component), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      close(current)
      guard next >= 0 else { throw failure() }
      current = next
    }
    defer { close(current) }
    guard mkdirat(current, "ibudo-conflict-recovery", 0o700) == 0 || errno == EEXIST else { throw failure() }
    let recovery = openat(current, "ibudo-conflict-recovery", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard recovery >= 0 else { throw failure() }
    var info = stat()
    guard fstat(recovery, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o777 == 0o700 else {
      close(recovery)
      throw failure()
    }
    return recovery
  }

  static func directoryIdentity(_ path: String) throws -> String {
    let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw failure() }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0 else { throw failure() }
    return "\(path):\(info.st_dev):\(info.st_ino)"
  }

  private static func signature(_ value: stat) -> String {
    "\(value.st_dev):\(value.st_ino):\(value.st_mode):\(value.st_uid):\(value.st_gid):\(value.st_nlink):\(value.st_size):\(value.st_mtimespec.tv_sec):\(value.st_mtimespec.tv_nsec):\(value.st_ctimespec.tv_sec):\(value.st_ctimespec.tv_nsec):\(value.st_flags)"
  }

  private static func read(_ fd: Int32) throws -> Data {
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 32 * 1024)
    while true {
      let count = pread(fd, &buffer, buffer.count, off_t(data.count))
      guard count >= 0 else { throw failure() }
      if count == 0 { return data }
      guard data.count + count <= GitConflictFileCapture.byteLimit else {
        throw GitConflictServiceError.unsupported("This file exceeds the 4 MiB conflict editor limit.")
      }
      data.append(contentsOf: buffer.prefix(count))
    }
  }

  private static func write(_ data: Data, to fd: Int32) throws {
    try data.withUnsafeBytes { buffer in
      var offset = 0
      while offset < buffer.count {
        let count = Darwin.write(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
        guard count > 0 else { throw failure() }
        offset += count
      }
    }
  }

  private static func attributes(_ fd: Int32) throws -> [String: Data] {
    let size = flistxattr(fd, nil, 0, 0)
    guard size >= 0, size <= 65_536 else { throw failure() }
    if size == 0 { return [:] }
    var names = [CChar](repeating: 0, count: size)
    guard flistxattr(fd, &names, size, 0) == size else { throw failure() }
    var result: [String: Data] = [:]
    var total = 0
    for bytes in names.split(separator: 0) {
      let name = String(decoding: bytes.map { UInt8(bitPattern: $0) }, as: UTF8.self)
      let count = fgetxattr(fd, name, nil, 0, 0, 0)
      guard count >= 0, count <= 1_048_576 - total else {
        throw GitConflictServiceError.unsupported("This file has unsupported extended metadata. Resolve it in an editor.")
      }
      var value = Data(count: count)
      let read = value.withUnsafeMutableBytes { fgetxattr(fd, name, $0.baseAddress, $0.count, 0, 0) }
      guard read == count else { throw failure() }
      result[name] = value
      total += count
    }
    return result
  }

  private static func identity(directory: String, metadata: stat, attributes: [String: Data]) throws -> Data {
    var result = Data((directory + "\n" + signature(metadata) + "\n").utf8)
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    result.append(try encoder.encode(attributes))
    return result
  }

  private static func physicalPath(_ path: String) throws -> String {
    guard let resolved = realpath(path, nil) else { throw failure() }
    defer { free(resolved) }
    return String(cString: resolved)
  }

  static func preservesAttributes(_ source: [String: Data], in replacement: [String: Data]) -> Bool {
    // LaunchServices can add a system-managed access-control attribute to newly created files.
    // Keep it, while requiring every captured attribute to survive unchanged.
    source.allSatisfy { replacement[$0.key] == $0.value }
      && replacement.keys.allSatisfy { source[$0] != nil || $0 == "com.apple.macl" }
  }

  private static func failure() -> GitConflictServiceError {
    .unavailable("The file could not be safely opened or replaced. Check its path and permissions, then refresh.")
  }
}
