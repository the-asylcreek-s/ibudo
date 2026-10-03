import CryptoKit
import Darwin
import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

final class LockedDiagnosticEvents: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [SSHRemoteCapabilityDiagnosticEvent] = []

  var values: [SSHRemoteCapabilityDiagnosticEvent] { lock.withLock { storage } }

  func append(_ event: SSHRemoteCapabilityDiagnosticEvent) {
    lock.withLock { storage.append(event) }
  }
}

@Suite struct SSHRemoteHelperBootstrapSwiftPMTests {
  @Test func locatorVerifiesSelectedArtifact() throws {
    let fixture = try BundleFixture()
    let catalog = try SSHRemoteHelperBundleLocator(rootURL: fixture.root).load()

    let selected = try catalog.select(platform: .linuxAMD64)

    #expect(selected.bytes == fixture.bytes)
    #expect(selected.selection.sha256 == fixture.digest)
  }

  @Test(arguments: [
    BundleFault.missing, .tampered, .oversized, .nonregular, .symlink, .wrongMode,
    .ownerOnlyMode, .groupExecutableMode, .worldWritableMode, .invalidManifest,
  ])
  func locatorRefusesInvalidArtifact(_ fault: BundleFault) throws {
    let fixture = try BundleFixture(fault: fault)

    #expect(throws: SSHRemoteHelperBundleLocatorError.self) {
      try SSHRemoteHelperBundleLocator(rootURL: fixture.root).load()
    }
  }

  @Test func locatorDistinguishesUnsupportedPlatform() throws {
    let fixture = try BundleFixture()
    let catalog = try SSHRemoteHelperBundleLocator(rootURL: fixture.root).load()

    #expect(throws: SSHRemoteHelperBundleLocatorError.unsupportedPlatform) {
      try catalog.select(platform: .darwinARM64)
    }
  }

  @Test func compatibleReuseStartsTransportsWhenShellIntegrationFails() async throws {
    let fixture = try BundleFixture()
    let executor = RecordingBootstrapExecutor(
      probe: .compatible(fixture.selfCheck),
      failingRole: .bootstrap
    )
    let coordinator = SSHRemoteHelperBootstrapCoordinator(
      bundleRootURL: fixture.root,
      executor: executor,
      randomHex: { String(repeating: "a", count: 32) }
    )

    let result = try await coordinator.start()

    #expect(await executor.roles == [.probe, .bootstrap, .primary, .filesystem])
    #expect(result.selection.selection.platform == .linuxAMD64)
    #expect(result.primary.processID != result.filesystem.processID)
    #expect(result.primary.processGroupID != result.filesystem.processGroupID)
    #expect(result.primary.role == .primary)
    #expect(result.filesystem.role == .filesystem)
    #expect(await Set(executor.processIDs).count == 4)
    #expect(await Set(executor.processGroupIDs).count == 4)
  }

  @Test func incompatibleReuseUploadsAndBootstrapsBeforeTransports() async throws {
    let fixture = try BundleFixture()
    let executor = RecordingBootstrapExecutor(probe: .incompatible)
    let coordinator = SSHRemoteHelperBootstrapCoordinator(
      bundleRootURL: fixture.root,
      executor: executor,
      randomHex: { String(repeating: "b", count: 32) }
    )

    let result = try await coordinator.start()
    await result.markTransportsReady()

    #expect(
      await executor.roles == [
        .probe, .upload, .bootstrap, .bootstrap, .primary, .filesystem, .cleanup,
      ]
    )
    #expect(await executor.uploadedBytes == fixture.bytes)
    #expect(await executor.commands.allSatisfy { $0.contains("sh -c") })
    #expect(await Set(executor.processIDs).count == 7)
    #expect(await Set(executor.processGroupIDs).count == 7)
  }

  @Test func diagnosticsFollowActualProcessBoundariesWithBoundedDurations() async throws {
    let fixture = try BundleFixture()
    let executor = RecordingBootstrapExecutor(probe: .incompatible)
    let events = LockedDiagnosticEvents()
    let coordinator = SSHRemoteHelperBootstrapCoordinator(
      bundleRootURL: fixture.root,
      executor: executor,
      randomHex: { String(repeating: "d", count: 32) },
      diagnosticHandler: events.append
    )

    let result = try await coordinator.start()
    await result.markTransportsReady()

    #expect(
      events.values.filter { $0.result == .started && $0.operation != .installToolIntegrations }.map(\.role) == [
        .probe, .upload, .bootstrap, .bootstrap, .primary, .filesystem, .cleanup,
      ])
    #expect(
      events.values.filter { $0.result == .started && $0.operation != .installToolIntegrations }.map(\.operation) == [
        .probeHelper, .uploadHelper, .bootstrapHelper, .installShellIntegration,
        .startPrimaryTransport,
        .startFilesystemTransport, .cleanupHelper,
      ])
    let completed = events.values.filter { $0.result == .succeeded }
    #expect(completed.count == 7)
    #expect(
      completed.allSatisfy {
        guard let duration = $0.durationMilliseconds else { return false }
        return (0...SSHRemoteCapabilityDiagnosticEvent.maximumDurationMilliseconds).contains(
          duration)
      })
  }

  @Test func processFailureMapsToGenericPreHandshakeDiagnostic() async throws {
    let fixture = try BundleFixture()
    let executor = RecordingBootstrapExecutor(probe: .incompatible, failingRole: .upload)
    let events = LockedDiagnosticEvents()
    let coordinator = SSHRemoteHelperBootstrapCoordinator(
      bundleRootURL: fixture.root,
      executor: executor,
      randomHex: { String(repeating: "c", count: 32) },
      diagnosticHandler: events.append
    )

    await #expect(throws: SSHRemoteHelperBootstrapError.preHandshakeUnavailable) {
      try await coordinator.start()
    }
    #expect(await executor.roles == [.probe, .upload, .cleanup])
    let uploadFailure = try #require(
      events.values.last { $0.operation == .uploadHelper && $0.result == .failed })
    #expect(uploadFailure.role == .upload)
    #expect(uploadFailure.state == .bootstrapping)
    #expect(uploadFailure.diagnostic == .preHandshakeUnavailable)
    #expect(
      uploadFailure.durationMilliseconds.map {
        (0...SSHRemoteCapabilityDiagnosticEvent.maximumDurationMilliseconds).contains($0)
      } == true)
  }

  @Test(arguments: [
    SSHCapabilityProcessRole.probe, .upload, .bootstrap, .primary, .filesystem, .cleanup,
  ])
  func appOwnedFailuresKeepTypedDiagnosticsAcrossProcessRoles(
    _ role: SSHCapabilityProcessRole
  ) async throws {
    for failure in BootstrapExecutionFailure.allCases {
      let fixture = try BundleFixture()
      let probe: RecordingBootstrapExecutor.Probe =
        role == .primary || role == .filesystem || role == .cleanup
        ? .compatible(fixture.selfCheck) : .incompatible
      let executor = RecordingBootstrapExecutor(
        probe: probe,
        failingRole: role,
        executionFailure: failure
      )
      let events = LockedDiagnosticEvents()
      let coordinator = SSHRemoteHelperBootstrapCoordinator(
        bundleRootURL: fixture.root,
        executor: executor,
        randomHex: { String(repeating: "e", count: 32) },
        diagnosticHandler: events.append
      )

      if role == .cleanup {
        let result = try await coordinator.start()
        await result.markTransportsReady()
      } else {
        await #expect(throws: failure.bootstrapError) {
          try await coordinator.start()
        }
      }

      let failed = try #require(
        events.values.last { $0.role == role && $0.result == .failed })
      #expect(failed.diagnostic == failure.diagnostic)
      #expect(!String(describing: failed).contains("TestFailure"))
    }
  }

  @Test func unexpectedUploadOutputUsesFreshCandidateCleanupProcess() async throws {
    let fixture = try BundleFixture()
    let executor = RecordingBootstrapExecutor(
      probe: .incompatible,
      unexpectedOutputRole: .upload
    )
    let coordinator = SSHRemoteHelperBootstrapCoordinator(
      bundleRootURL: fixture.root,
      executor: executor,
      randomHex: { String(repeating: "4", count: 32) }
    )

    await #expect(throws: SSHRemoteHelperBootstrapError.preHandshakeUnavailable) {
      try await coordinator.start()
    }

    #expect(await executor.roles == [.probe, .upload, .cleanup])
    #expect(await Set(executor.processIDs).count == 3)
    #expect(await Set(executor.processGroupIDs).count == 3)
  }

  @Test func uploadFailureAfterRemoteWriteRemovesCandidateAndPreservesInstall() async throws {
    let home = try TemporaryHome()
    let directory = home.url.appending(path: ".ibudo/bin/ibudo-remote/1.0/darwin-arm64")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let installed = directory.appending(path: "ibudo-remote")
    let oldBytes = Data("old working helper".utf8)
    try oldBytes.write(to: installed)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: installed.path)
    let executor = LocalBootstrapExecutor(home: home.url, failAfterSuccessfulRole: .upload)
    let coordinator = SSHRemoteHelperBootstrapCoordinator(
      bundleRootURL: Self.productionBundleRoot,
      executor: executor,
      randomHex: { String(repeating: "2", count: 32) }
    )

    await #expect(throws: SSHRemoteHelperBootstrapError.preHandshakeUnavailable) {
      try await coordinator.start()
    }

    let candidate = directory.appending(path: "ibudo-upload-" + String(repeating: "2", count: 32))
    #expect(!FileManager.default.fileExists(atPath: candidate.path))
    #expect(try Data(contentsOf: installed) == oldBytes)
    #expect(await executor.roles == [.probe, .upload, .cleanup])
  }

  @Test func cleanupRunsOnlyAfterExplicitDualReadinessAndIsNonfatal() async throws {
    let fixture = try BundleFixture()
    let executor = RecordingBootstrapExecutor(
      probe: .compatible(fixture.selfCheck), failingRole: .cleanup)
    let coordinator = SSHRemoteHelperBootstrapCoordinator(
      bundleRootURL: fixture.root,
      executor: executor,
      randomHex: { String(repeating: "d", count: 32) }
    )
    let result = try await coordinator.start()

    #expect(await executor.roles == [.probe, .bootstrap, .primary, .filesystem])
    await result.markTransportsReady()
    await result.markTransportsReady()
    #expect(await executor.roles == [.probe, .bootstrap, .primary, .filesystem, .cleanup])
  }

  @Test func filesystemStartFailureCancelsAlreadyStartedPrimaryHandle() async throws {
    let fixture = try BundleFixture()
    let executor = RecordingBootstrapExecutor(
      probe: .compatible(fixture.selfCheck),
      failingRole: .filesystem
    )
    let coordinator = SSHRemoteHelperBootstrapCoordinator(
      bundleRootURL: fixture.root,
      executor: executor,
      randomHex: { String(repeating: "5", count: 32) }
    )

    await #expect(throws: SSHRemoteHelperBootstrapError.preHandshakeUnavailable) {
      try await coordinator.start()
    }

    #expect(await executor.roles == [.probe, .bootstrap, .primary, .filesystem])
    let primary = await executor.startedHandles.first { $0.role == .primary }
    #expect(primary?.wasCancelled == true)
  }

  @Test func malformedAndOversizedProbeMapToGenericFailure() async throws {
    let fixture = try BundleFixture()
    for output in [Data("bad".utf8), Data(repeating: 65, count: 65 * 1_024)] {
      let executor = RecordingBootstrapExecutor(rawProbe: output)
      let coordinator = SSHRemoteHelperBootstrapCoordinator(
        bundleRootURL: fixture.root,
        executor: executor,
        randomHex: { String(repeating: "e", count: 32) }
      )
      await #expect(throws: SSHRemoteHelperBootstrapError.preHandshakeUnavailable) {
        try await coordinator.start()
      }
    }
  }

  @Test(arguments: [
    InstalledSelfCheckFault.malformed,
    .missingField,
    .wrongDigest,
    .wrongVersion,
    .missingCapability,
  ])
  func incompatibleInstalledSelfCheckFallsBackToInstall(_ fault: InstalledSelfCheckFault)
    async throws
  {
    let fixture = try BundleFixture()
    let executor = RecordingBootstrapExecutor(rawProbe: fault.probeData(digest: fixture.digest))
    let coordinator = SSHRemoteHelperBootstrapCoordinator(
      bundleRootURL: fixture.root,
      executor: executor,
      randomHex: { String(repeating: "9", count: 32) }
    )

    _ = try await coordinator.start()

    #expect(
      await executor.roles == [
        .probe, .upload, .bootstrap, .bootstrap, .primary, .filesystem,
      ])
  }

  @Test func bootstrapLaunchFailureUsesFreshCleanupRoleAndPreservesInstall() async throws {
    let fixture = try BundleFixture()
    let executor = RecordingBootstrapExecutor(probe: .incompatible, failingRole: .bootstrap)
    let coordinator = SSHRemoteHelperBootstrapCoordinator(
      bundleRootURL: fixture.root,
      executor: executor,
      randomHex: { String(repeating: "8", count: 32) }
    )

    await #expect(throws: SSHRemoteHelperBootstrapError.preHandshakeUnavailable) {
      try await coordinator.start()
    }

    #expect(await executor.roles == [.probe, .upload, .bootstrap, .cleanup])
    #expect(await Set(executor.processIDs).count == 4)
    #expect(await Set(executor.processGroupIDs).count == 4)
  }

  @Test func invalidLocalBundleRefusesBeforeExecutorCall() async throws {
    let fixture = try BundleFixture(fault: .tampered)
    let executor = RecordingBootstrapExecutor(probe: .incompatible)
    let coordinator = SSHRemoteHelperBootstrapCoordinator(
      bundleRootURL: fixture.root,
      executor: executor,
      randomHex: { String(repeating: "f", count: 32) }
    )

    await #expect(throws: SSHRemoteHelperBootstrapError.invalidLocalManifest) {
      try await coordinator.start()
    }
    #expect(await executor.roles.isEmpty)
  }

  @Test func absentManifestPlatformIsDistinctAndSkipsDestinationMutation() async throws {
    let fixture = try BundleFixture()
    let executor = RecordingBootstrapExecutor(
      rawProbe: Data("Darwin\0arm64\0/home/test\0\0".utf8)
    )
    let coordinator = SSHRemoteHelperBootstrapCoordinator(
      bundleRootURL: fixture.root,
      executor: executor,
      randomHex: { String(repeating: "f", count: 32) }
    )

    await #expect(throws: SSHRemoteHelperBootstrapError.unsupportedPlatform) {
      try await coordinator.start()
    }
    #expect(await executor.roles == [.probe])
  }

  @Test func shellRendererQuotesInjectionShapedArguments() throws {
    let command = try SSHRemoteHelperShellCommand(
      script: "printf '%s' \"$1\"",
      arguments: ["x'; touch /tmp/pwn; printf '"]
    )

    #expect(command.text.contains("'x'\"'\"'; touch /tmp/pwn; printf '\"'\"''"))
    #expect(command.text.hasPrefix("sh -c "))
  }

  @Test func realBootstrapScriptAtomicallyInstallsVerifiedBundledHelper() async throws {
    let home = try TemporaryHome()
    let executor = LocalBootstrapExecutor(home: home.url)
    let coordinator = SSHRemoteHelperBootstrapCoordinator(
      bundleRootURL: Self.productionBundleRoot,
      executor: executor,
      randomHex: { String(repeating: "1", count: 32) }
    )

    _ = try await coordinator.start()

    let installed = home.url.appending(
      path: ".ibudo/bin/ibudo-remote/1.0/darwin-arm64/ibudo-remote")
    #expect(FileManager.default.isExecutableFile(atPath: installed.path))
    #expect(try Data(contentsOf: installed) == Data(contentsOf: Self.productionDarwinHelper))
  }

  @Test func failedCandidateSelfCheckPreservesInstalledHelperAndRemovesCandidate() async throws {
    let fixture = try InvalidSelfCheckBundleFixture()
    let home = try TemporaryHome()
    let directory = home.url.appending(path: ".ibudo/bin/ibudo-remote/1.0/darwin-arm64")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let installed = directory.appending(path: "ibudo-remote")
    let oldBytes = Data("old working helper".utf8)
    try oldBytes.write(to: installed)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: installed.path)
    let executor = LocalBootstrapExecutor(home: home.url)
    let coordinator = SSHRemoteHelperBootstrapCoordinator(
      bundleRootURL: fixture.root,
      executor: executor,
      randomHex: { String(repeating: "2", count: 32) }
    )

    await #expect(throws: SSHRemoteHelperBootstrapError.preHandshakeUnavailable) {
      try await coordinator.start()
    }

    #expect(try Data(contentsOf: installed) == oldBytes)
    #expect(
      !FileManager.default.fileExists(
        atPath: directory.appending(path: "ibudo-upload-" + String(repeating: "2", count: 32)).path
      ))
    #expect(await executor.roles == [.probe, .upload, .bootstrap, .cleanup])
  }

  @Test func readinessCleanupUsesMarkersAndNeverFollowsSymlinkedNamespaces() async throws {
    let home = try TemporaryHome()
    let root = home.url.appending(path: ".ibudo/bin/ibudo-remote")
    let helper = Self.productionDarwinHelper
    try installFixture(root: root, version: "0.1", helper: helper, marked: true)
    try installFixture(root: root, version: "0.2", helper: helper, marked: false)
    try installFixture(root: root, version: "0.3", helper: helper, marked: true)
    for index in 0...8 {
      try installFixture(root: root, version: "2.\(index)", helper: helper, marked: false)
    }

    let outside = home.url.appending(path: "outside")
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    let sentinel = outside.appending(path: "sentinel")
    try Data("keep".utf8).write(to: sentinel)
    try installSymlinkFixtures(root: root, helper: helper, outside: outside)
    try FileManager.default.createSymbolicLink(
      at: root.appending(path: "0.4"),
      withDestinationURL: outside
    )
    let ingress = home.url.appending(path: ".ibudo/run/ibudo-remote")
    try FileManager.default.createDirectory(at: ingress, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      at: ingress.appending(path: "ingress-" + String(repeating: "a", count: 32)),
      withDestinationURL: outside
    )

    let executor = LocalBootstrapExecutor(home: home.url)
    let coordinator = SSHRemoteHelperBootstrapCoordinator(
      bundleRootURL: Self.productionBundleRoot,
      executor: executor,
      randomHex: { String(repeating: "7", count: 32) }
    )
    let result = try await coordinator.start()
    let marker = root.appending(path: "1.0/darwin-arm64/.ibudo-success")
    #expect(!FileManager.default.fileExists(atPath: marker.path))
    await result.markTransportsReady()

    #expect(await executor.failures.isEmpty)
    #expect(FileManager.default.fileExists(atPath: sentinel.path))
    #expect(FileManager.default.fileExists(atPath: root.appending(path: "0.1").path))
    #expect(!FileManager.default.fileExists(atPath: root.appending(path: "0.2").path))
    #expect(!FileManager.default.fileExists(atPath: root.appending(path: "0.3").path))
    #expect(FileManager.default.fileExists(atPath: root.appending(path: "0.4").path))
    #expect(!FileManager.default.fileExists(atPath: root.appending(path: "2.5").path))
    #expect(FileManager.default.fileExists(atPath: root.appending(path: "2.6").path))
    #expect(try Data(contentsOf: marker) == Data("ibudo-remote-success-v1\n".utf8))
    let mode =
      try FileManager.default.attributesOfItem(atPath: marker.path)[.posixPermissions]
      as? NSNumber
    #expect(mode?.intValue == 0o600)
  }

  @Test(arguments: [NamespaceSymlinkFault.root, .appVersion, .platform])
  func symlinkedInstallChainRefusesWithoutFollowingOutside(_ fault: NamespaceSymlinkFault)
    async throws
  {
    let home = try TemporaryHome()
    let outside = home.url.appending(path: "outside")
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    let sentinel = outside.appending(path: "sentinel")
    try Data("keep".utf8).write(to: sentinel)
    try fault.install(home: home.url, outside: outside)
    let executor = LocalBootstrapExecutor(home: home.url, writesStdin: false)
    let coordinator = SSHRemoteHelperBootstrapCoordinator(
      bundleRootURL: Self.productionBundleRoot,
      executor: executor,
      randomHex: { String(repeating: "6", count: 32) }
    )

    await #expect(throws: SSHRemoteHelperBootstrapError.preHandshakeUnavailable) {
      try await coordinator.start()
    }

    #expect(FileManager.default.fileExists(atPath: sentinel.path))
  }

  @Test(arguments: [
    UnsafeInstalledLeaf.symlinkToDirectory,
    .directory,
    .fifo,
  ])
  func bootstrapNeverMovesCandidateThroughUnsafeInstalledLeaf(_ leaf: UnsafeInstalledLeaf)
    async throws
  {
    let home = try TemporaryHome()
    let platform = home.url.appending(
      path: ".ibudo/bin/ibudo-remote/1.0/darwin-arm64")
    try FileManager.default.createDirectory(at: platform, withIntermediateDirectories: true)
    let outside = home.url.appending(path: "outside")
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    let sentinel = outside.appending(path: "sentinel")
    try Data("keep".utf8).write(to: sentinel)
    let installed = platform.appending(path: "ibudo-remote")
    try leaf.install(at: installed, outside: outside)
    let executor = LocalBootstrapExecutor(home: home.url)
    let coordinator = SSHRemoteHelperBootstrapCoordinator(
      bundleRootURL: Self.productionBundleRoot,
      executor: executor,
      randomHex: { String(repeating: "3", count: 32) }
    )

    if leaf == .directory {
      await #expect(throws: SSHRemoteHelperBootstrapError.preHandshakeUnavailable) {
        try await coordinator.start()
      }
    } else {
      _ = try await coordinator.start()
      #expect(try Data(contentsOf: installed) == Data(contentsOf: Self.productionDarwinHelper))
    }

    #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path) == ["sentinel"])
  }

  private static var productionBundleRoot: URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appending(path: "Ibudo/remote-helpers")
  }

  private static var productionDarwinHelper: URL {
    productionBundleRoot.appending(path: "bin/ibudo-remote/darwin-arm64/ibudo-remote")
  }

  private func installFixture(root: URL, version: String, helper: URL, marked: Bool) throws {
    let platform = root.appending(path: "\(version)/darwin-arm64")
    try FileManager.default.createDirectory(at: platform, withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: helper, to: platform.appending(path: "ibudo-remote"))
    if marked {
      let marker = platform.appending(path: ".ibudo-success")
      try Data("ibudo-remote-success-v1\n".utf8).write(to: marker)
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: marker.path)
    }
  }

  private func installSymlinkFixtures(root: URL, helper: URL, outside: URL) throws {
    let markerPlatform = root.appending(path: "0.0/darwin-arm64")
    try FileManager.default.createDirectory(at: markerPlatform, withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: helper, to: markerPlatform.appending(path: "ibudo-remote"))
    try FileManager.default.createSymbolicLink(
      at: markerPlatform.appending(path: ".ibudo-success"),
      withDestinationURL: outside.appending(path: "sentinel")
    )

    let platformApp = root.appending(path: "0.0a")
    try FileManager.default.createDirectory(at: platformApp, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      at: platformApp.appending(path: "darwin-arm64"),
      withDestinationURL: outside
    )

    let helperPlatform = root.appending(path: "0.0b/darwin-arm64")
    try FileManager.default.createDirectory(at: helperPlatform, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      at: helperPlatform.appending(path: "ibudo-remote"),
      withDestinationURL: helper
    )
  }
}

