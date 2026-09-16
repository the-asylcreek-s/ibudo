import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@Suite("SSHRemoteShellIntegrationBootstrapSwiftPMTests", .serialized)
struct SSHRemoteShellIntegrationBootstrapSwiftPMTests {
  @Test func requestCapturesDigestQualifiedReporterAndOnlyStableDestinations() throws {
    let selection = try fixtureSelection(digest: String(repeating: "a", count: 64))
    let request = try SSHRemoteShellIntegrationBootstrap.request(
      selection: selection,
      canonicalSelfCheck: "{\"verified\":true}",
      nonce: String(repeating: "b", count: 32)
    )

    #expect(request.role == .bootstrap)
    #expect(request.remoteCommand.contains("reporter=\"$directory/ibudo-remote-$3\""))
    #expect(request.remoteCommand.contains(String(repeating: "a", count: 64)))
    #expect(request.remoteCommand.contains("bash_target=\"$integration/ibudo.bash\""))
    #expect(request.remoteCommand.contains("zsh_target=\"$integration/ibudo.zsh\""))
    #expect(!request.remoteCommand.contains(".bashrc"))
    #expect(!request.remoteCommand.contains(".zshrc"))
    #expect(!request.remoteCommand.contains("sshd_config"))
  }

  @Test func failedRenderingPreservesBothPriorScripts() async throws {
    let home = try TemporaryShellHome()
    let digest = String(repeating: "c", count: 64)
    let selection = try fixtureSelection(digest: digest)
    let expected = "{\"verified\":true}"
    try home.installFakeHelper(expectedSelfCheck: expected, failRendering: true)
    try home.writeIntegration(name: "ibudo.bash", value: "old bash")
    try home.writeIntegration(name: "ibudo.zsh", value: "old zsh")
    let request = try SSHRemoteShellIntegrationBootstrap.request(
      selection: selection,
      canonicalSelfCheck: expected,
      nonce: String(repeating: "d", count: 32)
    )

    let result = await home.run(request.remoteCommand)

    #expect(result != 0)
    #expect(try home.integration(name: "ibudo.bash") == "old bash")
    #expect(try home.integration(name: "ibudo.zsh") == "old zsh")
    #expect(!home.reporterExists(digest: digest))
    #expect(try home.integrationEntries() == ["ibudo.bash", "ibudo.zsh"])
  }

  @Test func failureBeforeReporterInstallLeavesNoOwnedResidue() async throws {
    let home = try TemporaryShellHome()
    let digest = String(repeating: "7", count: 64)
    try home.installFakeHelper(expectedSelfCheck: "{\"verified\":true}", failRendering: false)
    let request = try SSHRemoteShellIntegrationBootstrap.request(
      selection: fixtureSelection(digest: digest),
      canonicalSelfCheck: "{\"different\":true}",
      nonce: String(repeating: "3", count: 32)
    )

    #expect(await home.run(request.remoteCommand) != 0)
    #expect(!home.reporterExists(digest: digest))
    #expect(!home.integrationDirectoryExists())
    #expect(try home.helperTemporaryEntries().isEmpty)
  }

  @Test func renderFailureRemovesNewReporterAndNewIntegrationDirectory() async throws {
    let home = try TemporaryShellHome()
    let digest = String(repeating: "8", count: 64)
    let expected = "{\"verified\":true}"
    try home.installFakeHelper(expectedSelfCheck: expected, failRendering: true)
    let request = try SSHRemoteShellIntegrationBootstrap.request(
      selection: fixtureSelection(digest: digest),
      canonicalSelfCheck: expected,
      nonce: String(repeating: "4", count: 32)
    )

    #expect(await home.run(request.remoteCommand) != 0)
    #expect(!home.reporterExists(digest: digest))
    #expect(!home.integrationDirectoryExists())
    #expect(try home.helperTemporaryEntries().isEmpty)
  }

