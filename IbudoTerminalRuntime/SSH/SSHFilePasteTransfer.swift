import Foundation
import IbudoCore

/// Owns only the private temporary directory created for one paste batch.
struct SSHFilePasteFailure: Error {
  let cause: Error
  let cleanupFailed: Bool
}

enum SSHFilePasteTransfer {
  static let createScript = #"""
    set -eu
    umask 077
    dir=
    cleanup() { [ -z "$dir" ] || rm -rf -- "$dir"; }
    trap cleanup EXIT
    trap 'exit 130' HUP INT TERM
    dir=$(mktemp -d "/tmp/ibudo-paste-$1-XXXXXXXXXX")
    chmod 700 "$dir"
    printf '%s\n' "$dir"
    dir=
    """#

  static func acknowledgedDirectory(_ data: Data, timestamp: String) throws -> String {
    guard data.count < 256, let value = String(data: data, encoding: .utf8),
      value.range(of: "\\A/tmp/ibudo-paste-" + NSRegularExpression.escapedPattern(for: timestamp)
        + "-[A-Za-z0-9]{10}\\n\\z", options: .regularExpression) != nil
    else { throw SSHImagePasteError.invalidAcknowledgement }
    return String(value.dropLast())
  }

  static func create(origin: SSHImagePasteOrigin, connection: SSHOwnedConnection,
    environment: [String: String], timestamp: String) async throws -> String {
    let command = "sh -c \(SSHImagePasteTransfer.quote(createScript)) sh \(SSHImagePasteTransfer.quote(timestamp))"
    let result = try await SSHCapabilityProcessAdapter().run(connection.imagePasteDestination(
      paneContentID: origin.paneContentID, environment: environment, command: command))
    let directory = try acknowledgedDirectory(result.stdout, timestamp: timestamp)
    guard result.exitCode == 0, !result.timedOut, !result.cancelled, !result.stdoutTruncated,
      !Task.isCancelled else {
      _ = await cleanup(directory, origin: origin, connection: connection, environment: environment)
      throw SSHImagePasteError.uploadFailed
    }
    return directory
  }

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

  static func cleanup(_ directory: String, origin: SSHImagePasteOrigin,
    connection: SSHOwnedConnection, environment: [String: String]) async -> Bool {
    guard directory.range(of: #"\A/tmp/ibudo-paste-[0-9]{8}-[0-9]{6}-[A-Za-z0-9]{10}\z"#,
      options: .regularExpression) != nil else { return false }
    // Cancellation must not prevent the best-effort removal of this operation's directory.
    return await Task.detached {
      guard let result = try? await SSHCapabilityProcessAdapter().run(connection.imagePasteDestination(
        paneContentID: origin.paneContentID, environment: environment,
        command: "rm -rf -- \(SSHImagePasteTransfer.quote(directory))")) else { return false }
      return result.exitCode == 0 && !result.timedOut && !result.cancelled
    }.value
  }
}

extension TerminalRuntimeRegistry {
  func enqueueFilePaste(_ files: [SSHLocalUploadFile], metadata: SSHImagePasteClipboardMetadata,
    origin: SSHImagePasteOrigin, connection: SSHOwnedConnection, environment: [String: String]) {
    let session: SSHCapturedUploadSession
    do { session = try captureUploadSession(origin.paneContentID) }
    catch {
      imagePasteCoordinator.reject(origin: origin, clipboardMetadata: metadata,
        code: SSHImagePasteTransfer.diagnosticCode(error))
      return
    }
    imagePasteCoordinator.enqueueFiles(origin: origin, files: files, clipboardMetadata: metadata,
      upload: { [weak self] timestamp in
        guard let self else { throw SSHFileUploadError.staleSession }
        try self.validateUploadSession(session)
        let directory = try await SSHFilePasteTransfer.create(origin: origin, connection: connection,
          environment: environment, timestamp: timestamp)
        return try await SSHFilePasteTransfer.uploadBatch(files, directory: directory,
          upload: { file in
            try await self.uploadFile(file, destination: directory, session: session,
              collisionPolicy: .keepBoth)
          }, validate: { try self.validateUploadSession(session) }, cleanup: {
            await SSHFilePasteTransfer.cleanup(directory, origin: origin, connection: connection,
              environment: environment)
          })
      }, cleanup: { paths in
        guard let first = paths.first else { return true }
        return await SSHFilePasteTransfer.cleanup((first as NSString).deletingLastPathComponent,
          origin: origin, connection: connection, environment: environment)
      }, isCurrent: { [weak self] in
        guard let self else { return false }
        return (try? self.validateUploadSession(session)) != nil
      }, deliver: { [weak self] paths in
        self?.pasteText(paths, to: origin.paneContentID) == .delivered(origin.paneContentID)
      })
  }
}
