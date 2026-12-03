import AppKit
import XCTest

import IbudoStorage

@testable import IbudoAppShell

/// A sleep that returns only after `open()`, so tests never wait on a clock.
private final class SleepGate: @unchecked Sendable {
  private let lock = NSLock()
  private var isOpen = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func sleep(_: Duration) async {
    await withCheckedContinuation { continuation in
      lock.lock()
      if isOpen {
        lock.unlock()
        continuation.resume()
      } else {
        waiters.append(continuation)
        lock.unlock()
      }
    }
  }

  func open() {
    lock.lock()
    isOpen = true
    let pending = waiters
    waiters = []
    lock.unlock()
    pending.forEach { $0.resume() }
  }
}

@MainActor
final class CommandPaletteNumberHintsTests: XCTestCase {
  private func makeHints(delayMilliseconds: Int = 300) -> (CommandPaletteNumberHints, SleepGate) {
    let gate = SleepGate()
    return (
      CommandPaletteNumberHints(delayMilliseconds: delayMilliseconds, sleep: { await gate.sleep($0) }),
      gate
    )
  }

  func testSharedDefaultDelayMatchesConfigDefault() {
    XCTAssertEqual(
      CommandPaletteNumberHints.defaultDelayMilliseconds,
      IbudoConfig.defaults.keymap.paletteNumberHintDelayMilliseconds)
  }

  func testHiddenByDefaultAndWhileCommandIsHeldBeforeTheDelay() {
    let (hints, _) = makeHints()
    XCTAssertFalse(hints.isVisible)
    hints.modifiersChanged(commandOnly: true)
    XCTAssertFalse(hints.isVisible)
  }

  func testShowsAfterCommandIsHeldForTheDelay() async {
    let (hints, gate) = makeHints()
    hints.modifiersChanged(commandOnly: true)
    gate.open()
    await hints.waitForTimerForTesting()
    XCTAssertTrue(hints.isVisible)
  }

  func testReleaseBeforeTheDelayNeverShows() async {
    let (hints, gate) = makeHints()
    hints.modifiersChanged(commandOnly: true)
    hints.modifiersChanged(commandOnly: false)
    gate.open()
    await hints.waitForTimerForTesting()
    XCTAssertFalse(hints.isVisible)
  }

  func testKeyDownBeforeTheDelayNeverShows() async {
    let (hints, gate) = makeHints()
    hints.modifiersChanged(commandOnly: true)
    hints.keyDown()
    gate.open()
    await hints.waitForTimerForTesting()
    XCTAssertFalse(hints.isVisible)
  }

  func testReleaseHidesVisibleHints() async {
    let (hints, gate) = makeHints()
    hints.modifiersChanged(commandOnly: true)
    gate.open()
    await hints.waitForTimerForTesting()
    hints.modifiersChanged(commandOnly: false)
    XCTAssertFalse(hints.isVisible)
  }

  func testKeyDownHidesVisibleHints() async {
    let (hints, gate) = makeHints()
    hints.modifiersChanged(commandOnly: true)
    gate.open()
    await hints.waitForTimerForTesting()
    hints.keyDown()
    XCTAssertFalse(hints.isVisible)
  }

  func testZeroDelayShowsAsSoonAsCommandIsPressed() {
    let (hints, _) = makeHints(delayMilliseconds: 0)
    hints.modifiersChanged(commandOnly: true)
    XCTAssertTrue(hints.isVisible)
  }

  func testOnlyCommandAloneCountsAsCommandOnly() {
    XCTAssertTrue(CommandPaletteModifierMonitor.isCommandOnly([.command]))
    XCTAssertTrue(CommandPaletteModifierMonitor.isCommandOnly([.command, .capsLock]))
    XCTAssertFalse(CommandPaletteModifierMonitor.isCommandOnly([.command, .shift]))
    XCTAssertFalse(CommandPaletteModifierMonitor.isCommandOnly([]))
  }
}