  @Test func midCommitFailureRestoresAllScriptsAndPreservesPreexistingReporterDirectory()
    async throws
  {
    let home = try TemporaryShellHome()
    let digest = String(repeating: "9", count: 64)
    let expected = "{\"verified\":true}"
    try home.installFakeHelper(expectedSelfCheck: expected, failRendering: false)
    try home.installReporter(digest: digest)
    try home.writeIntegration(name: "ibudo.bash", value: "old bash")
    try home.writeIntegration(name: "ibudo.zsh", value: "old zsh")
    try home.writeIntegration(name: "ibudo.session", value: "old session")
    let tools = try home.installFailingMove(failureCall: 7)
    let request = try SSHRemoteShellIntegrationBootstrap.request(
      selection: fixtureSelection(digest: digest),
      canonicalSelfCheck: expected,
      nonce: String(repeating: "5", count: 32)
    )

    #expect(await home.run(request.remoteCommand, pathPrefix: tools.path) != 0)
    #expect(try home.integration(name: "ibudo.bash") == "old bash")
    #expect(try home.integration(name: "ibudo.zsh") == "old zsh")
    #expect(try home.integration(name: "ibudo.session") == "old session")
    #expect(home.reporterExists(digest: digest))
    #expect(home.integrationDirectoryExists())
    #expect(try home.integrationEntries() == ["ibudo.bash", "ibudo.session", "ibudo.zsh"])
    #expect(try home.helperTemporaryEntries().isEmpty)
  }

  @Test func successfulUpdateUsesExactStableFilesWithoutRetargetingPriorHook() async throws {
    let home = try TemporaryShellHome()
    let firstDigest = String(repeating: "e", count: 64)
    let secondDigest = String(repeating: "f", count: 64)
    let expected = "{\"verified\":true}"
    try home.installFakeHelper(expectedSelfCheck: expected, failRendering: false)

    let first = try SSHRemoteShellIntegrationBootstrap.request(
      selection: fixtureSelection(digest: firstDigest),
      canonicalSelfCheck: expected,
      nonce: String(repeating: "1", count: 32)
    )
    #expect(await home.run(first.remoteCommand) == 0)
    let activeHook = try home.integration(name: "ibudo.bash")
    #expect(activeHook.contains("ibudo-remote-\(firstDigest)"))

    let second = try SSHRemoteShellIntegrationBootstrap.request(
      selection: fixtureSelection(digest: secondDigest),
      canonicalSelfCheck: expected,
      nonce: String(repeating: "2", count: 32)
    )
    #expect(await home.run(second.remoteCommand) == 0)

    #expect(try home.integration(name: "ibudo.bash").contains("ibudo-remote-\(secondDigest)"))
    #expect(try home.integration(name: "ibudo.zsh").contains("ibudo-remote-\(secondDigest)"))
    #expect(try home.integration(name: "ibudo.session").contains("ibudo-remote-\(secondDigest)"))
    #expect(activeHook.contains("ibudo-remote-\(firstDigest)"))
    #expect(home.reporterExists(digest: firstDigest))
  }

