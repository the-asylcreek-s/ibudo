import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class AppShellSSHPickerTests: XCTestCase {
  func testSubmitBuildsSSHNewPaneActionPayload() throws {
    var state = SSHPickerState(
      host: "prod",
      user: "deploy",
      port: "2222"
    )
    let recorder = SSHPickerDispatchRecorder()

    state.submit(dispatch: recorder.dispatch, close: recorder.close)

    XCTAssertEqual(
      recorder.requests,
      [
        ActionRequest(
          id: "ssh.new_pane",
          payload: [
            "host": .string("prod"),
            "user": .string("deploy"),
            "port": .number(2222),
          ])
      ])
    XCTAssertEqual(recorder.closeCount, 1)
    XCTAssertNil(state.failureMessage)
  }

  func testSubmitRequiresValidHostBeforeDispatch() {
    var state = SSHPickerState(host: "-oProxyCommand=bad")
    let recorder = SSHPickerDispatchRecorder()

    state.submit(dispatch: recorder.dispatch, close: recorder.close)

    XCTAssertTrue(recorder.requests.isEmpty)
    XCTAssertEqual(recorder.closeCount, 0)
    XCTAssertEqual(state.failureMessage, "SSH host is invalid.")
  }

  func testSubmitRequiresValidPortBeforeDispatch() {
    var state = SSHPickerState(host: "prod", port: "70000")
    let recorder = SSHPickerDispatchRecorder()

    state.submit(dispatch: recorder.dispatch, close: recorder.close)

    XCTAssertTrue(recorder.requests.isEmpty)
    XCTAssertEqual(recorder.closeCount, 0)
    XCTAssertEqual(state.failureMessage, "SSH port is invalid.")
  }
}

private final class SSHPickerDispatchRecorder {
  private(set) var requests: [ActionRequest] = []
  private(set) var closeCount = 0

  func dispatch(_ request: ActionRequest) -> ActionDispatchResult {
    requests.append(request)
    return .succeeded(ActionDispatchReceipt(actionID: request.id))
  }

  func close() {
    closeCount += 1
  }
}
