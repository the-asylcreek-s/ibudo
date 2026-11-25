import XCTest

final class ServerLoginStartupTests: XCTestCase {
  @MainActor
  func testFailedDisableShowsErrorAndCanBeRetried() {
    let service = FakeServerLoginService(status: .enabled)
    service.unregisterError = Failure.retry
    var startup = ServerLoginStartup(service: service)

    startup.setEnabled(false)

    XCTAssertEqual(startup.errorMessage, "Could not turn off start at login. Try again.")
    guard case .enabled = startup.status else {
      return XCTFail("Failed unregistration should still show the registered status.")
    }

    service.unregisterError = nil
    startup.setEnabled(false)

    XCTAssertEqual(service.unregisterCount, 2)
    XCTAssertNil(startup.errorMessage)
    guard case .notRegistered = startup.status else {
      return XCTFail("Successful retry should show the unregistered status.")
    }
  }

  @MainActor
  func testEnableBlockedByBackgroundSettingShowsApprovalInsteadOfRawError() {
    let service = FakeServerLoginService(status: .notRegistered)
    service.registerError = CocoaError(.fileWriteNoPermission)
    service.statusAfterRegister = .requiresApproval
    var startup = ServerLoginStartup(service: service)

    startup.setEnabled(true)

    XCTAssertNil(startup.errorMessage)
    guard case .requiresApproval = startup.status else {
      return XCTFail("A blocked registration should show that approval is needed.")
    }
  }

  @MainActor
  func testRefreshClearsErrorOnceTheRequestSettles() {
    let service = FakeServerLoginService(status: .notRegistered)
    service.registerError = Failure.retry
    var startup = ServerLoginStartup(service: service)

    startup.setEnabled(true)
    XCTAssertEqual(startup.errorMessage, "Could not turn on start at login. Try again.")

    startup.refresh()
    XCTAssertNotNil(startup.errorMessage, "An unchanged status keeps the error.")

    service.status = .enabled
    startup.refresh()

    XCTAssertNil(startup.errorMessage)
    guard case .enabled = startup.status else {
      return XCTFail("Refresh should show the approved status.")
    }
  }
}

private enum Failure: LocalizedError {
  case retry
  var errorDescription: String? { "Try again." }
}

private final class FakeServerLoginService: ServerLoginService {
  var status: ServerLoginStatus
  var registerError: Error?
  var unregisterError: Error?
  var statusAfterRegister: ServerLoginStatus?
  private(set) var unregisterCount = 0

  init(status: ServerLoginStatus) {
    self.status = status
  }

  func register() throws {
    if let statusAfterRegister { status = statusAfterRegister }
    if let registerError { throw registerError }
    status = .enabled
  }

  func unregister() throws {
    unregisterCount += 1
    if let unregisterError { throw unregisterError }
    status = .notRegistered
  }

  func openLoginItems() { XCTFail("Changing the setting should not open Login Items.") }
}
