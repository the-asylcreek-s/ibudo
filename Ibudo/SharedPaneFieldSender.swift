import IbudoCore
import IbudoServices
import os

@MainActor
struct SharedPaneFieldSender {
  private static let logger = Logger(subsystem: "com.ibudo.app", category: "SharedPaneFields")

  let commands: @MainActor () -> ServerSessionCommands?

  private struct MetadataArguments: Encodable, Sendable {
    let paneID: String
    let metadata: FilePreviewPersistedMetadata
  }

  private struct LocationArguments: Encodable, Sendable {
    struct Location: Encodable, Sendable {
      let path: String
      let rootPath: String
      let sshPaneID: String
      let sourceName: String?
    }

    let paneID: String
    let expectedSSHPaneID: String
    let location: Location
  }

  private struct DiffArguments: Encodable, Sendable {
    let paneID: String
    let source: CapturedDiffSource
  }

  func setPreviewMetadata(_ metadata: FilePreviewPersistedMetadata, for paneID: PaneContentID) {
    send("file_preview.set_metadata", MetadataArguments(paneID: paneID.rawValue, metadata: metadata))
  }

  @discardableResult
  func setPreviewLocation(_ location: RemoteFileLocation, expected: RemoteFileLocation, for paneID: PaneContentID) -> Bool {
    send(
      "file_preview.set_location",
      LocationArguments(
        paneID: paneID.rawValue, expectedSSHPaneID: expected.sourcePaneContentID.rawValue,
        location: .init(
          path: location.path, rootPath: location.rootPath,
          sshPaneID: location.sourcePaneContentID.rawValue, sourceName: location.sourceName)))
  }

  private struct PaneArguments: Encodable, Sendable {
    let paneID: String
  }

  func unbindSSHPane(for paneID: PaneContentID) {
    send("browser.unbind_ssh", PaneArguments(paneID: paneID.rawValue))
  }

  /// `isUserGesture` is true when the person picked the source, so a failure is shown to them.
  @discardableResult
  func setDiffSource(
    _ source: CapturedDiffSource, for paneID: PaneContentID, isUserGesture: Bool = false
  ) -> Bool {
    send(
      "diff.set_source", DiffArguments(paneID: paneID.rawValue, source: source),
      reportsFailure: isUserGesture)
  }

  @discardableResult
  private func send(
    _ operation: String, _ arguments: some Encodable & Sendable, reportsFailure: Bool = false
  ) -> Bool {
    guard let commands = commands() else {
      if reportsFailure { GestureFailurePresenter.report("session_unavailable") }
      return false
    }
    Task {
      do {
        _ = try await commands.command(operation, arguments: arguments)
      } catch {
        let code = TerminalLinkOpener.reason(error)
        Self.logger.notice("\(code, privacy: .public)")
        if reportsFailure { GestureFailurePresenter.report(code) }
      }
    }
    return true
  }
}