enum BundleFault: CaseIterable {
  case missing, tampered, oversized, nonregular, symlink, wrongMode
  case ownerOnlyMode, groupExecutableMode, worldWritableMode, invalidManifest
}

enum NamespaceSymlinkFault: CaseIterable {
  case root, appVersion, platform

  func install(home: URL, outside: URL) throws {
    let root = home.appending(path: ".ibudo/bin/ibudo-remote")
    switch self {
    case .root:
      try FileManager.default.createDirectory(
        at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
      try FileManager.default.createSymbolicLink(at: root, withDestinationURL: outside)
    case .appVersion:
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      try FileManager.default.createSymbolicLink(
        at: root.appending(path: "1.0"), withDestinationURL: outside)
    case .platform:
      let app = root.appending(path: "1.0")
      try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
      try FileManager.default.createSymbolicLink(
        at: app.appending(path: "darwin-arm64"), withDestinationURL: outside)
    }
  }
}

enum UnsafeInstalledLeaf: CaseIterable {
  case symlinkToDirectory, directory, fifo

  func install(at url: URL, outside: URL) throws {
    switch self {
    case .symlinkToDirectory:
      try FileManager.default.createSymbolicLink(at: url, withDestinationURL: outside)
    case .directory:
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    case .fifo:
      guard mkfifo(url.path, 0o600) == 0 else {
        throw CocoaError(.fileWriteUnknown)
      }
    }
  }
}

enum InstalledSelfCheckFault: CaseIterable {
  case malformed, missingField, wrongDigest, wrongVersion, missingCapability

