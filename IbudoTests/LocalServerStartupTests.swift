import IbudoAppShell
import IbudoCore
import XCTest

@testable import IbudoTerminalRuntime

@MainActor
final class LocalServerStartupTests: XCTestCase {
  func testWorkspaceWaitsForStorageBinding() async {
    let bindingStarted = expectation(description: "storage binding started")
    var readyCalls = 0
    var finishBinding: CheckedContinuation<Void, Never>?
    let startup = LocalServerStartup(
      ensureRunning: { false }, restartServer: {},
      prepareStorage: {
        await withCheckedContinuation { continuation in
          finishBinding = continuation
          bindingStarted.fulfill()
        }
      })
    startup.didBecomeReady = { readyCalls += 1 }

    startup.begin()
    await fulfillment(of: [bindingStarted], timeout: 1)
    guard let finishBinding else { return }
    XCTAssertEqual(startup.phase, .starting)
    XCTAssertEqual(readyCalls, 0)
    finishBinding.resume()
    await settle { startup.phase == nil }
    XCTAssertNil(startup.phase)
    XCTAssertEqual(readyCalls, 1)
  }

  func testIncompatibleServerRestartBindsBeforeOpeningWorkspace() async {
    var calls: [String] = []
    let startup = LocalServerStartup(
      ensureRunning: {
        calls.append("ensure")
        throw LocalServerService.IncompatibleServer()
      },
      restartServer: { calls.append("restart") },
      prepareStorage: { calls.append("bind") })
    startup.didRestart.append { calls.append("invalidate") }
    startup.didBecomeReady = { calls.append("refresh profiles") }

    startup.begin()
    await settle { startup.phase == .incompatible }
    XCTAssertEqual(startup.phase, .incompatible)
    XCTAssertEqual(calls, ["ensure"])

    startup.restart()
    await settle { startup.phase == nil }
    XCTAssertNil(startup.phase)
    XCTAssertEqual(calls, ["ensure", "restart", "invalidate", "bind", "refresh profiles"])
  }

  func testStorageBindingOwnedByAnotherCopyRequiresRestart() async {
    var calls: [String] = []
    let message = "Storage binding requires the direct owning GUI."
    let startup = LocalServerStartup(
      ensureRunning: { false },
      restartServer: { calls.append("restart") })
    startup.begin(prepareWorkspace: {
      calls.append("bind")
      if calls == ["bind"] {
        throw ServerServiceError.remote(code: "local_owner_required", message: message)
      }
    })

    await settle { startup.phase != .starting }
    XCTAssertEqual(startup.phase, .ownedByAnotherCopy)
    XCTAssertEqual(calls, ["bind"])

    startup.restart()
    await settle { startup.phase == nil }
    XCTAssertNil(startup.phase)
    XCTAssertEqual(calls, ["bind", "restart", "bind"])
  }

  func testOwnerAuthorizationFailureAfterRestartShowsServerMessage() async {
    var bindingAttempts = 0
    let message = "This GUI still cannot bind storage."
    let startup = LocalServerStartup(
      ensureRunning: { false }, restartServer: {},
      prepareStorage: {
        bindingAttempts += 1
        throw ServerServiceError.remote(code: "local_owner_required", message: message)
      })

    startup.begin()
    await settle { startup.phase != .starting }
    XCTAssertEqual(startup.phase, .ownedByAnotherCopy)

    startup.restart()
    await settle { startup.phase != .starting }
    XCTAssertEqual(startup.phase, .failed(message))
    XCTAssertEqual(bindingAttempts, 2)
  }

  func testBindingFailureKeepsWorkspaceClosedAndRetryBindsAgain() async {
    var attempts = 0
    let startup = LocalServerStartup(
      ensureRunning: { false }, restartServer: {},
      prepareStorage: {
        attempts += 1
        if attempts == 1 { throw BindingFailure() }
      })

    startup.begin()
    await settle { startup.phase != .starting }
    XCTAssertEqual(startup.phase, .failed("Storage binding failed."))

    startup.start()
    await settle { startup.phase == nil }
    XCTAssertNil(startup.phase)
    XCTAssertEqual(attempts, 2)
  }

  func testKeepingCompatibleOutdatedServerStillBindsStorage() async {
    var bindings = 0
    let startup = LocalServerStartup(
      ensureRunning: { true }, restartServer: {},
      prepareStorage: { bindings += 1 })

    startup.begin()
    await settle { startup.phase == .outdated }
    XCTAssertEqual(startup.phase, .outdated)
    startup.keepRunning()
    await settle { startup.phase == nil }
    XCTAssertNil(startup.phase)
    XCTAssertEqual(bindings, 1)
  }

  func testOutdatedServerWithoutSessionMethodsRequiresExplicitRestart() async {
    var calls: [String] = []
    let startup = LocalServerStartup(
      ensureRunning: { true },
      restartServer: { calls.append("restart") },
      prepareStorage: { calls.append("bind") },
      checkOutdatedServer: { throw ManagedSSHServerBootstrap.SessionMethodsMissing() })

    startup.begin()
    await settle { startup.phase != .starting }
    XCTAssertEqual(startup.phase, .sessionRestartRequired)
    startup.keepRunning()
    XCTAssertEqual(calls, [])
    XCTAssertEqual(startup.phase, .sessionRestartRequired)

    startup.restart()
    await settle { startup.phase == nil }
    XCTAssertEqual(calls, ["restart", "bind"])
  }

  private func settle(_ condition: () -> Bool) async {
    for _ in 0..<100 {
      if condition() { return }
      try? await Task.sleep(for: .milliseconds(10))
    }
  }

  private struct BindingFailure: LocalizedError {
    var errorDescription: String? { "Storage binding failed." }
  }
}
