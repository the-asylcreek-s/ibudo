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

  @discardableResult
  func setDiffSource(_ source: CapturedDiffSource, for paneID: PaneContentID) -> Bool {
    send("diff.set_source", DiffArguments(paneID: paneID.rawValue, source: source))
  }

  @discardableResult
  private func send(_ operation: String, _ arguments: some Encodable & Sendable) -> Bool {
    guard let commands = commands() else { return false }
    Task {
      do {
        _ = try await commands.command(operation, arguments: arguments)
      } catch ServerServiceError.remote(let code, _), ServerServiceError.remoteWithPhase(let code, _, _) {
        Self.logger.notice("\(code, privacy: .public)")
      } catch ServerServiceError.timeout {
        Self.logger.notice("timeout")
      } catch ServerServiceError.disconnected {
        Self.logger.notice("disconnected")
      } catch ServerServiceError.staleIdentity {
        Self.logger.notice("stale_identity")
      } catch {
        Self.logger.notice("command_failed")
      }
    }
    return true
  }
}