  func probeData(digest: String) -> Data {
    let check: String
    switch self {
    case .malformed:
      check = "not-json\n"
    case .missingField:
      check = "{\"helperName\":\"ibudo-remote\"}\n"
    case .wrongDigest:
      check = Self.valid(digest: String(repeating: "0", count: 64))
    case .wrongVersion:
      check = Self.valid(digest: digest, version: "9.0.0")
    case .missingCapability:
      check = Self.valid(digest: digest, capabilities: ["control", "filesystem.transport"])
    }
    return Data("Linux\0x86_64\0/home/test\0\(check)\0".utf8)
  }

  private static func valid(
    digest: String,
    version: String = "0.2.0",
    capabilities: [String] = ["control", "filesystem.transport", "remote_tool.ingress"]
  ) -> String {
    let encoded = capabilities.map { "\"\($0)\"" }.joined(separator: ",")
    return
      "{\"helperName\":\"ibudo-remote\",\"helperVersion\":\"\(version)\",\"protocolVersion\":1,\"platform\":\"linux-amd64\",\"buildDigest\":\"\(digest)\",\"capabilities\":[\(encoded)]}\n"
  }
}

final class BundleFixture {
  let root: URL
  let bytes = Data("verified helper".utf8)
  let digest: String
  let selfCheck: SSHRemoteHelperSelfCheck

