import Foundation
import XCTest

@testable import IbudoTerminalRuntime

final class SSHProtectedOwnerPeerSwiftPMTests: XCTestCase {
  /// Must match TerminalServer `serverInstall`: `<state dir>-versions/<hex code directory hash>/<bundle>`.
  func testInstalledExecutableFollowsTheServerInstallLayout() {
    let executable = SSHProtectedOwnerPeer.installedExecutable(
      expectedBundle: URL(
        fileURLWithPath: "/Applications/Ibudo.app/Contents/Helpers/IbudoServer.app"),
      expectedExecutable: URL(
        fileURLWithPath:
          "/Applications/Ibudo.app/Contents/Helpers/IbudoServer.app/Contents/MacOS/IbudoServer"),
      stateDirectory: URL(fileURLWithPath: "/Users/me/Library/Application Support/Ibudo/server/"),
      codeDirectoryHash: Data([0x30, 0x28, 0x0d, 0x2b, 0xff]))

    XCTAssertEqual(
      executable.path,
      "/Users/me/Library/Application Support/Ibudo/server-versions/30280d2bff/IbudoServer.app/Contents/MacOS/IbudoServer"
    )
  }
}
