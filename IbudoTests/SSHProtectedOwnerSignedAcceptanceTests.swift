import Foundation
import IbudoCore
import IbudoTerminalRuntime
import XCTest

@MainActor
final class SSHProtectedOwnerSignedAcceptanceTests: XCTestCase {
  func testSignedHostDeliversOnceAndCancelsFreshProtectedPreflight() async throws {
    let environment = ProcessInfo.processInfo.environment
    try XCTSkipUnless(
      environment["IBUDO_SSH_PROTECTED_OWNER_ACCEPTANCE"] == "1",
      "Set IBUDO_SSH_PROTECTED_OWNER_ACCEPTANCE=1 to run signed protected-owner acceptance.")
    guard Bundle.main.bundleIdentifier == "com.ibudo.app.debug" else {
      return XCTFail("Protected-owner acceptance requires the signed IbudoDebug app host.")
    }
    let resourcePath = try XCTUnwrap(
      environment["IBUDO_SSH_PROTECTED_OWNER_RESOURCE_FILE"],
      "An explicit managed connection resource file is required.")
    let socketPath = try XCTUnwrap(
      environment["IBUDO_SSH_PROTECTED_OWNER_SOCKET_PATH"],
      "An explicit local protected-owner socket path is required.")
    let resource: ServerSSHConnectionResource
    do {
      resource = try JSONDecoder().decode(
        ServerSSHConnectionResource.self,
        from: Data(contentsOf: URL(fileURLWithPath: resourcePath)))
    } catch {
      // Resource contents and connection identifiers must not enter test output.
      return XCTFail("The supplied managed connection resource file could not be decoded.")
    }
    let resourceData = try JSONEncoder().encode(resource)
    var header = try XCTUnwrap(
      JSONSerialization.jsonObject(with: resourceData) as? [String: Any])
    header["purpose"] = SSHCredentialPurpose.administratorPassword.rawValue
    let payload = try JSONSerialization.data(withJSONObject: header)
    let helperBundle = Bundle.main.bundleURL.appendingPathComponent(
      "Contents/Helpers/IbudoTerminalServer.app", isDirectory: true)
    guard FileManager.default.fileExists(atPath: helperBundle.path) else {
      return XCTFail("The signed app host must contain its packaged terminal server.")
    }

    // The caller prepares a reader on this exact managed connection before opting in.
    let connection: SSHProtectedOwnerConnection
    do {
      connection = try await Task.detached {
        try SSHProtectedOwnerConnection(
          socketPath: socketPath, resource: payload, expectedServerBundle: helperBundle)
      }.value
    } catch {
      let failure = error as NSError
      return XCTFail("Protected preflight failed: \(failure.domain) code=\(failure.code)")
    }
    defer { connection.cancel() }
    let marker = Data("IBUDO_OWNER_PROBE".utf8)
    let delivery = await Task.detached { connection.deliver(marker) }.value
    XCTAssertEqual(delivery, .delivered)
    XCTAssertEqual(connection.deliver(marker), .unavailable)
    connection.cancel()

    let cancelledConnection = try await Task.detached {
      try SSHProtectedOwnerConnection(
        socketPath: socketPath, resource: payload, expectedServerBundle: helperBundle)
    }.value
    defer { cancelledConnection.cancel() }
    cancelledConnection.cancel()
    XCTAssertEqual(cancelledConnection.deliver(marker), .unavailable)
  }
}