  @Test func securesExistingOwnedHelperNamespaceBeforeInstallingIntegration() async throws {
    let home = try TemporaryShellHome()
    let digest = String(repeating: "0", count: 64)
    let expected = "{\"verified\":true}"
    try home.installFakeHelper(expectedSelfCheck: expected, failRendering: false)
    let directories = [
      ".ibudo",
      ".ibudo/bin",
      ".ibudo/bin/ibudo-remote",
      ".ibudo/bin/ibudo-remote/1.0",
      ".ibudo/bin/ibudo-remote/1.0/darwin-arm64",
    ]
    for directory in directories {
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o775],
        ofItemAtPath: home.url.appending(path: directory).path
      )
    }
    let request = try SSHRemoteShellIntegrationBootstrap.request(
      selection: fixtureSelection(digest: digest),
      canonicalSelfCheck: expected,
      nonce: String(repeating: "0", count: 32)
    )

    #expect(await home.run(request.remoteCommand) == 0)
    for directory in directories {
      let attributes = try FileManager.default.attributesOfItem(
        atPath: home.url.appending(path: directory).path)
      #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)
    }
    #expect(try home.integration(name: "ibudo.bash").contains("ibudo-remote-\(digest)"))
    #expect(try home.integration(name: "ibudo.zsh").contains("ibudo-remote-\(digest)"))
  }

  @Test func concurrentBootstrapFailsWithoutMutatingLockOwnerTransaction() async throws {
    let home = try TemporaryShellHome()
    let firstDigest = String(repeating: "1", count: 64)
    let secondDigest = String(repeating: "2", count: 64)
    let expected = "{\"verified\":true}"
    try home.installControllableHelper(expectedSelfCheck: expected)
    let first = try SSHRemoteShellIntegrationBootstrap.request(
      selection: fixtureSelection(digest: firstDigest),
      canonicalSelfCheck: expected,
      nonce: String(repeating: "6", count: 32)
    )
    let second = try SSHRemoteShellIntegrationBootstrap.request(
      selection: fixtureSelection(digest: secondDigest),
      canonicalSelfCheck: expected,
      nonce: String(repeating: "7", count: 32)
    )

    let firstRun = Task {
      await home.run(first.remoteCommand, environment: ["IBUDO_TEST_BARRIER": "1"])
    }
    #expect(await home.waitForBarrier())
    let integrationBeforeContention = try home.integrationEntries()
    let helperBeforeContention = try home.helperTemporaryEntries()

    #expect(await home.run(second.remoteCommand) != 0)
    #expect(try home.integrationEntries() == integrationBeforeContention)
    #expect(try home.helperTemporaryEntries() == helperBeforeContention)
    #expect(!home.reporterExists(digest: secondDigest))

    try home.releaseBarrier()
    #expect(await firstRun.value == 0)
    #expect(!home.lockExists())
    #expect(try home.integration(name: "ibudo.bash").contains("ibudo-remote-\(firstDigest)"))
    #expect(try home.integration(name: "ibudo.zsh").contains("ibudo-remote-\(firstDigest)"))
  }

  @Test func rollbackReleasesLockForLaterSuccessfulBootstrap() async throws {
    let home = try TemporaryShellHome()
    let failedDigest = String(repeating: "3", count: 64)
    let successfulDigest = String(repeating: "4", count: 64)
    let expected = "{\"verified\":true}"
    try home.installControllableHelper(expectedSelfCheck: expected)
    let failed = try SSHRemoteShellIntegrationBootstrap.request(
      selection: fixtureSelection(digest: failedDigest),
      canonicalSelfCheck: expected,
      nonce: String(repeating: "8", count: 32)
    )
    let successful = try SSHRemoteShellIntegrationBootstrap.request(
      selection: fixtureSelection(digest: successfulDigest),
      canonicalSelfCheck: expected,
      nonce: String(repeating: "9", count: 32)
    )

    let failedRun = Task {
      await home.run(
        failed.remoteCommand,
        environment: ["IBUDO_TEST_BARRIER": "1", "IBUDO_TEST_RENDER_FAILURE": "1"]
      )
    }
    #expect(await home.waitForBarrier())
    #expect(await home.run(successful.remoteCommand) != 0)
    try home.releaseBarrier()
    #expect(await failedRun.value != 0)
    #expect(!home.lockExists())
    #expect(!home.reporterExists(digest: failedDigest))

    #expect(await home.run(successful.remoteCommand) == 0)
    #expect(!home.lockExists())
    #expect(home.reporterExists(digest: successfulDigest))
    #expect(try home.integration(name: "ibudo.bash").contains("ibudo-remote-\(successfulDigest)"))
    #expect(try home.integration(name: "ibudo.zsh").contains("ibudo-remote-\(successfulDigest)"))
  }

  @Test(arguments: ReleaseBoundary.allCases)
  func releaseFailureRetriesWithoutLeavingGlobalLock(boundary: ReleaseBoundary) async throws {
    let home = try TemporaryShellHome()
    let digest = String(repeating: "5", count: 64)
    let expected = "{\"verified\":true}"
    try home.installFakeHelper(expectedSelfCheck: expected, failRendering: false)
    let request = try SSHRemoteShellIntegrationBootstrap.request(
      selection: fixtureSelection(digest: digest),
      canonicalSelfCheck: expected,
      nonce: String(repeating: "a", count: 32)
    )

    let tools = try home.installReleaseInterposer(boundary: boundary, action: .failOnce)
    #expect(await home.run(request.remoteCommand, pathPrefix: tools.path) != 0)
    #expect(!home.lockExists())
    #expect(try home.releaseEntries().isEmpty)

    let later = try SSHRemoteShellIntegrationBootstrap.request(
      selection: fixtureSelection(digest: String(repeating: "6", count: 64)),
      canonicalSelfCheck: expected,
      nonce: String(repeating: "b", count: 32)
    )
    #expect(await home.run(later.remoteCommand) == 0)
    #expect(!home.lockExists())
  }

  @Test(arguments: ReleaseBoundary.allCases)
  func releaseIgnoresSignalsAtCriticalBoundaries(boundary: ReleaseBoundary) async throws {
    let home = try TemporaryShellHome()
    let digest = String(repeating: "7", count: 64)
    let expected = "{\"verified\":true}"
    try home.installFakeHelper(expectedSelfCheck: expected, failRendering: false)
    let request = try SSHRemoteShellIntegrationBootstrap.request(
      selection: fixtureSelection(digest: digest),
      canonicalSelfCheck: expected,
      nonce: String(repeating: "c", count: 32)
    )

    let tools = try home.installReleaseInterposer(boundary: boundary, action: .signal)
    #expect(await home.run(request.remoteCommand, pathPrefix: tools.path) == 0)
    #expect(!home.lockExists())
    #expect(try home.releaseEntries().isEmpty)
    #expect(home.reporterExists(digest: digest))
  }

  @Test(arguments: AcquisitionBoundary.allCases)
  func acquisitionFailureCannotLeaveGlobalLock(boundary: AcquisitionBoundary) async throws {
    let home = try TemporaryShellHome()
    let expected = "{\"verified\":true}"
    try home.installFakeHelper(expectedSelfCheck: expected, failRendering: false)
    let request = try SSHRemoteShellIntegrationBootstrap.request(
      selection: fixtureSelection(digest: String(repeating: "b", count: 64)),
      canonicalSelfCheck: expected,
      nonce: String(repeating: "1", count: 32)
    )
    let tools = try home.installAcquisitionInterposer(boundary: boundary, action: .failOnce)

    #expect(await home.run(request.remoteCommand, pathPrefix: tools.path) != 0)
    #expect(!home.lockExists())
    #expect(try home.releaseEntries().isEmpty)

    let later = try SSHRemoteShellIntegrationBootstrap.request(
      selection: fixtureSelection(digest: String(repeating: "c", count: 64)),
      canonicalSelfCheck: expected,
      nonce: String(repeating: "2", count: 32)
    )
    #expect(await home.run(later.remoteCommand) == 0)
    #expect(!home.lockExists())
  }

  @Test(arguments: AcquisitionBoundary.allCases)
  func acquisitionIgnoresSignalsUntilMarkerIsValidated(boundary: AcquisitionBoundary) async throws {
    let home = try TemporaryShellHome()
    let digest = String(repeating: "d", count: 64)
    let expected = "{\"verified\":true}"
    try home.installFakeHelper(expectedSelfCheck: expected, failRendering: false)
    let request = try SSHRemoteShellIntegrationBootstrap.request(
      selection: fixtureSelection(digest: digest),
      canonicalSelfCheck: expected,
      nonce: String(repeating: "3", count: 32)
    )
    let tools = try home.installAcquisitionInterposer(boundary: boundary, action: .signal)

    #expect(await home.run(request.remoteCommand, pathPrefix: tools.path) == 0)
    #expect(!home.lockExists())
    #expect(try home.releaseEntries().isEmpty)
    #expect(home.reporterExists(digest: digest))
  }

  @Test func privateReleaseFailureCannotDeleteReplacementGlobalLock() async throws {
    let home = try TemporaryShellHome()
    let expected = "{\"verified\":true}"
    try home.installFakeHelper(expectedSelfCheck: expected, failRendering: false)
    let first = try SSHRemoteShellIntegrationBootstrap.request(
      selection: fixtureSelection(digest: String(repeating: "8", count: 64)),
      canonicalSelfCheck: expected,
      nonce: String(repeating: "d", count: 32)
    )
    let secondDigest = String(repeating: "9", count: 64)
    let second = try SSHRemoteShellIntegrationBootstrap.request(
      selection: fixtureSelection(digest: secondDigest),
      canonicalSelfCheck: expected,
      nonce: String(repeating: "e", count: 32)
    )
    let tools = try home.installBlockingReleaseRemoval()

    let firstRun = Task { await home.run(first.remoteCommand, pathPrefix: tools.path) }
    #expect(await home.waitForFile("release-cleanup-ready"))
    #expect(await home.run(second.remoteCommand) == 0)
    try home.installPreexistingLock(marker: "replacement-transaction")
    try home.writeFile("release-cleanup-continue")
    #expect(await firstRun.value != 0)
    #expect(try home.lockMarker() == "replacement-transaction")
    #expect(home.reporterExists(digest: secondDigest))
    #expect(try home.integration(name: "ibudo.bash").contains("ibudo-remote-\(secondDigest)"))
    #expect(try home.integration(name: "ibudo.zsh").contains("ibudo-remote-\(secondDigest)"))
  }

  @Test func preexistingLockIsPreservedWithoutMutation() async throws {
    let home = try TemporaryShellHome()
    let digest = String(repeating: "a", count: 64)
    let expected = "{\"verified\":true}"
    try home.installFakeHelper(expectedSelfCheck: expected, failRendering: false)
    let request = try SSHRemoteShellIntegrationBootstrap.request(
      selection: fixtureSelection(digest: digest),
      canonicalSelfCheck: expected,
      nonce: String(repeating: "f", count: 32)
    )

    try home.installPreexistingLock(marker: "another-transaction")
    #expect(await home.run(request.remoteCommand) != 0)
    #expect(try home.lockMarker() == "another-transaction")
    #expect(!home.reporterExists(digest: digest))
    #expect(!home.integrationDirectoryExists())
  }

  private func fixtureSelection(digest: String) throws -> SSHRemoteHelperSelection {
    try SSHRemoteHelperManifest(
      format: 1,
      appVersion: "1.0",
      helperVersion: "0.1.0",
      protocolVersion: 1,
      artifacts: [
        SSHRemoteHelperArtifact(
          platform: .darwinARM64,
          path: "bin/ibudo-remote/darwin-arm64/ibudo-remote",
          size: 1,
          sha256: digest,
          executable: true,
          capabilities: [.control, .remoteToolIngress, .filesystemTransport]
        )
      ]
    ).select(platform: .darwinARM64)!
  }
}

