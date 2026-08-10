import Darwin
import Foundation
import Testing

@testable import IbudoTerminalRuntime

@Suite struct LocalToolIntegrationInstallerSwiftPMTests {
  @Test func applicationBundleIdentifiersSelectTheirInstallationChannels() {
    #expect(LocalToolIntegrationChannel.application(bundleIdentifier: "com.ibudo.app") == .release)
    #expect(
      LocalToolIntegrationChannel.application(bundleIdentifier: "com.ibudo.app.debug") == .debug
    )
    #expect(LocalToolIntegrationChannel.application(bundleIdentifier: "com.example.other") == nil)
  }

  @Test func releaseDestinationUsesStableIntegrationRoot() {
    let home = URL(fileURLWithPath: "/tmp/ibudo-home", isDirectory: true)
    let installer = LocalToolIntegrationInstaller(
      bundledRootURL: URL(fileURLWithPath: "/tmp/bundled", isDirectory: true),
      homeDirectoryURL: home,
      channel: .release
    )

    #expect(
      installer.destinationURL(for: .nvim)
        == home.appending(path: ".ibudo/integrations/ibudo.nvim", directoryHint: .isDirectory)
    )
    #expect(
      installer.destinationURL(for: .tmux)
        == home.appending(path: ".ibudo/integrations/ibudo-tmux", directoryHint: .isDirectory)
    )
  }

  @Test func debugDestinationUsesIsolatedDevelopmentRoot() {
    let home = URL(fileURLWithPath: "/tmp/ibudo-home", isDirectory: true)
    let installer = LocalToolIntegrationInstaller(
      bundledRootURL: URL(fileURLWithPath: "/tmp/bundled", isDirectory: true),
      homeDirectoryURL: home,
      channel: .debug
    )

    #expect(
      installer.destinationURL(for: .nvim)
        == home.appending(
          path: ".ibudo/integrations/dev/ibudo.nvim",
          directoryHint: .isDirectory
        )
    )
    #expect(
      installer.destinationURL(for: .tmux)
        == home.appending(
          path: ".ibudo/integrations/dev/ibudo-tmux",
          directoryHint: .isDirectory
        )
    )
  }

  @Test func firstInstallationCopiesNestedFilesAndExecutablePermissions() throws {
    let fixture = try LocalToolIntegrationFixture()
    try fixture.writeBundledFile(
      integration: .nvim,
      relativePath: "plugin/ibudo.lua",
      contents: "return true",
      executable: false
    )
    try fixture.writeBundledFile(
      integration: .nvim,
      relativePath: "bin/helper",
      contents: "#!/bin/sh\nexit 0\n",
      executable: true
    )
    let installer = fixture.installer(channel: .release)

    #expect(try installer.install(.nvim) == .installed)
    #expect(
      try fixture.installedContents(
        channel: .release,
        integration: .nvim,
        relativePath: "plugin/ibudo.lua"
      ) == "return true"
    )
    #expect(
      fixture.isInstalledExecutable(
        channel: .release,
        integration: .nvim,
        relativePath: "bin/helper"
      )
    )
  }

  @Test func matchingInstallationDoesNotReplaceExistingTree() throws {
    let fixture = try LocalToolIntegrationFixture()
    try fixture.writeBundledFile(
      integration: .tmux,
      relativePath: "ibudo.tmux",
      contents: "exit 0",
      executable: true
    )
    let installer = fixture.installer(channel: .release)
    #expect(try installer.install(.tmux) == .installed)
    let identifier = try fixture.installedIdentifier(channel: .release, integration: .tmux)

    #expect(try installer.install(.tmux) == .unchanged)
    #expect(
      try fixture.installedIdentifier(channel: .release, integration: .tmux) == identifier
    )
  }

  @Test func changedInstallationReplacesTreeAndRemovesStaleFiles() throws {
    let fixture = try LocalToolIntegrationFixture()
    try fixture.writeBundledFile(
      integration: .nvim,
      relativePath: "plugin/ibudo.lua",
      contents: "old",
      executable: false
    )
    let installer = fixture.installer(channel: .debug)
    #expect(try installer.install(.nvim) == .installed)
    try fixture.writeInstalledFile(
      channel: .debug,
      integration: .nvim,
      relativePath: "stale.lua",
      contents: "stale"
    )
    try fixture.writeBundledFile(
      integration: .nvim,
      relativePath: "plugin/ibudo.lua",
      contents: "new",
      executable: false
    )

    #expect(try installer.install(.nvim) == .installed)
    #expect(
      try fixture.installedContents(
        channel: .debug,
        integration: .nvim,
        relativePath: "plugin/ibudo.lua"
      ) == "new"
    )
    #expect(
      !fixture.installedFileExists(
        channel: .debug,
        integration: .nvim,
        relativePath: "stale.lua"
      )
    )
  }

  @Test func executablePermissionChangeTriggersReplacement() throws {
    let fixture = try LocalToolIntegrationFixture()
    try fixture.writeBundledFile(
      integration: .tmux,
      relativePath: "ibudo.tmux",
      contents: "exit 0",
      executable: false
    )
    let installer = fixture.installer(channel: .release)
    #expect(try installer.install(.tmux) == .installed)
    #expect(
      !fixture.isInstalledExecutable(
        channel: .release,
        integration: .tmux,
        relativePath: "ibudo.tmux"
      )
    )
    try fixture.setBundledExecutable(
      integration: .tmux,
      relativePath: "ibudo.tmux"
    )

    #expect(try installer.install(.tmux) == .installed)
    #expect(
      fixture.isInstalledExecutable(
        channel: .release,
        integration: .tmux,
        relativePath: "ibudo.tmux"
      )
    )
  }

  @Test func destinationSymlinkIsRejectedWithoutChangingTarget() throws {
    let fixture = try LocalToolIntegrationFixture()
    try fixture.writeBundledFile(
      integration: .nvim,
      relativePath: "plugin/ibudo.lua",
      contents: "new",
      executable: false
    )
    let outside = try fixture.createOutsideDirectory(contents: "preserve")
    try fixture.createInstalledSymlink(
      channel: .release,
      integration: .nvim,
      destination: outside
    )

    #expect(throws: LocalToolIntegrationInstallationError.unsafeDestination) {
      try fixture.installer(channel: .release).install(.nvim)
    }
    #expect(
      try String(contentsOf: outside.appending(path: "marker"), encoding: .utf8) == "preserve")
  }

  @Test func destinationParentSymlinkIsRejectedWithoutWritingThroughIt() throws {
    let fixture = try LocalToolIntegrationFixture()
    try fixture.writeBundledFile(
      integration: .tmux,
      relativePath: "ibudo.tmux",
      contents: "exit 0",
      executable: true
    )
    let outside = try fixture.createOutsideDirectory(contents: "preserve")
    try fixture.createIbudoSymlink(destination: outside)

    #expect(throws: LocalToolIntegrationInstallationError.unsafeDestination) {
      try fixture.installer(channel: .release).install(.tmux)
    }
    #expect(!FileManager.default.fileExists(atPath: outside.appending(path: "integrations").path))
  }

  @Test func bundledSymlinkIsRejectedWithBoundedDiagnostic() throws {
    let fixture = try LocalToolIntegrationFixture()
    let outside = try fixture.createOutsideDirectory(contents: "outside")
    try fixture.createBundledSymlink(
      integration: .nvim,
      relativePath: "plugin/ibudo.lua",
      destination: outside.appending(path: "marker")
    )

    do {
      _ = try fixture.installer(channel: .release).install(.nvim)
      Issue.record("expected invalid bundled source")
    } catch let error as LocalToolIntegrationInstallationError {
      #expect(error == .invalidBundledSource)
      #expect(error.diagnosticCode == "invalid_bundled_source")
    }
  }

  @Test func unsupportedBundledFileIsRejectedWithBoundedDiagnostic() throws {
    let fixture = try LocalToolIntegrationFixture()
    try fixture.createBundledFIFO(
      integration: .tmux,
      relativePath: "runtime.pipe"
    )

    do {
      _ = try fixture.installer(channel: .release).install(.tmux)
      Issue.record("expected invalid bundled source")
    } catch let error as LocalToolIntegrationInstallationError {
      #expect(error == .invalidBundledSource)
      #expect(error.diagnosticCode == "invalid_bundled_source")
    }
  }

  @Test func updatePreservesOtherIntegrationAndChannel() throws {
    let fixture = try LocalToolIntegrationFixture()
    try fixture.writeBundledFile(
      integration: .nvim,
      relativePath: "plugin/ibudo.lua",
      contents: "old-nvim",
      executable: false
    )
    try fixture.writeBundledFile(
      integration: .tmux,
      relativePath: "ibudo.tmux",
      contents: "stable-tmux",
      executable: true
    )
    #expect(try fixture.installer(channel: .release).install(.nvim) == .installed)
    #expect(try fixture.installer(channel: .release).install(.tmux) == .installed)
    #expect(try fixture.installer(channel: .debug).install(.nvim) == .installed)
    #expect(try fixture.installer(channel: .debug).install(.tmux) == .installed)
    try fixture.writeBundledFile(
      integration: .nvim,
      relativePath: "plugin/ibudo.lua",
      contents: "new-nvim",
      executable: false
    )

    #expect(try fixture.installer(channel: .release).install(.nvim) == .installed)
    #expect(
      try fixture.installedContents(
        channel: .release,
        integration: .tmux,
        relativePath: "ibudo.tmux"
      ) == "stable-tmux"
    )
    #expect(
      try fixture.installedContents(
        channel: .debug,
        integration: .nvim,
        relativePath: "plugin/ibudo.lua"
      ) == "old-nvim"
    )
    #expect(
      try fixture.installedContents(
        channel: .debug,
        integration: .tmux,
        relativePath: "ibudo.tmux"
      ) == "stable-tmux"
    )
  }

  @Test func replacementFailurePreservesInstalledTreeAndRemovesStaging() throws {
    let fixture = try LocalToolIntegrationFixture()
    try fixture.writeBundledFile(
      integration: .tmux,
      relativePath: "ibudo.tmux",
      contents: "old",
      executable: true
    )
    #expect(try fixture.installer(channel: .debug).install(.tmux) == .installed)
    try fixture.writeBundledFile(
      integration: .tmux,
      relativePath: "ibudo.tmux",
      contents: "new",
      executable: true
    )
    let failing = fixture.installer(
      channel: .debug,
      replaceItem: { _, _ in
        throw CocoaError(.fileWriteUnknown)
      })

    #expect(throws: LocalToolIntegrationInstallationError.replacementFailed) {
      try failing.install(.tmux)
    }
    #expect(
      try fixture.installedContents(
        channel: .debug,
        integration: .tmux,
        relativePath: "ibudo.tmux"
      ) == "old"
    )
    #expect(try fixture.stagingEntries(channel: .debug, integration: .tmux).isEmpty)
  }

  @Test func stagedCopyMustMatchBundledSourceBeforeInstallation() throws {
    let fixture = try LocalToolIntegrationFixture()
    try fixture.writeBundledFile(
      integration: .nvim,
      relativePath: "plugin/ibudo.lua",
      contents: "expected",
      executable: false
    )
    let corrupting = fixture.installer(
      channel: .release,
      copyItem: { _, staging in
        let file = staging.appending(path: "plugin/ibudo.lua")
        try FileManager.default.createDirectory(
          at: file.deletingLastPathComponent(),
          withIntermediateDirectories: true
        )
        try Data("corrupt".utf8).write(to: file)
      })

    #expect(throws: LocalToolIntegrationInstallationError.stagingVerificationFailed) {
      try corrupting.install(.nvim)
    }
    #expect(
      !FileManager.default.fileExists(
        atPath: corrupting.destinationURL(for: .nvim).path
      )
    )
    #expect(try fixture.stagingEntries(channel: .release, integration: .nvim).isEmpty)
  }

  @Test func stagingFailureIsBoundedAndLeavesNoInstallation() throws {
    let fixture = try LocalToolIntegrationFixture()
    try fixture.writeBundledFile(
      integration: .tmux,
      relativePath: "ibudo.tmux",
      contents: "expected",
      executable: true
    )
    let failing = fixture.installer(
      channel: .release,
      copyItem: { _, _ in
        throw CocoaError(.fileWriteUnknown)
      })

    #expect(throws: LocalToolIntegrationInstallationError.stagingFailed) {
      try failing.install(.tmux)
    }
    #expect(!FileManager.default.fileExists(atPath: failing.destinationURL(for: .tmux).path))
    #expect(try fixture.stagingEntries(channel: .release, integration: .tmux).isEmpty)
  }

  @Test func initialCommitFailureLeavesNoInstallation() throws {
    let fixture = try LocalToolIntegrationFixture()
    try fixture.writeBundledFile(
      integration: .nvim,
      relativePath: "plugin/ibudo.lua",
      contents: "expected",
      executable: false
    )
    let failing = fixture.installer(
      channel: .debug,
      replaceItem: { _, _ in
        throw CocoaError(.fileWriteUnknown)
      })

    #expect(throws: LocalToolIntegrationInstallationError.replacementFailed) {
      try failing.install(.nvim)
    }
    #expect(!FileManager.default.fileExists(atPath: failing.destinationURL(for: .nvim).path))
    #expect(try fixture.stagingEntries(channel: .debug, integration: .nvim).isEmpty)
  }

  @Test func debugApplicationInstallsBothIntegrationsOnlyIntoDev() throws {
    let fixture = try LocalToolIntegrationFixture()
    try fixture.writeBundledFile(
      integration: .nvim,
      relativePath: "plugin/ibudo.lua",
      contents: "nvim",
      executable: false
    )
    try fixture.writeBundledFile(
      integration: .tmux,
      relativePath: "ibudo.tmux",
      contents: "tmux",
      executable: true
    )

    let failures = LocalToolIntegrationApplicationInstaller.install(
      bundleIdentifier: "com.ibudo.app.debug",
      resourceURL: fixture.resources,
      homeDirectoryURL: fixture.home,
      isRunningUnderTests: false
    )

    #expect(failures.isEmpty)
    #expect(
      fixture.installedFileExists(
        channel: .debug,
        integration: .nvim,
        relativePath: "plugin/ibudo.lua"
      )
    )
    #expect(
      fixture.installedFileExists(
        channel: .debug,
        integration: .tmux,
        relativePath: "ibudo.tmux"
      )
    )
    #expect(
      !FileManager.default.fileExists(
        atPath: fixture.installer(channel: .release).destinationURL(for: .nvim).path
      )
    )
  }

  @Test func hostedTestsSkipRealHomeInstallation() throws {
    let fixture = try LocalToolIntegrationFixture()

    let failures = LocalToolIntegrationApplicationInstaller.install(
      bundleIdentifier: "com.ibudo.app.debug",
      resourceURL: fixture.resources,
      homeDirectoryURL: fixture.home,
      isRunningUnderTests: true
    )

    #expect(failures.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: fixture.home.appending(path: ".ibudo").path))
  }

  @Test func oneInvalidIntegrationDoesNotBlockTheOther() throws {
    let fixture = try LocalToolIntegrationFixture()
    try fixture.writeBundledFile(
      integration: .tmux,
      relativePath: "ibudo.tmux",
      contents: "tmux",
      executable: true
    )

    let failures = LocalToolIntegrationApplicationInstaller.install(
      bundleIdentifier: "com.ibudo.app",
      resourceURL: fixture.resources,
      homeDirectoryURL: fixture.home,
      isRunningUnderTests: false
    )

    #expect(
      failures
        == [
          LocalToolIntegrationInstallationFailure(
            channel: .release,
            integration: .nvim,
            diagnosticCode: "invalid_bundled_source"
          )
        ]
    )
    #expect(
      fixture.installedFileExists(
        channel: .release,
        integration: .tmux,
        relativePath: "ibudo.tmux"
      )
    )
  }
}

