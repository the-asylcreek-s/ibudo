import XCTest

final class ServerLoginStartupTests: XCTestCase {
  @MainActor
  func testFailedDisableShowsErrorAndCanBeRetried() {
    let service = FakeServerLoginService()
    var startup = ServerLoginStartup(service: service)

    startup.setEnabled(false)

    XCTAssertEqual(startup.errorMessage, "Could not turn off start at login. Try again.")
    guard case .enabled = startup.status else {
      return XCTFail("Failed unregistration should still show the registered status.")
    }

    service.failUnregister = false
    startup.setEnabled(false)

    XCTAssertEqual(service.unregisterCount, 2)
    XCTAssertNil(startup.errorMessage)
    guard case .notRegistered = startup.status else {
      return XCTFail("Successful retry should show the unregistered status.")
    }
  }
}

private final class FakeServerLoginService: ServerLoginService {
  var status: ServerLoginStatus = .enabled
  var failUnregister = true
  private(set) var unregisterCount = 0

  func register() throws { XCTFail("Disabling should only unregister the login agent.") }

  func unregister() throws {
    unregisterCount += 1
    if failUnregister { throw Failure.unregister }
    status = .notRegistered
  }

  func openLoginItems() { XCTFail("Disabling should not open Login Items.") }

  private enum Failure: LocalizedError {
    case unregister
    var errorDescription: String? { "Try again." }
  }
}
