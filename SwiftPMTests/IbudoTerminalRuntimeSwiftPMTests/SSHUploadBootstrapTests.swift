import Foundation
import IbudoCore
@testable import IbudoTerminalRuntime
import Testing

@Suite struct SSHUploadBootstrapTests {
  @Test func factoryUsesInstalledHelperAndSeparateUploadProcesses() async throws {
    let fixture = try BundleFixture()
    let executor = RecordingBootstrapExecutor(probe: .compatible(fixture.selfCheck))
    let result = try await SSHRemoteHelperBootstrapCoordinator(
      bundleRootURL: fixture.root, executor: executor
    ).start()
    let factory = try #require(result.startUpload)
    let upload = try await factory(.upload)
    let home = try await factory(.home)
    #expect(upload.role == .upload)
    #expect(home.role == .upload)
    #expect(upload.processID != home.processID)
    let commands = await executor.commands
    #expect(commands[commands.count - 2].contains("internal-upload"))
    #expect(commands.last!.contains("internal-upload-home"))
    #expect(!commands.last!.contains("serve --stdio"))
    #expect(commands.last!.contains("$HOME/.ibudo/bin/ibudo-remote/$1/$2/ibudo-remote"))
  }
}
