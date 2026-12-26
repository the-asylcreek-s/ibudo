import Foundation
import IbudoCore

/// The local destination consumes one bounded read before requesting another.
public enum SSHFileDownloadTransfer {
  public static func copy(
    _ source: SSHFileCopyReader, to folder: SSHLocalCopyFolder,
    name: String? = nil,
    collisionPolicy: SSHFileUploadCollisionPolicy = .keepBoth,
    attributesOf original: SSHLocalUploadFile? = nil,
    idleTimeout: Duration = .seconds(30),
    progress: @escaping @Sendable (Int64) async -> Void = { _ in },
    finalizing: @escaping @Sendable () async -> Void = {}
  ) async throws -> SSHFileUploadResult {
    let state = UploadProgressClock()
    // `name` replaces the source's basename, e.g. the name chosen in a save panel.
    let destinationName = name ?? source.basename
    do {
      return try await withThrowingTaskGroup(of: SSHFileUploadResult.self) { group in
        group.addTask {
          guard SSHFileUploadTransfer.validBasename(destinationName) else {
            throw SSHFileUploadError.invalidDestination
          }
          try await source.validate()
          let writer = try SSHLocalCopyWriter(folder: folder, executable: source.isExecutable)
          var offset: Int64 = 0
          while offset < source.size {
            try Task.checkCancellation()
            try folder.validate()
            let data = try await source.read(
              offset: offset, maxBytes: min(source.chunkSize, source.share()))
            state.touch()
            try Task.checkCancellation()
            try writer.write(data)
            offset += Int64(data.count)
            state.touch()
            await progress(offset)
          }
          try writer.verify(expectedSize: source.size)
          state.touch()
          await finalizing()
          try await source.validate()
          try Task.checkCancellation()
          return try writer.publish(
            name: destinationName, policy: collisionPolicy, attributesOf: original)
        }
        group.addTask {
          while true {
            try await Task.sleep(for: .milliseconds(25))
            try folder.validate()
            if state.expired(idle: idleTimeout, finalization: idleTimeout) {
              throw SSHFileUploadError.idleTimeout
            }
          }
        }
        defer { group.cancelAll() }
        return try await group.next()!
      }
    } catch {
      if Task.isCancelled || error is CancellationError { throw SSHFileUploadError.cancelled }
      throw error
    }
  }
}