  init(fault: BundleFault? = nil) throws {
    root = FileManager.default.temporaryDirectory
      .appending(path: "ibudo-bootstrap-tests-\(UUID().uuidString)")
    let artifact = root.appending(path: "bin/ibudo-remote/linux-amd64/ibudo-remote")
    try FileManager.default.createDirectory(
      at: artifact.deletingLastPathComponent(), withIntermediateDirectories: true)
    digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    if fault != .missing {
      if fault == .symlink {
        let target = root.appending(path: "target")
        try bytes.write(to: target)
        try FileManager.default.createSymbolicLink(at: artifact, withDestinationURL: target)
      } else if fault == .nonregular {
        try FileManager.default.createDirectory(at: artifact, withIntermediateDirectories: false)
      } else {
        let value =
          fault == .tampered
          ? Data("tampered".utf8)
          : fault == .oversized ? bytes + Data([0]) : bytes
        try value.write(to: artifact)
      }
      if fault != .symlink && fault != .nonregular {
        try FileManager.default.setAttributes(
          [.posixPermissions: Self.permissions(for: fault)],
          ofItemAtPath: artifact.path
        )
      }
    }
    let manifest =
      fault == .invalidManifest
      ? "{}"
      : """
      {"format":1,"appVersion":"1.0","helperVersion":"0.2.0","protocolVersion":1,"artifacts":[{"platform":"linux-amd64","path":"bin/ibudo-remote/linux-amd64/ibudo-remote","size":\(bytes.count),"sha256":"\(digest)","executable":true,"capabilities":["control","filesystem.transport","remote_tool.ingress"]}]}
      """
    try Data(manifest.utf8).write(to: root.appending(path: "helper-manifest.json"))
    selfCheck = SSHRemoteHelperSelfCheck(
      helperName: "ibudo-remote",
      helperVersion: "0.2.0",
      protocolVersion: 1,
      platform: .linuxAMD64,
      buildDigest: digest,
      capabilities: [.control, .filesystemTransport, .remoteToolIngress]
    )
  }

