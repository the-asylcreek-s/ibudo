import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class SSHProfileEditorValidationTests: XCTestCase {
  func testFormDefaultsPortTo22() {
    XCTAssertEqual(SSHProfileEditorForm().port, "22")
  }

  func testEditorRequiresUsernameAndPort() {
    var form = SSHProfileEditorForm()
    form.displayName = "Production"
    form.address = "prod.example"

    XCTAssertThrowsError(try form.validatedDraft()) { error in
      XCTAssertEqual(error as? SSHProfileValidationError, .invalidUsername)
    }

    form.username = "deploy"
    form.port = ""

    XCTAssertThrowsError(try form.validatedDraft()) { error in
      XCTAssertEqual(error as? SSHProfileValidationError, .invalidPort)
    }
  }
}
