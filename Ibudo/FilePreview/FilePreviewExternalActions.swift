import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices

@MainActor
struct FilePreviewExternalActions {
  private static let viewerPathUnavailable = ActionUnavailable(
    reason: "This action requires a local file.",
    diagnosticCode: "remote_preview_local_action_unavailable")
  private let allowsViewerPaths: Bool
  private let serverFiles: ServerFilesService?
  private let modelLookup: (PaneContentID) -> FilePreviewRuntimeModel?
  private let copyToPasteboard: (String) -> Bool
  private let revealInFinder: (URL) -> Bool
  private let openExternally: (URL) -> Bool
  private let pathIsAllowed: (LocalFileLocation) -> Bool

  init(
    modelLookup: @escaping (PaneContentID) -> FilePreviewRuntimeModel?,
    serverFiles: ServerFilesService? = nil,
    allowsViewerPaths: Bool = true,
    copyToPasteboard: @escaping (String) -> Bool = { value in
      NSPasteboard.general.clearContents()
      return NSPasteboard.general.setString(value, forType: .string)
    },
    revealInFinder: @escaping (URL) -> Bool = { url in
      NSWorkspace.shared.activateFileViewerSelecting([url])
      return true
    },
    openExternally: @escaping (URL) -> Bool = { url in
      NSWorkspace.shared.open(url)
    },
    pathIsAllowed: @escaping (LocalFileLocation) -> Bool = LocalFilePreviewPathValidator()
      .resolvedPathIsContained
  ) {
    self.serverFiles = serverFiles
    self.allowsViewerPaths = allowsViewerPaths
    self.modelLookup = modelLookup
    self.copyToPasteboard = copyToPasteboard
    self.revealInFinder = revealInFinder
    self.openExternally = openExternally
    self.pathIsAllowed = pathIsAllowed
  }

  func copyPath(_ target: FilePreviewPaneActionTarget) -> FilePreviewActionResult {
    guard let model = model(for: target) else {
      return failed(target, "File preview model is not available.", "file_preview_model_missing")
    }
    guard copyToPasteboard(model.context.location.path) else {
      return failed(target, "File preview path could not be copied.", "file_preview_copy_failed")
    }
    return .succeeded
  }

  func copySelectionAvailability(_ target: FilePreviewPaneActionTarget) -> ActionAvailability {
    guard let model = model(for: target), model.selectedText != nil else {
      return .unavailable(
        ActionUnavailable(
          reason: "No file preview selection is available.",
          diagnosticCode: "file_preview_selection_missing"
        ))
    }
    return .available
  }

  func copySelection(_ target: FilePreviewPaneActionTarget) -> FilePreviewActionResult {
    guard let model = model(for: target) else {
      return failed(target, "File preview model is not available.", "file_preview_model_missing")
    }
    guard let selectedText = model.selectedText else {
      return failed(
        target, "No file preview selection is available.", "file_preview_selection_missing")
    }
    guard copyToPasteboard(selectedText) else {
      return failed(
        target, "File preview selection could not be copied.", "file_preview_copy_failed")
    }
    return .succeeded
  }

  func localActionAvailability(_ target: FilePreviewPaneActionTarget) -> ActionAvailability {
    guard allowsViewerPaths, model(for: target)?.context.location.local != nil else {
      return .unavailable(Self.viewerPathUnavailable)
    }
    return .available
  }

  func reveal(_ target: FilePreviewPaneActionTarget) -> FilePreviewActionResult {
    guard allowsViewerPaths else { return .unavailable(Self.viewerPathUnavailable) }
    guard let model = model(for: target) else {
      return failed(target, "File preview model is not available.", "file_preview_model_missing")
    }
    guard let location = model.context.location.local else {
      return .unavailable(Self.viewerPathUnavailable)
    }
    if let serverFiles {
      return performServerAction(
        target, location: location, service: serverFiles,
        open: false)
    }
    guard pathIsAllowed(location) else {
      return failed(
        target, "File preview path is outside its root.", "file_preview_path_outside_root")
    }
    guard revealInFinder(URL(fileURLWithPath: model.context.location.path)) else {
      return failed(
        target, "File preview path could not be revealed.", "file_preview_reveal_failed")
    }
    return .succeeded
  }

  func open(_ target: FilePreviewPaneActionTarget) -> FilePreviewActionResult {
    guard allowsViewerPaths else { return .unavailable(Self.viewerPathUnavailable) }
    guard let model = model(for: target) else {
      return failed(target, "File preview model is not available.", "file_preview_model_missing")
    }
    guard let location = model.context.location.local else {
      return .unavailable(Self.viewerPathUnavailable)
    }
    if let serverFiles {
      return performServerAction(target, location: location, service: serverFiles, open: true)
    }
    guard pathIsAllowed(location) else {
      return failed(
        target, "File preview path is outside its root.", "file_preview_path_outside_root")
    }
    guard openExternally(URL(fileURLWithPath: model.context.location.path)) else {
      return failed(target, "File preview path could not be opened.", "file_preview_open_failed")
    }
    return .succeeded
  }

  private func performServerAction(
    _ target: FilePreviewPaneActionTarget, location: LocalFileLocation,
    service: ServerFilesService, open: Bool
  ) -> FilePreviewActionResult {
    Task { @MainActor in
      do {
        let owner = try await service.identity()
        _ = try await service.stat(
          root: location.rootPath ?? "/", path: location.path, identity: owner)
        guard model(for: target)?.context.location.local == location else { return }
        let url = URL(fileURLWithPath: location.path)
        _ = open ? openExternally(url) : revealInFinder(url)
      } catch {
        // The action already reported success, so the pane shows what became of the file.
        guard let model = model(for: target), model.context.location.local == location else {
          return
        }
        await model.refresh()
      }
    }
    return .succeeded
  }

  private func model(for target: FilePreviewPaneActionTarget) -> FilePreviewRuntimeModel? {
    modelLookup(PaneContentID(target.paneID))
  }

  private func failed(
    _ target: FilePreviewPaneActionTarget,
    _ message: String,
    _ diagnosticCode: String
  ) -> FilePreviewActionResult {
    .failed(
      ActionDispatchFailure(
        message: message,
        diagnostic: ActionDispatchDiagnostic(
          actionID: target.actionID,
          domain: .fileTree,
          severity: .error,
          recovery: .needsUserAction,
          message: message,
          diagnosticCode: diagnosticCode
        )
      ))
  }
}
