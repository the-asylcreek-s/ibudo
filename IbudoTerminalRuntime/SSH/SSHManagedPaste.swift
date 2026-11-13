import AppKit
import Foundation
import IbudoCore

extension TerminalRuntimeRegistry {
  /// Called before the legacy image-paste path attempts to capture a GUI-owned connection.
  func captureManagedImagePaste(in pane: PaneContentID, pasteboard: NSPasteboard) -> Bool {
    guard sshRemoteCWDBindings[pane]?.managedResource != nil else { return false }
    let session: SSHCapturedUploadSession
    do { session = try captureUploadSession(pane) } catch { return false }
    let origin = SSHImagePasteOrigin(
      paneContentID: pane, processGeneration: session.processGeneration,
      workspaceTabID: entries[pane]?.workspaceTabID,
      windowID: hostViews[pane]?.window.map { String($0.windowNumber) })
    switch SSHImagePasteClipboard.capture(pasteboard) {
    case .none: return false
    case .unsupported(let metadata):
      imagePasteCoordinator.reject(origin: origin, clipboardMetadata: metadata)
    case .invalidFiles(let metadata, let code):
      imagePasteCoordinator.reject(origin: origin, clipboardMetadata: metadata, code: code)
    case .png(let bytes, let metadata):
      imagePasteCoordinator.enqueue(
        origin: origin, bytes: bytes, clipboardMetadata: metadata,
        upload: { [weak self] bytes, _, _ in
          guard let self else { throw SSHFileUploadError.staleSession }
          return try await self.uploadManagedImage(bytes, session: session)
        },
        isCurrent: { [weak self] in
          guard let self else { return false }
          return (try? self.validateUploadSession(session)) != nil
        }, deliver: { [weak self] path in self?.pasteText(path, to: pane) == .delivered(pane) })
    case .files(let files, let metadata):
      enqueueManagedFilePaste(files, metadata: metadata, origin: origin, session: session)
    }
    return true
  }

  private func uploadManagedImage(_ bytes: Data, session: SSHCapturedUploadSession) async throws
    -> String
  {
    let directory = try await createManagedPasteDirectory(session)
    guard let path = directory.directory else { throw SSHFileUploadError.protocolFailure }
    let reader = SSHFileCopyReader(
      basename: "image.png", size: Int64(bytes.count), validate: {},
      readChunk: { offset, count in
        let start = Int(offset)
        return bytes.subdata(in: start..<min(bytes.count, start + count))
      })
    do {
      let result = try await managedUpload(
        reader, destination: path, session: session,
        collisionPolicy: .keepBoth, progress: { _ in }, finalizing: {})
      _ = await finishManagedPaste(directory, session: session, cleanup: false)
      return result.path
    } catch {
      _ = await finishManagedPaste(directory, session: session, cleanup: true)
      throw error
    }
  }

  private func enqueueManagedFilePaste(
    _ files: [SSHLocalUploadFile],
    metadata: SSHImagePasteClipboardMetadata, origin: SSHImagePasteOrigin,
    session: SSHCapturedUploadSession
  ) {
    var directory: ServerSSHPasteDirectory?
    imagePasteCoordinator.enqueue(
      SSHImagePasteCoordinator.Operation(
        origin: origin, byteCount: files.reduce(0) { $0 + Int($1.size) }, fileCount: files.count,
        clipboardMetadata: metadata,
        upload: { [weak self] _ in
          guard let self else { throw SSHFileUploadError.staleSession }
          let created = try await self.createManagedPasteDirectory(session)
          directory = created
          guard let path = created.directory else { throw SSHFileUploadError.protocolFailure }
          return try await SSHFilePasteTransfer.uploadBatch(
            files, directory: path,
            upload: { try await self.uploadFile($0, destination: path, session: session) },
            validate: { try self.validateUploadSession(session) },
            cleanup: { await self.finishManagedPaste(created, session: session, cleanup: true) })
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
          self?.pasteText(paths, to: origin.paneContentID) == .delivered(origin.paneContentID)
        },
        complete: { [weak self] in
          guard let self, let directory else { return }
          _ = await self.finishManagedPaste(directory, session: session, cleanup: false)
        }))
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
          cleanup ? "ssh.paste.cleanup" : "ssh.paste.release", payload)
        return try JSONDecoder().decode(ServerSSHPasteDirectory.self, from: data).id == directory.id
      } catch { return false }
    }.value
  }
}