enum ReleaseBoundary: String, CaseIterable, Sendable {
  case markerRead
  case rename
  case markerRemoval
  case directoryRemoval
}

enum AcquisitionBoundary: String, CaseIterable, Sendable {
  case directoryMode
  case markerWrite
  case markerMode
  case markerRename
  case markerValidation
}

private enum ReleaseInterposerAction: Sendable {
  case failOnce
  case signal
}

private final class TemporaryShellHome: @unchecked Sendable {
  let url: URL

  init() throws {
    url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  }

  deinit { try? FileManager.default.removeItem(at: url) }

  func installFakeHelper(expectedSelfCheck: String, failRendering: Bool) throws {
    let directory = url.appending(path: ".ibudo/bin/ibudo-remote/1.0/darwin-arm64")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let helper = directory.appending(path: "ibudo-remote")
    let render =
      failRendering
      ? "exit 1"
      : "printf 'reporter=%s\\nunset IBUDO_REMOTE_CWD_CHANNEL\\n' \"$0\""
    let script = """
      #!/bin/sh
      case "$1" in
        self-check) printf '%s\\n' '\(expectedSelfCheck)' ;;
        internal-render-shell-integration) \(render) ;;
        *) exit 1 ;;
      esac
      """
    try Data(script.utf8).write(to: helper)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
  }

