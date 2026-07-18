import Foundation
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

  func testArrayEditorsDoNotBindFieldsToTransientIndices() throws {
    let repositoryRoot = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    let source = try String(
      contentsOf: repositoryRoot.appendingPathComponent(
        "IbudoAppShell/SSH/SSHProfileEditorView.swift"
      ),
      encoding: .utf8
    )

    for unsafePattern in [
      "ForEach(editor.form.setEnv.indices",
      "ForEach(values.wrappedValue.indices",
      "editor.form.setEnv[index]",
      "values.wrappedValue[index]",
    ] {
      XCTAssertFalse(source.contains(unsafePattern), unsafePattern)
    }
  }

  func testArrayEditorRemovalDoesNotReadElementBindingsDuringMutation() throws {
    let repositoryRoot = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    let source = try String(
      contentsOf: repositoryRoot.appendingPathComponent(
        "IbudoAppShell/SSH/SSHProfileEditorView.swift"
      ),
      encoding: .utf8
    )

    XCTAssertFalse(source.contains("removeAll { $0.id == environment.id }"))
    XCTAssertFalse(source.contains("removeAll { $0.id == value.id }"))
  }
}