  deinit { try? FileManager.default.removeItem(at: root) }

  private static func permissions(for fault: BundleFault?) -> Int {
    switch fault {
    case .wrongMode: 0o644
    case .ownerOnlyMode: 0o700
    case .groupExecutableMode: 0o750
    case .worldWritableMode: 0o777
    default: 0o755
    }
  }
}

private final class InvalidSelfCheckBundleFixture {
  let root: URL

  init() throws {
    root = FileManager.default.temporaryDirectory
      .appending(path: "ibudo-invalid-self-check-\(UUID().uuidString)")
    let artifact = root.appending(path: "bin/ibudo-remote/darwin-arm64/ibudo-remote")
    try FileManager.default.createDirectory(
      at: artifact.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    let bytes = Data(
      """
      #!/bin/sh
      printf '%s\\n' '{"helperName":"ibudo-remote","helperVersion":"0.2.0","protocolVersion":1,"platform":"darwin-arm64","buildDigest":"0000000000000000000000000000000000000000000000000000000000000000","capabilities":["control","filesystem.transport","remote_tool.ingress"]}'
      """.utf8
    )
    try bytes.write(to: artifact)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: artifact.path)
    let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    let manifest = """
      {"format":1,"appVersion":"1.0","helperVersion":"0.2.0","protocolVersion":1,"artifacts":[{"platform":"darwin-arm64","path":"bin/ibudo-remote/darwin-arm64/ibudo-remote","size":\(bytes.count),"sha256":"\(digest)","executable":true,"capabilities":["control","filesystem.transport","remote_tool.ingress"]}]}
      """
    try Data(manifest.utf8).write(to: root.appending(path: "helper-manifest.json"))
  }