  func installControllableHelper(expectedSelfCheck: String) throws {
    let directory = url.appending(path: ".ibudo/bin/ibudo-remote/1.0/darwin-arm64")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let helper = directory.appending(path: "ibudo-remote")
    let script = """
      #!/bin/sh
      case "$1" in
        self-check) printf '%s\\n' '\(expectedSelfCheck)' ;;
        internal-render-shell-integration)
          if [ "${IBUDO_TEST_BARRIER-}" = 1 ]; then
            : > "$HOME/barrier-ready"
            while [ ! -e "$HOME/barrier-release" ]; do sleep 0.01; done
          fi
          [ "${IBUDO_TEST_RENDER_FAILURE-}" != 1 ] || exit 1
          printf 'reporter=%s\\nunset IBUDO_REMOTE_CWD_CHANNEL\\n' "$0"
          ;;
        *) exit 1 ;;
      esac
      """
    try Data(script.utf8).write(to: helper)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
  }

  func writeIntegration(name: String, value: String) throws {
    let directory = url.appending(path: ".ibudo/shell-integration")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    let file = directory.appending(path: name)
    try Data(value.utf8).write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
  }

  func integration(name: String) throws -> String {
    try String(contentsOf: url.appending(path: ".ibudo/shell-integration/\(name)"), encoding: .utf8)
  }

  func reporterExists(digest: String) -> Bool {
    FileManager.default.fileExists(
      atPath: url.appending(
        path: ".ibudo/bin/ibudo-remote/1.0/darwin-arm64/ibudo-remote-\(digest)"
      ).path
    )
  }

