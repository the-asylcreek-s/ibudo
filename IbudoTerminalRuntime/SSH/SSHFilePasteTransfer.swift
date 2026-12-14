import Foundation
import IbudoCore

/// Owns only the private temporary directory created for one paste batch.
struct SSHFilePasteFailure: Error {
  let cause: Error
  let cleanupFailed: Bool
}

enum SSHFilePasteTransfer {
  @MainActor
  static func uploadBatch(_ files: [SSHLocalUploadFile], directory: String,
    upload: (SSHLocalUploadFile) async throws -> SSHFileUploadResult,
    validate: () throws -> Void, cleanup: () async -> Bool) async throws -> [String] {
    do {
      var paths: [String] = []
      for file in files {
        try Task.checkCancellation()
        let result = try await upload(file)
        guard result.outcome == .uploaded, result.path == directory + "/" + result.basename else {
          throw SSHFileUploadError.protocolFailure
        }
        paths.append(result.path)
      }
      try validate()
      return paths
    } catch {
      let cleaned = await cleanup()
      throw SSHFilePasteFailure(cause: error, cleanupFailed: !cleaned)
    }
  }
}
