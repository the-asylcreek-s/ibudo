import Foundation
import IbudoCore

enum SSHRemoteToolIntegrationBootstrap {
  struct Payload: Codable {
    struct Plugin: Codable {
      struct File: Codable {
        let path: String
        let contents: Data
        let executable: Bool
      }
      let name: String
      let files: [File]
    }
    let plugins: [Plugin]
  }

  static func request(
    selection: SSHRemoteHelperSelection, bundledRootURL: URL
  ) throws -> SSHRemoteHelperProcessRequest {
    let payload: Data
    do {
      var fileCount = 0
      var byteCount = 0
      let plugins = try LocalToolIntegration.allCases.map { integration in
        let snapshot = try LocalToolIntegrationTreeSnapshot(
          rootURL: bundledRootURL.appending(path: integration.rawValue))
        let files = try snapshot.entries.compactMap { entry -> Payload.Plugin.File? in
          guard let contents = entry.contents else { return nil }
          fileCount += 1
          byteCount += contents.count
          guard fileCount <= 512, byteCount <= 2 * 1024 * 1024 else {
            throw SSHRemoteHelperBootstrapError.invalidLocalManifest
          }
          return Payload.Plugin.File(
            path: entry.path, contents: contents, executable: entry.executable)
        }
        guard !files.isEmpty else { throw SSHRemoteHelperBootstrapError.invalidLocalManifest }
        return Payload.Plugin(name: integration.rawValue, files: files)
      }
      payload = try JSONEncoder().encode(Payload(plugins: plugins))
      guard payload.count <= 4 * 1024 * 1024 else {
        throw SSHRemoteHelperBootstrapError.invalidLocalManifest
      }
    } catch {
      throw SSHRemoteHelperBootstrapError.invalidLocalManifest
    }
    let command = try SSHRemoteHelperShellCommand(
      script: """
        set -f
        for checked in "$HOME/.ibudo" "$HOME/.ibudo/bin" "$HOME/.ibudo/bin/ibudo-remote" "$HOME/.ibudo/bin/ibudo-remote/$1" "$HOME/.ibudo/bin/ibudo-remote/$1/$2"; do
          [ -d "$checked" ] && [ ! -L "$checked" ] || exit 1
        done
        helper="$HOME/.ibudo/bin/ibudo-remote/$1/$2/ibudo-remote"
        [ -f "$helper" ] && [ ! -L "$helper" ] && [ -x "$helper" ] || exit 1
        exec "$helper" internal-install-tool-integrations
        """,
      arguments: [selection.appVersion, selection.platform.rawValue])
    return SSHRemoteHelperProcessRequest(role: .bootstrap, shellCommand: command, stdin: payload)
  }
}

extension SSHRemoteHelperBootstrapCoordinator {
  func installToolIntegrationsBestEffort(
    selection: SSHRemoteHelperSelection, bundledRootURL: URL
  ) async {
    let start = ContinuousClock.now
    diagnosticHandler(
      SSHRemoteCapabilityDiagnosticEvent(
        operation: .installToolIntegrations, role: .bootstrap, state: .bootstrapping,
        result: .started))
    do {
      try Task.checkCancellation()
      let request = try SSHRemoteToolIntegrationBootstrap.request(
        selection: selection, bundledRootURL: bundledRootURL)
      let output = try await executor.run(request)
      try Task.checkCancellation()
      let result: SSHRemoteCapabilityDiagnosticResult
      switch output.stdout {
      case Data("installed\n".utf8): result = .succeeded
      case Data("unchanged\n".utf8): result = .reused
      default: throw SSHRemoteHelperBootstrapError.preHandshakeUnavailable
      }
      diagnosticHandler(
        SSHRemoteCapabilityDiagnosticEvent(
          operation: .installToolIntegrations, role: .bootstrap, state: .bootstrapping,
          result: result, durationMilliseconds: SSHRemoteCapabilityDiagnosticEvent.elapsedMilliseconds(since: start)))
    } catch {
      let cancelled = error is CancellationError || Task.isCancelled
      diagnosticHandler(
        SSHRemoteCapabilityDiagnosticEvent(
          operation: .installToolIntegrations, role: .bootstrap, state: .bootstrapping,
          result: cancelled ? .cancelled : .failed,
          diagnostic: cancelled ? nil : Self.diagnostic(for: Self.bootstrapError(for: error)),
          durationMilliseconds: SSHRemoteCapabilityDiagnosticEvent.elapsedMilliseconds(since: start)))
    }
  }
}