  func installReporter(digest: String) throws {
    let directory = url.appending(path: ".ibudo/bin/ibudo-remote/1.0/darwin-arm64")
    try FileManager.default.copyItem(
      at: directory.appending(path: "ibudo-remote"),
      to: directory.appending(path: "ibudo-remote-\(digest)")
    )
  }

  func integrationDirectoryExists() -> Bool {
    FileManager.default.fileExists(atPath: url.appending(path: ".ibudo/shell-integration").path)
  }

  func integrationEntries() throws -> [String] {
    try FileManager.default.contentsOfDirectory(
      atPath: url.appending(path: ".ibudo/shell-integration").path
    ).sorted()
  }

  func helperTemporaryEntries() throws -> [String] {
    try FileManager.default.contentsOfDirectory(
      atPath: url.appending(path: ".ibudo/bin/ibudo-remote/1.0/darwin-arm64").path
    ).filter { $0.hasPrefix(".") }
  }

  func waitForBarrier() async -> Bool {
    await waitForFile("barrier-ready")
  }

  func waitForFile(_ name: String) async -> Bool {
    let ready = url.appending(path: name).path
    for _ in 0..<200 {
      if FileManager.default.fileExists(atPath: ready) { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return false
  }

  func releaseBarrier() throws {
    try writeFile("barrier-release")
  }

  func writeFile(_ name: String) throws {
    try Data().write(to: url.appending(path: name))
  }

  func lockExists() -> Bool {
    FileManager.default.fileExists(
      atPath: url.appending(path: ".ibudo/.shell-integration-bootstrap.lock").path
    )
  }

  func installPreexistingLock(marker: String) throws {
    let lock = url.appending(path: ".ibudo/.shell-integration-bootstrap.lock")
    try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: lock.path)
    let owner = lock.appending(path: "owner")
    try Data((marker + "\n").utf8).write(to: owner)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: owner.path)
  }

