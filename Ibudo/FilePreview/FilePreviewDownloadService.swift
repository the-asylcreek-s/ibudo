import AppKit
import Foundation
import IbudoAppShell
import IbudoCore
import IbudoStorage
import IbudoTerminalRuntime

/// Downloads the full source of a remote file preview to this Mac.
///
/// The destination is the `downloads.directory` setting when present, otherwise a native save panel.
/// Every failure after the action returns reaches the user through `notify`.
@MainActor
final class FilePreviewDownloadService {
  typealias ReaderFactory = @MainActor () async throws -> SSHFileCopyReader

  private enum Destination {
    case configured(String)
    case chosen(URL)
  }
  private enum Failure: Error {
    case folderMissing(String)
    case notFullPath(String)
    case folderNotPermitted(String)
    case folderReadOnly(String)
  }

  private let config: @MainActor () -> IbudoConfig.Downloads
  private let savePanel: @MainActor (String) async -> URL?
  private let activity: DownloadActivityOwner?
  private let notify: @MainActor (FileDownloadOutcome) async -> Void

  init(
    config: @escaping @MainActor () -> IbudoConfig.Downloads,
    savePanel: @escaping @MainActor (String) async -> URL? = FilePreviewSavePanel.present,
    activity: DownloadActivityOwner?,
    notify: @escaping @MainActor (FileDownloadOutcome) async -> Void
  ) {
    self.config = config
    self.savePanel = savePanel
    self.activity = activity
    self.notify = notify
  }

  /// The one rule for showing the action: remote files always, owner files only when viewing a
  /// forwarded workspace. Files on this Mac are already here.
  static func isAvailable(_ location: FilePreviewLocation, forwarded: Bool) -> Bool {
    location.remote != nil || forwarded
  }

  /// A cancelled save panel ends the task silently.
  @discardableResult
  func download(
    path: String, source: String, context: ActivityEventContext, reader: @escaping ReaderFactory
  ) -> Task<Void, Never> {
    Task { @MainActor in
      let name = (path as NSString).lastPathComponent
      let destination: Destination
      if let directory = config().resolvedDirectory {
        destination = .configured(directory)
      } else {
        guard let url = await savePanel(name) else { return }
        destination = .chosen(url)
      }
      let id = UUID()
      activity?.start(id: id, name: name, source: source, context: context)
      do {
        let (folderURL, chosenName, policy) = try resolve(destination)
        let copyReader = try await reader()
        try Self.checkFolderAccess(folderURL)
        let folder = try SSHLocalCopyFolder.capture(folderURL)
        let result = try await SSHFileDownloadTransfer.copy(
          copyReader, to: folder, name: chosenName, collisionPolicy: policy,
          progress: { [weak activity] bytes in
            await activity?.progress(id: id, bytes: bytes, expected: copyReader.size)
          })
        activity?.finish(id: id, saved: result)
        await notify(.saved(path: result.path))
      } catch {
        let message = Self.message(for: error)
        activity?.fail(id: id, code: Self.code(for: error), message: message)
        if (error as? SSHFileUploadError) != .cancelled {
          await notify(.failed(name: name, message: message))
        }
      }
    }
  }

  private func resolve(_ destination: Destination) throws -> (URL, String?, SSHFileUploadCollisionPolicy) {
    switch destination {
    case .configured(let directory):
      // A relative path would resolve against whatever the process cwd happens to be.
      guard directory.hasPrefix("/") else { throw Failure.notFullPath(directory) }
      let url = URL(
        fileURLWithPath: FileTreeRuntimeStore.canonicalFolderPath(directory), isDirectory: true)
      var isDirectory: ObjCBool = false
      guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
        isDirectory.boolValue
      else { throw Failure.folderMissing(directory) }
      return (url, nil, .keepBoth)
    case .chosen(let url):
      // The save panel already asked the user to confirm replacing an existing file.
      return (url.deletingLastPathComponent(), url.lastPathComponent, .replace)
    }
  }

  /// macOS refuses a protected folder (Downloads, Documents, Desktop) without prompting once the
  /// user has denied it, and choosing that folder in the save panel doesn't lift the denial.
  private static func checkFolderAccess(_ folder: URL) throws {
    let descriptor = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    if descriptor >= 0 {
      close(descriptor)
      // For example the root of a Google Drive folder, which only holds My Drive and the like.
      if access(folder.path, W_OK) != 0 { throw Failure.folderReadOnly(folder.path) }
    } else if errno == EPERM {  // EPERM is the privacy denial; EACCES is ordinary file permission.
      throw Failure.folderNotPermitted(folder.path)
    }
  }

  static func message(for error: Error) -> String {
    if case Failure.folderNotPermitted(let folder) = error {
      let app = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "ibùdó"
      return "\(app) can't access \((folder as NSString).abbreviatingWithTildeInPath). Allow it in "
        + "System Settings › Privacy & Security › Files and Folders."
    }
    if case Failure.folderReadOnly(let folder) = error {
      return "\((folder as NSString).abbreviatingWithTildeInPath) doesn't accept new files. "
        + "Choose a folder inside it, or another folder."
    }
    if case Failure.notFullPath(let directory) = error {
      return "downloads.directory must be a full path, like ~/Downloads (found \(directory))."
    }
    if case Failure.folderMissing(let directory) = error {
      return "The downloads folder \(directory) does not exist. Create it or change "
        + "downloads.directory in config.toml."
    }
    switch error as? SSHFileUploadError {
    case .staleSession, .connectionEnded, .helperUnavailable, .reconnectFailed:
      return "The connection this file was opened from is unavailable. Reconnect its SSH pane, then try again."
    case .sourceUnavailable, .sourceNotRegular:
      return "The file is no longer available on its host."
    case .sourceChanged: return "The file changed while downloading. Try again."
    case .destinationUnavailable, .invalidDestination, .staleDestination:
      return "The destination folder is unavailable."
    case .writeFailed, .checksumMismatch:
      return "Could not write the file. Check disk space and write permission."
    case .idleTimeout: return "The download stopped responding."
    default: return "The file could not be downloaded."
    }
  }

  private static func code(for error: Error) -> String {
    if case Failure.folderMissing = error { return "folder_missing" }
    if case Failure.folderNotPermitted = error { return "folder_not_permitted" }
    if case Failure.folderReadOnly = error { return "folder_read_only" }
    if case Failure.notFullPath = error { return "folder_not_full_path" }
    guard let error = error as? SSHFileUploadError else { return "failed" }
    if case .remote = error { return "remote" }
    return String(describing: error)
  }
}

/// The native save panel, as a sheet on the key window when there is one.
@MainActor
enum FilePreviewSavePanel {
  static func present(suggestedName: String) async -> URL? {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = suggestedName
    panel.canCreateDirectories = true
    NSApp.activate()
    guard let window = NSApp.keyWindowExceptPopup else {
      return panel.runModal() == .OK ? panel.url : nil
    }
    return await withCheckedContinuation { continuation in
      panel.beginSheetModal(for: window) { response in
        continuation.resume(returning: response == .OK ? panel.url : nil)
      }
    }
  }
}