  deinit { try? FileManager.default.removeItem(at: root) }
}

private final class TemporaryHome: @unchecked Sendable {
  let url: URL

  init() throws {
    url = FileManager.default.temporaryDirectory
      .appending(path: "ibudo-bootstrap-home-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  }

  deinit { try? FileManager.default.removeItem(at: url) }
}

actor LocalBootstrapExecutor: SSHRemoteHelperProcessExecuting {
  private let home: URL
  private let writesStdin: Bool
  private let failAfterSuccessfulRole: SSHCapabilityProcessRole?
  private var nextPID: Int32 = 500
  private(set) var roles: [SSHCapabilityProcessRole] = []
  private(set) var failures: [String] = []

  init(
    home: URL,
    writesStdin: Bool = true,
    failAfterSuccessfulRole: SSHCapabilityProcessRole? = nil
  ) {
    self.home = home
    self.writesStdin = writesStdin
    self.failAfterSuccessfulRole = failAfterSuccessfulRole
  }

  func run(_ request: SSHRemoteHelperProcessRequest) async throws -> SSHRemoteHelperProcessOutput {
    roles.append(request.role)
    if request.role == .probe {
      return SSHRemoteHelperProcessOutput(
        stdout: Data("Darwin\0arm64\0\(home.path)\0\0".utf8),
        processID: allocatePID(),
        processGroupID: nextPID - 1
      )
    }
    let process = Process()
    let standardInput = Pipe()
    let standardOutput = Pipe()
    let standardError = Pipe()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", request.remoteCommand]
    process.environment = ["HOME": home.path, "PATH": SSHCapabilityEnvironmentPolicy.systemPath]
    process.standardInput = standardInput
    process.standardOutput = standardOutput
    process.standardError = standardError
    try process.run()
    if writesStdin, let stdin = request.stdin {
      try standardInput.fileHandleForWriting.write(contentsOf: stdin)
    }
    try standardInput.fileHandleForWriting.close()
    process.waitUntilExit()
    let stdout = try standardOutput.fileHandleForReading.readToEnd() ?? Data()
    let stderr = try standardError.fileHandleForReading.readToEnd() ?? Data()
    guard process.terminationStatus == 0 else {
      failures.append(String(decoding: stderr, as: UTF8.self))
      throw SSHRemoteHelperBootstrapError.preHandshakeUnavailable
    }
    if request.role == failAfterSuccessfulRole {
      throw SSHRemoteHelperBootstrapError.preHandshakeUnavailable
    }
    return SSHRemoteHelperProcessOutput(
      stdout: stdout,
      processID: process.processIdentifier,
      processGroupID: process.processIdentifier
    )
  }

  func start(_ request: SSHRemoteHelperProcessRequest) async throws
    -> any SSHRemoteHelperStreamingHandle
  {
    roles.append(request.role)
    let pid = allocatePID()
    return TestStreamingHandle(identity: request.role, processID: pid, processGroupID: pid)
  }

  private func allocatePID() -> Int32 {
    defer { nextPID += 1 }
    return nextPID
  }
}

actor RecordingBootstrapExecutor: SSHRemoteHelperProcessExecuting {
  enum Probe {
    case compatible(SSHRemoteHelperSelfCheck)
    case incompatible
  }

  private(set) var roles: [SSHCapabilityProcessRole] = []
  private(set) var commands: [String] = []
  private(set) var uploadedBytes: Data?
  private(set) var processIDs: [Int32] = []
  private(set) var processGroupIDs: [Int32] = []
  private(set) var startedHandles: [TestStreamingHandle] = []
  private let probeOutput: Data
  private let failingRole: SSHCapabilityProcessRole?
  private let executionFailure: BootstrapExecutionFailure
  private let unexpectedOutputRole: SSHCapabilityProcessRole?
  private var nextPID: Int32 = 100

  init(
    probe: Probe,
    failingRole: SSHCapabilityProcessRole? = nil,
    executionFailure: BootstrapExecutionFailure = .remoteUnavailable,
    unexpectedOutputRole: SSHCapabilityProcessRole? = nil
  ) {
    switch probe {
    case .compatible(let selfCheck):
      probeOutput = Self.probeData(selfCheck: selfCheck)
    case .incompatible:
      probeOutput = Self.probeData(selfCheck: nil)
    }
    self.failingRole = failingRole
    self.executionFailure = executionFailure
    self.unexpectedOutputRole = unexpectedOutputRole
  }

  init(rawProbe: Data) {
    probeOutput = rawProbe
    failingRole = nil
    executionFailure = .remoteUnavailable
    unexpectedOutputRole = nil
  }

  func run(_ request: SSHRemoteHelperProcessRequest) async throws -> SSHRemoteHelperProcessOutput {
    roles.append(request.role)
    commands.append(request.remoteCommand)
    if request.role == .upload { uploadedBytes = request.stdin }
    let pid = nextPID
    nextPID += 1
    processIDs.append(pid)
    processGroupIDs.append(pid)
    if request.role == failingRole { throw executionFailure.bootstrapError }
    let stdout =
      request.role == .probe
      ? probeOutput
      : request.role == unexpectedOutputRole ? Data("unexpected".utf8) : Data()
    return SSHRemoteHelperProcessOutput(
      stdout: stdout,
      processID: pid,
      processGroupID: pid
    )
  }

  func start(_ request: SSHRemoteHelperProcessRequest) async throws
    -> any SSHRemoteHelperStreamingHandle
  {
    roles.append(request.role)
    commands.append(request.remoteCommand)
    let pid = nextPID
    nextPID += 1
    processIDs.append(pid)
    processGroupIDs.append(pid)
    if request.role == failingRole { throw executionFailure.bootstrapError }
    let handle = TestStreamingHandle(identity: request.role, processID: pid, processGroupID: pid)
    startedHandles.append(handle)
    return handle
  }

  private static func probeData(selfCheck: SSHRemoteHelperSelfCheck?) -> Data {
    let check =
      selfCheck.map { value in
        let capabilities = value.capabilities.map { "\"\($0.rawValue)\"" }.joined(separator: ",")
        return Data(
          "{\"helperName\":\"\(value.helperName)\",\"helperVersion\":\"\(value.helperVersion)\",\"protocolVersion\":\(value.protocolVersion),\"platform\":\"\(value.platform.rawValue)\",\"buildDigest\":\"\(value.buildDigest)\",\"capabilities\":[\(capabilities)]}\n"
            .utf8)
      } ?? Data()
    return Data("Linux\0x86_64\0/home/test\0".utf8) + check + Data([0])
  }
}

enum BootstrapExecutionFailure: CaseIterable {
  case localProcessLaunchFailure
  case remoteUnavailable

  var bootstrapError: SSHRemoteHelperBootstrapError {
    switch self {
    case .localProcessLaunchFailure: .localProcessLaunchFailure
    case .remoteUnavailable: .preHandshakeUnavailable
    }
  }

  var diagnostic: SSHRemoteCapabilityDiagnostic {
    SSHRemoteHelperBootstrapCoordinator.diagnostic(for: bootstrapError)
  }
}

final class TestStreamingHandle: SSHRemoteHelperStreamingHandle, @unchecked Sendable {
  let role: SSHCapabilityProcessRole
  let processID: Int32
  let processGroupID: Int32
  private let lock = NSLock()
  private var cancelled = false

  var wasCancelled: Bool { lock.withLock { cancelled } }

  init(identity: SSHCapabilityProcessRole, processID: Int32, processGroupID: Int32) {
    role = identity
    self.processID = processID
    self.processGroupID = processGroupID
  }

  func cancel() { lock.withLock { cancelled = true } }

  func write(_: Data) async throws {}

  func read(maxBytes _: Int) async throws -> Data? { nil }

  func acceptHandshake() -> Bool { true }

  func closeStdin() async {}

  func waitUntilExit(before _: ContinuousClock.Instant) async -> Bool { true }

  func wait() async -> SSHCapabilityProcessResult {
    SSHCapabilityProcessResult(
      identity: SSHCapabilityProcessIdentity(
        paneContentID: "bootstrap-test",
        generation: SSHCapabilityConnectionGeneration(),
        role: role
      ),
      stdout: Data(),
      stderr: Data(),
      exitCode: 0,
      timedOut: false,
      cancelled: wasCancelled,
      stdoutTruncated: false,
      stderrTruncated: false,
      processID: processID,
      processGroupID: processGroupID,
      wasReaped: true,
      processGroupTerminated: true
    )
  }
}
