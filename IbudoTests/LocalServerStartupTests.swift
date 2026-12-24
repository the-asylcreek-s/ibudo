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

  func testOutdatedServerOpensWorkspaceAndShowsNonBlockingNotice() async {
    var bindings = 0
    var restarts = 0
    var invalidations = 0
    let startup = LocalServerStartup(
      ensureRunning: { true },
      restartServer: { restarts += 1 },
      prepareStorage: { bindings += 1 })
    startup.didRestart.append { invalidations += 1 }

    startup.begin()
    await settle { startup.phase == nil }
    XCTAssertNil(startup.phase)
    XCTAssertEqual(bindings, 1)
    XCTAssertEqual(startup.outdatedNotice, .available)

    startup.restartFromOutdatedNotice()
    await settle { startup.outdatedNotice == nil }
    XCTAssertNil(startup.outdatedNotice)
    XCTAssertNil(startup.phase)
    XCTAssertEqual(restarts, 1)
    XCTAssertEqual(invalidations, 1)
  }

  func testWarmProbeOpensWorkspaceBeforeBackgroundOutdatedCheckCompletes() async {
    let checkStarted = expectation(description: "background outdated check started")
    var finishEnsure: CheckedContinuation<Bool, Never>?
    var bindings = 0
    let startup = LocalServerStartup(
      probeRunning: { true },
      ensureRunning: {
        await withCheckedContinuation { continuation in
          finishEnsure = continuation
          checkStarted.fulfill()
        }
      },
      restartServer: {},
      prepareStorage: { bindings += 1 })

    startup.begin()
    await fulfillment(of: [checkStarted], timeout: 1)
    XCTAssertNil(startup.phase)
    XCTAssertNil(startup.outdatedNotice)
    XCTAssertEqual(bindings, 1)

    finishEnsure?.resume(returning: true)
    await settle { startup.outdatedNotice == .available }
    XCTAssertEqual(startup.outdatedNotice, .available)

    startup.dismissOutdatedNotice()
    XCTAssertNil(startup.outdatedNotice)
  }

  func testWarmProbeTransientDisconnectFallsBackToEnsureRunning() async {
    var calls: [String] = []
    let startup = LocalServerStartup(
      probeRunning: {
        calls.append("probe")
        return true
      },
      ensureRunning: {
        calls.append("ensure")
        return false
      },
      restartServer: {},
      prepareStorage: {
        calls.append("bind")
        if calls == ["probe", "bind"] {
          throw ServerServiceError.disconnected
        }
      })

    startup.begin()
    await settle { startup.phase == nil }
    XCTAssertNil(startup.phase)
    XCTAssertNil(startup.outdatedNotice)
    XCTAssertEqual(calls, ["probe", "bind", "ensure", "bind"])
  }

  func testOutdatedNoticeRestartFailureShowsErrorAndAllowsRetry() async {
    var attempts = 0
    let startup = LocalServerStartup(
      ensureRunning: { true },
      restartServer: {
        attempts += 1
        if attempts == 1 { throw ServerServiceError.timeout }
      },
      prepareStorage: {})

    startup.begin()
    await settle { startup.outdatedNotice == .available }

    startup.restartFromOutdatedNotice()
    await settle {
      if case .failed = startup.outdatedNotice { return true }
      return false
    }
    XCTAssertEqual(startup.outdatedNotice, .failed("The local server did not respond in time."))
    XCTAssertNil(startup.phase)

    startup.restartFromOutdatedNotice()
    await settle { startup.outdatedNotice == nil }
    XCTAssertNil(startup.outdatedNotice)
    XCTAssertEqual(attempts, 2)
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
    XCTAssertNil(startup.outdatedNotice)
    XCTAssertEqual(calls, [])

    startup.restart()
    await settle { startup.phase == nil }
    XCTAssertEqual(calls, ["restart", "bind"])
    XCTAssertNil(startup.outdatedNotice)
  }

  func testSynchronousWarmStartClearsPhaseImmediatelyAndRunsBackgroundOutdatedCheck() async {
    let checkStarted = expectation(description: "background outdated check started")
    var finishEnsure: CheckedContinuation<Bool, Never>?
    var readyCalls = 0
    let startup = LocalServerStartup(
      probeRunning: { true },
      ensureRunning: {
        await withCheckedContinuation { continuation in
          finishEnsure = continuation
          checkStarted.fulfill()
        }
      },
      restartServer: {},
      prepareStorage: {
        // Simulates an earlier async begin() that is cancelled when synchronous warm start wins.
        try await Task.sleep(for: .seconds(5))
      })
    startup.didBecomeReady = { readyCalls += 1 }

    startup.begin()
    XCTAssertEqual(startup.phase, .starting)

    startup.completeWarmStartSynchronously()
    XCTAssertNil(startup.phase)
    XCTAssertEqual(readyCalls, 1)

    await fulfillment(of: [checkStarted], timeout: 1)
    XCTAssertNil(startup.phase)
    finishEnsure?.resume(returning: true)
    await settle { startup.outdatedNotice == .available }
    XCTAssertEqual(startup.outdatedNotice, .available)
    XCTAssertEqual(readyCalls, 1)
  }

  func testWarmStartWithPendingWorkWaitsBeforeClearingPhase() async {
    let workStarted = expectation(description: "pending warm work started")
    var finishWork: CheckedContinuation<Void, Never>?
    var readyCalls = 0
    let startup = LocalServerStartup(
      probeRunning: { true },
      ensureRunning: { false },
      restartServer: {},
      prepareStorage: {})
    startup.didBecomeReady = { readyCalls += 1 }

    startup.completeWarmStart(after: Task {
      await withCheckedContinuation { continuation in
        finishWork = continuation
        workStarted.fulfill()
      }
    })
    await fulfillment(of: [workStarted], timeout: 1)
    XCTAssertEqual(startup.phase, .starting)
    XCTAssertEqual(readyCalls, 0)

    finishWork?.resume()
    await settle { startup.phase == nil }
    XCTAssertNil(startup.phase)
    XCTAssertEqual(readyCalls, 1)
  }

  func testRetryAfterSynchronousWarmStartFailureRunsPrepareWorkspace() async {
    var prepareCalls = 0
    var readyCalls = 0
    let startup = LocalServerStartup(
      probeRunning: { true },
      ensureRunning: { false },
      restartServer: {})
    startup.didBecomeReady = { readyCalls += 1 }

    startup.begin(prepareWorkspace: {
      prepareCalls += 1
    })
    startup.failWarmStartSynchronously(BindingFailure())
    XCTAssertEqual(startup.phase, .failed("Storage binding failed."))
    XCTAssertEqual(prepareCalls, 0)

    startup.start()
    await settle { startup.phase == nil }
    XCTAssertNil(startup.phase)
    XCTAssertEqual(prepareCalls, 1)
    XCTAssertEqual(readyCalls, 1)
  }

  func testCancelledBeginBeforeFirstPollSkipsProbeAndEnsure() async {
    var probeCalls = 0
    var ensureCalls = 0
    let startup = LocalServerStartup(
      probeRunning: {
        probeCalls += 1
        return false
      },
      ensureRunning: {
        ensureCalls += 1
        return false
      },
      restartServer: {})

    startup.begin(prepareWorkspace: {})
    startup.failWarmStartSynchronously(BindingFailure())
    for _ in 0..<10 { await Task.yield() }

    XCTAssertEqual(probeCalls, 0)
    XCTAssertEqual(ensureCalls, 0)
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
