import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoDebug

@MainActor
final class SSHSecretInsertionProductionCompositionIntegrationTests: XCTestCase {
  func testHostedAppInstallsBothAsyncActionsWithoutDefaultBindings() throws {
    let runtime = try XCTUnwrap(IbudoApp.sshSecretInsertionProductionRuntime)
    let cases: [(ActionID, String)] = [
      (SSHSecretInsertionActionID.loginPassword, "Insert SSH Login Password"),
      (SSHSecretInsertionActionID.privateKeyPassphrase, "Insert SSH Key Passphrase"),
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