  func lockMarker() throws -> String {
    try String(
      contentsOf: url.appending(path: ".ibudo/.shell-integration-bootstrap.lock/owner"),
      encoding: .utf8
    ).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  func releaseEntries() throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: url.appending(path: ".ibudo").path)
      .filter { $0.hasPrefix(".shell-integration-bootstrap.release-") }
      .sorted()
  }

  func installFailingMove(failureCall: Int) throws -> URL {
    let directory = url.appending(path: "test-tools")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let counter = directory.appending(path: "mv-count")
    let script = """
      #!/bin/sh
      count=0
      [ ! -f '\(counter.path)' ] || count=$(cat '\(counter.path)')
      count=$((count + 1))
      printf '%s' "$count" > '\(counter.path)'
      [ "$count" -ne \(failureCall) ] || exit 1
      exec /bin/mv "$@"
      """
    let move = directory.appending(path: "mv")
    try Data(script.utf8).write(to: move)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: move.path)
    return directory
  }

  func installAcquisitionInterposer(
    boundary: AcquisitionBoundary,
    action: ReleaseInterposerAction
  ) throws -> URL {
    let directory = url.appending(path: "acquisition-tools-\(boundary.rawValue)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let executable: String
    let match: String
    let owner: String
    switch boundary {
    case .directoryMode:
      executable = "chmod"
      match = "case \"$1:$2\" in 700:*/.shell-integration-bootstrap.lock) matched=1 ;; esac"
      owner = "target=$PPID"
    case .markerWrite:
      executable = "dd"
      match =
        "case \"$1\" in of=*/.shell-integration-bootstrap.lock/.owner-*.tmp) matched=1 ;; esac"
      owner = "target=$PPID"
    case .markerMode:
      executable = "chmod"
      match =
        "case \"$1:$2\" in 600:*/.shell-integration-bootstrap.lock/.owner-*.tmp) matched=1 ;; esac"
      owner = "identity=$(/bin/cat \"$2\"); target=${identity##*:}"
    case .markerRename:
      executable = "mv"
      match =
        "case \"$1:$2\" in */.shell-integration-bootstrap.lock/.owner-*.tmp:*/.shell-integration-bootstrap.lock/owner) matched=1 ;; esac"
      owner = "identity=$(/bin/cat \"$1\"); target=${identity##*:}"
    case .markerValidation:
      executable = "find"
      match = "case \"$1\" in */.shell-integration-bootstrap.lock/owner) matched=1 ;; esac"
      owner = "identity=$(/bin/cat \"$1\"); target=${identity##*:}"
    }
    let state = directory.appending(path: "injected").path
    let injection: String
    switch action {
    case .failOnce:
      injection = "[ -e '\(state)' ] || { : > '\(state)'; exit 1; }"
    case .signal:
      injection = "\(owner); kill -TERM \"$target\""
    }
    let actual = executable == "find" ? "/usr/bin/find" : "/bin/\(executable)"
    let script = """
      #!/bin/sh
      matched=0
      \(match)
      if [ "$matched" -eq 1 ]; then \(injection); fi
      exec \(actual) "$@"
      """
    let tool = directory.appending(path: executable)
    try Data(script.utf8).write(to: tool)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
    return directory
  }

  func installReleaseInterposer(
    boundary: ReleaseBoundary,
    action: ReleaseInterposerAction
  ) throws -> URL {
    let directory = url.appending(path: "release-tools-\(boundary.rawValue)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let executable: String
    let match: String
    let owner: String
    switch boundary {
    case .markerRead:
      executable = "cat"
      let count = directory.appending(path: "marker-read-count").path
      match =
        "case \"$1\" in */.shell-integration-bootstrap.lock/owner|*/.shell-integration-bootstrap.release-*/owner) matched=1 ;; esac; if [ \"$matched\" -eq 1 ]; then reads=0; [ ! -f '\(count)' ] || reads=$(/bin/cat '\(count)'); reads=$((reads + 1)); printf '%s' \"$reads\" > '\(count)'; [ \"$reads\" -eq 2 ] || matched=0; fi"
      owner = "identity=$(/bin/cat \"$1\"); target=${identity##*:}"
    case .rename:
      executable = "mv"
      match =
        "case \"$1:$2\" in */.shell-integration-bootstrap.lock:*/.shell-integration-bootstrap.release-*) matched=1 ;; esac"
      owner = "identity=$(/bin/cat \"$1/owner\"); target=${identity##*:}"
    case .markerRemoval:
      executable = "rm"
      match = "case \"$2\" in */.shell-integration-bootstrap.release-*/owner) matched=1 ;; esac"
      owner = "identity=$(/bin/cat \"$2\"); target=${identity##*:}"
    case .directoryRemoval:
      executable = "rmdir"
      match = "case \"$1\" in */.shell-integration-bootstrap.release-*) matched=1 ;; esac"
      owner = "target=$PPID"
    }
    let state = directory.appending(path: "injected").path
    let injection: String
    switch action {
    case .failOnce:
      injection = "[ -e '\(state)' ] || { : > '\(state)'; exit 1; }"
    case .signal:
      injection = "\(owner); kill -TERM \"$target\""
    }
    let script = """
      #!/bin/sh
      matched=0
      \(match)
      if [ "$matched" -eq 1 ]; then \(injection); fi
      exec /bin/\(executable) "$@"
      """
    let tool = directory.appending(path: executable)
    try Data(script.utf8).write(to: tool)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
    return directory
  }

  func installBlockingReleaseRemoval() throws -> URL {
    let directory = url.appending(path: "blocking-release-tools")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let state = directory.appending(path: "injected").path
    let script = """
      #!/bin/sh
      case "$1" in
        */.shell-integration-bootstrap.release-*)
          if [ ! -e '\(state)' ]; then
            : > '\(state)'
            : > "$HOME/release-cleanup-ready"
            while [ ! -e "$HOME/release-cleanup-continue" ]; do sleep 0.01; done
          fi
          exit 1
          ;;
        *) exec /bin/rmdir "$@" ;;
      esac
      """
    let tool = directory.appending(path: "rmdir")
    try Data(script.utf8).write(to: tool)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
    return directory
  }

  func run(
    _ command: String,
    pathPrefix: String? = nil,
    environment additions: [String: String] = [:]
  ) async -> Int32 {
    await withCheckedContinuation { continuation in
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/bin/sh")
      process.arguments = ["-c", command]
      var environment = [
        "HOME": url.path,
        "PATH": pathPrefix.map { "\($0):/usr/bin:/bin" } ?? "/usr/bin:/bin",
      ]
      environment.merge(additions) { _, added in added }
      process.environment = environment
      process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
      do {
        try process.run()
      } catch {
        continuation.resume(returning: -1)
      }
    }
  }
}
