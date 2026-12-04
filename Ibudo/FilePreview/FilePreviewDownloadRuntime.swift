import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoStorage

extension IbudoRuntime {
  /// Reads `downloads.directory` when a download starts, so a settings change applies at once.
  func makeFilePreviewDownloads() -> FilePreviewDownloadService {
    FilePreviewDownloadService(
      config: { [weak self] in
        self?.settingsConfiguration?.current.config.downloads ?? IbudoConfig.Downloads()
      },
      activity: DownloadActivityOwner(store: activityEventStore, trace: runtimeTraceRecorder),
      notify: { await ImagePasteNotificationService.shared.notifyDownload($0) })
  }
}

extension FilePreviewDownloadService {
  static let unavailable = ActionUnavailable(
    reason: "Download is only available for remote files.",
    diagnosticCode: "file_preview_download_unavailable")

  /// Shared by the palette action and the pane header, so both agree.
  static func availability(of location: FilePreviewLocation?, forwarded: Bool) -> ActionAvailability {
    guard let location, isAvailable(location, forwarded: forwarded) else {
      return .unavailable(unavailable)
    }
    return .available
  }

  func download(
    _ location: FilePreviewLocation, serverID: String?, reader: @escaping ReaderFactory
  ) -> FilePreviewActionResult {
    let context: ActivityEventContext
    switch location {
    case .remote(let remote):
      context = ActivityEventContext(
        paneID: remote.sourcePaneContentID, paneKind: .sshTerminal, scopeType: .pane,
        scopeID: remote.sourcePaneContentID.rawValue)
    case .local:
      context = serverID.map { ActivityEventContext(scopeType: .host, scopeID: $0) }
        ?? ActivityEventContext(scopeType: .app)
    }
    download(
      path: location.path, source: location.remote?.sourceLabel ?? "Server files", context: context,
      reader: reader)
    return .succeeded
  }
}
