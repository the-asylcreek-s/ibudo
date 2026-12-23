import Foundation

/// One temp directory per preview model. Every load stages its bytes in a private file and a commit
/// renames it over `preview.<ext>`, so the URL stays stable across refreshes and a reader that already
/// opened the old file keeps reading old bytes until it reopens.
public final class FilePreviewScratch: @unchecked Sendable {
  private let lock = NSLock()
  private var directory: URL?
  private var lease: FilePreviewResourceLease?
  private var latestTicket = 0
  private var committedTicket = 0
  private var openStages = 0

  public init() {}

  /// A load's place in request order. Taken when the load begins, so a slower older load that stages
  /// last cannot supersede a newer one.
  public struct Ticket: Sendable {
    fileprivate let scratch: FilePreviewScratch
    fileprivate let number: Int

    public func stage(root: URL, pathExtension: String) throws -> Staged {
      try scratch.stage(root: root, pathExtension: pathExtension, ticket: number)
    }
  }

  public func issueTicket() -> Ticket {
    lock.lock()
    defer { lock.unlock() }
    latestTicket += 1
    return Ticket(scratch: self, number: latestTicket)
  }

  private func stage(root: URL, pathExtension: String, ticket: Int) throws -> Staged {
    lock.lock()
    defer { lock.unlock() }
    let directory = try ensureDirectory(root: root)
    var url = directory.appendingPathComponent(UUID().uuidString)
    if !pathExtension.isEmpty { url.appendPathExtension(pathExtension) }
    guard
      FileManager.default.createFile(
        atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
    else {
      removeDirectoryIfUnused()
      throw CocoaError(.fileWriteUnknown)
    }
    openStages += 1
    return Staged(scratch: self, url: url, ticket: ticket, pathExtension: pathExtension)
  }

  /// A file being written. Dropping it without `commit()` deletes it.
  public final class Staged {
    public let url: URL
    fileprivate let scratch: FilePreviewScratch
    fileprivate let ticket: Int
    fileprivate let pathExtension: String
    fileprivate var isFinished = false

    fileprivate init(scratch: FilePreviewScratch, url: URL, ticket: Int, pathExtension: String) {
      self.scratch = scratch
      self.url = url
      self.ticket = ticket
      self.pathExtension = pathExtension
    }

    deinit { scratch.finish(self, committing: false) }

    /// Throws `CancellationError` when a newer ticket has already committed.
    public func commit() throws -> FilePreviewResourceLease {
      try scratch.commit(self)
    }
  }

  private func commit(_ staged: Staged) throws -> FilePreviewResourceLease {
    lock.lock()
    defer { lock.unlock() }
    guard !staged.isFinished, let directory else { throw CancellationError() }
    guard staged.ticket >= committedTicket else {
      finishLocked(staged, committing: false)
      throw CancellationError()
    }
    var destination = directory.appendingPathComponent("preview")
    if !staged.pathExtension.isEmpty { destination.appendPathExtension(staged.pathExtension) }
    guard rename(staged.url.path, destination.path) == 0 else {
      let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      finishLocked(staged, committing: false)
      throw error
    }
    committedTicket = staged.ticket
    finishLocked(staged, committing: true)
    if let lease { return lease }
    let created = FilePreviewResourceLease(url: destination) {
      try? FileManager.default.removeItem(at: directory)
    }
    lease = created
    return created
  }

  fileprivate func finish(_ staged: Staged, committing: Bool) {
    lock.lock()
    defer { lock.unlock() }
    finishLocked(staged, committing: committing)
  }

  private func finishLocked(_ staged: Staged, committing: Bool) {
    guard !staged.isFinished else { return }
    staged.isFinished = true
    openStages -= 1
    guard !committing else { return }
    try? FileManager.default.removeItem(at: staged.url)
    removeDirectoryIfUnused()
  }

  private func ensureDirectory(root: URL) throws -> URL {
    if let directory { return directory }
    let created = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(
      at: created, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    directory = created
    return created
  }

  /// Without a committed file there is nothing for a lease to clean up, so the directory goes now.
  private func removeDirectoryIfUnused() {
    guard lease == nil, openStages == 0, let directory else { return }
    try? FileManager.default.removeItem(at: directory)
    self.directory = nil
  }
}
