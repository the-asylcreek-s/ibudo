import Darwin
import Foundation

struct SourceFileSnapshot: Equatable, Sendable {
  let url: URL
  let source: String
  let targetURL: URL
  let revision: Revision

  struct Revision: Equatable, Sendable {
    let data: Data
    let inode: UInt64
    let modified: Date
    let permissions: Int
    let owner: UInt32
    let group: UInt32
    let acl: String
  }
}

/// Reads and atomically replaces a file the person owns, keeping its link, permissions, owner and ACL.
struct SourceFileIO {
  let fileManager: FileManager
  let beforeCommit: (URL) throws -> Void

  func read(from url: URL) throws -> SourceFileSnapshot {
    let target = url.resolvingSymlinksInPath()
    guard fileManager.fileExists(atPath: target.path) else {
      throw ConfigurationSourceEditError.missingFile
    }
    let attributes = try fileManager.attributesOfItem(atPath: target.path)
    guard attributes[.type] as? FileAttributeType == .typeRegular else {
      throw ConfigurationSourceEditError.invalidSource
    }
    let data = try Data(contentsOf: target)
    guard let source = String(data: data, encoding: .utf8) else {
      throw ConfigurationSourceEditError.invalidSource
    }
    return SourceFileSnapshot(
      url: url, source: source, targetURL: target,
      revision: .init(
        data: data, inode: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0,
        modified: attributes[.modificationDate] as? Date ?? .distantPast,
        permissions: (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0,
        owner: (attributes[.ownerAccountID] as? NSNumber)?.uint32Value ?? 0,
        group: (attributes[.groupOwnerAccountID] as? NSNumber)?.uint32Value ?? 0,
        acl: try accessControlList(at: target)))
  }

  /// Writes only if the file is still the one `expected` was read from.
  func write(_ candidate: String, expected: SourceFileSnapshot) throws -> SourceFileSnapshot {
    try checkRevision(expected)
    if candidate == expected.source { return expected }
    let target = expected.targetURL
    let directory = target.deletingLastPathComponent()
    guard expected.revision.permissions & 0o222 != 0,
      fileManager.isWritableFile(atPath: target.path),
      fileManager.isWritableFile(atPath: directory.path)
    else { throw ConfigurationSourceEditError.notWritable(target) }
    let temporary = directory.appendingPathComponent(".ibudo-\(UUID().uuidString)")
    defer { try? fileManager.removeItem(at: temporary) }
    guard
      copyfile(target.path, temporary.path, nil, copyfile_flags_t(COPYFILE_ALL | COPYFILE_EXCL))
        == 0
    else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    let handle = try FileHandle(forWritingTo: temporary)
    do {
      try handle.truncate(atOffset: 0)
      try handle.write(contentsOf: Data(candidate.utf8))
      try handle.close()
    } catch {
      try? handle.close()
      throw error
    }
    let metadata = try read(from: temporary).revision
    guard metadata.permissions == expected.revision.permissions,
      metadata.owner == expected.revision.owner, metadata.group == expected.revision.group,
      metadata.acl == expected.revision.acl
    else { throw ConfigurationSourceEditError.notWritable(target) }
    try beforeCommit(temporary)
    try checkRevision(expected)
    guard rename(temporary.path, target.path) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    return try read(from: expected.url)
  }

  private func accessControlList(at url: URL) throws -> String {
    guard let acl = acl_get_file(url.path, ACL_TYPE_EXTENDED) else {
      // macOS reports ENOENT when an existing file has no extended ACL.
      if errno == ENOENT, fileManager.fileExists(atPath: url.path) { return "" }
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    defer { acl_free(UnsafeMutableRawPointer(acl)) }
    guard let text = acl_to_text(acl, nil) else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    defer { acl_free(text) }
    return String(cString: text)
  }

  func checkRevision(_ expected: SourceFileSnapshot) throws {
    guard let current = try? read(from: expected.url),
      current.targetURL == expected.targetURL, current.revision == expected.revision
    else { throw ConfigurationSourceEditError.revisionChanged }
  }
}