private final class LocalToolIntegrationFixture: @unchecked Sendable {
  let root: URL
  let resources: URL
  let bundled: URL
  let home: URL

  init() throws {
    root = FileManager.default.temporaryDirectory
      .appending(path: "ibudo-local-integrations-\(UUID().uuidString)", directoryHint: .isDirectory)
    resources = root.appending(path: "resources", directoryHint: .isDirectory)
    bundled = resources.appending(path: "tool-integrations", directoryHint: .isDirectory)
    home = root.appending(path: "home", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: bundled, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  }

  deinit { try? FileManager.default.removeItem(at: root) }

  func installer(channel: LocalToolIntegrationChannel) -> LocalToolIntegrationInstaller {
    LocalToolIntegrationInstaller(
      bundledRootURL: bundled,
      homeDirectoryURL: home,
      channel: channel
    )
  }

  func installer(
    channel: LocalToolIntegrationChannel,
    replaceItem: @escaping @Sendable (URL, URL) throws -> Void
  ) -> LocalToolIntegrationInstaller {
    LocalToolIntegrationInstaller(
      bundledRootURL: bundled,
      homeDirectoryURL: home,
      channel: channel,
      replaceItem: replaceItem
    )
  }

  func installer(
    channel: LocalToolIntegrationChannel,
    copyItem: @escaping @Sendable (URL, URL) throws -> Void
  ) -> LocalToolIntegrationInstaller {
    LocalToolIntegrationInstaller(
      bundledRootURL: bundled,
      homeDirectoryURL: home,
      channel: channel,
      copyItem: copyItem,
      replaceItem: { destination, staging in
        _ = try FileManager.default.replaceItemAt(destination, withItemAt: staging)
      }
    )
  }

  func writeBundledFile(
    integration: LocalToolIntegration,
    relativePath: String,
    contents: String,
    executable: Bool
  ) throws {
    let file = bundled.appending(path: integration.rawValue).appending(path: relativePath)
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try Data(contents.utf8).write(to: file)
    try FileManager.default.setAttributes(
      [.posixPermissions: executable ? 0o755 : 0o644],
      ofItemAtPath: file.path
    )
  }

  func installedContents(
    channel: LocalToolIntegrationChannel,
    integration: LocalToolIntegration,
    relativePath: String
  ) throws -> String {
    let url = installer(channel: channel).destinationURL(for: integration)
      .appending(path: relativePath)
    return try String(contentsOf: url, encoding: .utf8)
  }

  func isInstalledExecutable(
    channel: LocalToolIntegrationChannel,
    integration: LocalToolIntegration,
    relativePath: String
  ) -> Bool {
    let url = installer(channel: channel).destinationURL(for: integration)
      .appending(path: relativePath)
    return FileManager.default.isExecutableFile(atPath: url.path)
  }

  func installedIdentifier(
    channel: LocalToolIntegrationChannel,
    integration: LocalToolIntegration
  ) throws -> UInt64 {
    let attributes = try FileManager.default.attributesOfItem(
      atPath: installer(channel: channel).destinationURL(for: integration).path
    )
    return try #require(attributes[.systemFileNumber] as? UInt64)
  }

  func writeInstalledFile(
    channel: LocalToolIntegrationChannel,
    integration: LocalToolIntegration,
    relativePath: String,
    contents: String
  ) throws {
    let file = installer(channel: channel).destinationURL(for: integration)
      .appending(path: relativePath)
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try Data(contents.utf8).write(to: file)
  }

  func installedFileExists(
    channel: LocalToolIntegrationChannel,
    integration: LocalToolIntegration,
    relativePath: String
  ) -> Bool {
    FileManager.default.fileExists(
      atPath: installer(channel: channel).destinationURL(for: integration)
        .appending(path: relativePath).path
    )
  }

  func setBundledExecutable(
    integration: LocalToolIntegration,
    relativePath: String
  ) throws {
    let file = bundled.appending(path: integration.rawValue).appending(path: relativePath)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
  }

  func createOutsideDirectory(contents: String) throws -> URL {
    let outside = root.appending(path: "outside", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    try Data(contents.utf8).write(to: outside.appending(path: "marker"))
    return outside
  }

  func createInstalledSymlink(
    channel: LocalToolIntegrationChannel,
    integration: LocalToolIntegration,
    destination: URL
  ) throws {
    let path = installer(channel: channel).destinationURL(for: integration)
    try FileManager.default.createDirectory(
      at: path.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try FileManager.default.createSymbolicLink(at: path, withDestinationURL: destination)
  }

  func createIbudoSymlink(destination: URL) throws {
    try FileManager.default.createSymbolicLink(
      at: home.appending(path: ".ibudo"),
      withDestinationURL: destination
    )
  }

  func createBundledSymlink(
    integration: LocalToolIntegration,
    relativePath: String,
    destination: URL
  ) throws {
    let path = bundled.appending(path: integration.rawValue).appending(path: relativePath)
    try FileManager.default.createDirectory(
      at: path.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try FileManager.default.createSymbolicLink(at: path, withDestinationURL: destination)
  }

  func createBundledFIFO(
    integration: LocalToolIntegration,
    relativePath: String
  ) throws {
    let path = bundled.appending(path: integration.rawValue).appending(path: relativePath)
    try FileManager.default.createDirectory(
      at: path.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    guard mkfifo(path.path, 0o600) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
  }

  func stagingEntries(
    channel: LocalToolIntegrationChannel,
    integration: LocalToolIntegration
  ) throws -> [String] {
    let directory = installer(channel: channel).destinationURL(for: integration)
      .deletingLastPathComponent()
    return try FileManager.default.contentsOfDirectory(atPath: directory.path)
      .filter { $0.hasPrefix(".\(integration.rawValue)-install-") }
  }
}
