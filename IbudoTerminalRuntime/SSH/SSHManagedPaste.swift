import AppKit
import Foundation
import IbudoCore

extension TerminalRuntimeRegistry {
  /// Called before the legacy image-paste path attempts to capture a GUI-owned connection.
  /// `onFailure` tells a viewer that has no paste activity or notifications that the paste failed.
  /// A viewer also passes `onAbandoned`, to hear about a paste that ended without an error.
  func captureManagedImagePaste(
    in pane: PaneContentID, pasteboard: NSPasteboard,
    onFailure: @escaping @MainActor (String) -> Void = { _ in },
    onAbandoned: (@MainActor (Bool) -> Void)? = nil
  ) -> Bool {
    guard sshRemoteCWDBindings[pane]?.managedResource != nil else { return false }
    let session: SSHCapturedUploadSession
    do { session = try captureUploadSession(pane) } catch { return false }
    let origin = SSHImagePasteOrigin(
      paneContentID: pane, processGeneration: session.processGeneration,
      workspaceTabID: entries[pane]?.workspaceTabID,
      windowID: hostViews[pane]?.window.map { String($0.windowNumber) })
    switch SSHImagePasteClipboard.capture(
      pasteboard, canCapture: imagePasteCoordinator.canCapture(in: pane))
    {
    case .none: return false
    case .unsupported(let metadata):
      imagePasteCoordinator.reject(origin: origin, clipboardMetadata: metadata)
      onFailure(SSHImagePasteError.unsupportedImage.rawValue)
    case .invalidImage(let metadata, let error):
      imagePasteCoordinator.reject(origin: origin, clipboardMetadata: metadata, code: error.rawValue)
      onFailure(error.rawValue)
    case .invalidFiles(let metadata, let code):
      imagePasteCoordinator.reject(origin: origin, clipboardMetadata: metadata, code: code)
      onFailure(code)
    case .image(let image):
      enqueueManagedPaste(
        origin: origin, metadata: image.metadata, session: session, byteCount: image.bytes.count, fileCount: 1,
        onFailure: onFailure, onAbandoned: onAbandoned
      ) { registry, stage, progress in
        let bytes = try await image.pngData {
          (try? registry.validateUploadSession(session)) != nil
        }
        let (directory, path) = try await stage()
        return [try await registry.uploadManagedImage(
          bytes, directory: directory, path: path, session: session, progress: progress)]
      }
    case .files(let files, let metadata):
      enqueueManagedPaste(
        origin: origin, metadata: metadata, session: session,
        byteCount: files.reduce(0) { $0 + Int($1.size) }, fileCount: files.count, onFailure: onFailure,
        onAbandoned: onAbandoned
      ) { registry, stage, progress in
        let (directory, path) = try await stage()
        let total = files.reduce(Int64(0)) { $0 + $1.size }
        var completed: Int64 = 0
        return try await SSHFilePasteTransfer.uploadBatch(
          files, directory: path,
          upload: { file in
            let base = completed
            let result = try await registry.uploadFile(
              file, destination: path, session: session, progress: { await progress(base + $0, total) })
            completed += file.size
            return result
          },
          validate: { try registry.validateUploadSession(session) },
          cleanup: { await registry.finishManagedPaste(directory, session: session, cleanup: true) })
      }
    }
    return true
  }

  private func uploadManagedImage(
    _ bytes: Data, directory: ServerSSHPasteDirectory, path: String, session: SSHCapturedUploadSession,
    progress: @escaping SSHImagePasteCoordinator.Progress
  ) async throws -> String {
    let reader = SSHFileCopyReader(
      basename: "image.png", size: Int64(bytes.count), chunkSize: SSHFileCopyReader.maximumChunkSize,
      validate: {},
      readChunk: { offset, count in
        let start = Int(offset)
        return bytes.subdata(in: start..<min(bytes.count, start + count))
      })
    do {
      let result = try await managedUpload(
        reader, destination: path, session: session,
        collisionPolicy: .keepBoth, progress: { await progress($0, Int64(bytes.count)) },
        finalizing: {})
      return result.path
    } catch {
      let cleaned = await finishManagedPaste(directory, session: session, cleanup: true)
      throw SSHFilePasteFailure(cause: error, cleanupFailed: !cleaned)
    }
  }

  private func enqueueManagedPaste(
    origin: SSHImagePasteOrigin, metadata: SSHImagePasteClipboardMetadata,
    session: SSHCapturedUploadSession, byteCount: Int, fileCount: Int,
    onFailure: @escaping @MainActor (String) -> Void,
    onAbandoned: (@MainActor (Bool) -> Void)?,
    upload: @escaping @MainActor (
      TerminalRuntimeRegistry, @MainActor () async throws -> (ServerSSHPasteDirectory, String),
      @escaping SSHImagePasteCoordinator.Progress
    ) async throws -> [String]
  ) {
    var directory: ServerSSHPasteDirectory?
    imagePasteCoordinator.enqueue(
      SSHImagePasteCoordinator.Operation(
        origin: origin, byteCount: byteCount, fileCount: fileCount,
        clipboardMetadata: metadata,
        upload: { [weak self] _, progress in
          guard let self else { throw SSHFileUploadError.staleSession }
          return try await upload(self, {
            let created = try await self.createManagedPasteDirectory(session)
            directory = created
            guard let path = created.directory else { throw SSHFileUploadError.protocolFailure }
            return (created, path)
          }, progress)
        },
        cleanup: { [weak self] _ in
          guard let self, let directory else { return false }
          return await self.finishManagedPaste(directory, session: session, cleanup: true)
        },
        isCurrent: { [weak self] in
          guard let self else { return false }
          return (try? self.validateUploadSession(session)) != nil
        },
        deliver: { [weak self] paths in
          self?.pasteText(paths, to: origin.paneContentID).didDeliver == true
        },
        complete: { [weak self] in
          guard let self, let directory else { return }
          _ = await self.finishManagedPaste(directory, session: session, cleanup: false)
        }, stagedBatch: true, onFailure: onFailure, onAbandoned: onAbandoned))
  }

  private func createManagedPasteDirectory(_ session: SSHCapturedUploadSession) async throws
    -> ServerSSHPasteDirectory
  {
    let value = try JSONDecoder().decode(
      ServerSSHPasteDirectory.self,
      from: await managedTransferRequest("ssh.paste.create", session: session))
    guard UUID(uuidString: value.id) != nil, let path = value.directory,
      path.range(
        of: "\\A/tmp/ibudo-paste-" + NSRegularExpression.escapedPattern(for: value.id)
          + "-[A-Za-z0-9]{10}\\z", options: .regularExpression) != nil
    else { throw SSHFileUploadError.protocolFailure }
    return value
  }

  private func finishManagedPaste(
    _ directory: ServerSSHPasteDirectory,
    session: SSHCapturedUploadSession, cleanup: Bool
  ) async -> Bool {
    guard let resource = session.managedResource, let managedSSHTransferRequest else {
      return false
    }
    var request = ServerSSHUploadRequest(resource: resource, sessionID: session.sessionID)
    request.id = directory.id
    guard let payload = try? JSONEncoder().encode(request) else { return false }
    // Cleanup keeps the captured identity even after the pane is detached or invalidated.
    return await Task.detached {
      do {
        let data = try await managedSSHTransferRequest(
          resource, session.sessionID,
          cleanup ? "ssh.paste.cleanup" : "ssh.paste.release", payload, nil)
        return try JSONDecoder().decode(ServerSSHPasteDirectory.self, from: data).id == directory.id
      } catch { return false }
    }.value
  }
}
