import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoDebug

@MainActor
final class SSHSecretInsertionProductionCompositionIntegrationTests: XCTestCase {
  func testHostedAppInstallsSecretInsertionActionsWithoutDefaultBindings() throws {
    let runtime = try XCTUnwrap(IbudoApp.sshSecretInsertionProductionRuntime)
    let cases: [(ActionID, String)] = [
      (SSHSecretInsertionActionID.loginPassword, "Insert SSH Login Password"),
      (SSHSecretInsertionActionID.privateKeyPassphrase, "Insert SSH Key Passphrase"),
      (
        SSHSecretInsertionActionID.administratorPassword,
        "Insert SSH Administrator Password"
      ),
    ]

    for (actionID, title) in cases {
      let descriptor = try XCTUnwrap(runtime.descriptor(for: actionID))
      XCTAssertEqual(descriptor.title, title)
      XCTAssertEqual(descriptor.context, .sshPane)
      XCTAssertNotNil(descriptor.asyncHandler)
      XCTAssertTrue(descriptor.payloadSchema.fields.isEmpty)
      XCTAssertFalse(descriptor.recordsActivity)
      XCTAssertNil(runtime.shortcutMap.primaryBinding(for: actionID))
    }
  }
}
