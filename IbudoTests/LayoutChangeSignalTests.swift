import XCTest

@MainActor
final class LayoutChangeSignalTests: XCTestCase {
  private final class Flag {
    var isSet = false
  }

  func testAFireWakesAWaiter() async {
    let signal = LayoutChangeSignal()
    let flag = Flag()
    let waiter = Task { @MainActor in
      await signal.wait(timeout: .seconds(30)) { flag.isSet }
    }
    while signal.subscriberCount == 0 { await Task.yield() }
    flag.isSet = true
    signal.fire()
    let arrived = await waiter.value
    XCTAssertTrue(arrived)
    XCTAssertEqual(signal.subscriberCount, 0)
  }

  func testAFireBetweenSubscribingAndTheFirstAwaitIsNotLost() async {
    let signal = LayoutChangeSignal()
    let flag = Flag()
    var checks = 0
    let arrived = await signal.wait(timeout: .seconds(30)) {
      checks += 1
      // The first check runs after subscribing and before the first await; the change lands there.
      if checks == 1 {
        flag.isSet = true
        signal.fire()
        return false
      }
      return flag.isSet
    }
    XCTAssertTrue(arrived)
    XCTAssertEqual(checks, 2)
  }

  func testATimeoutReturnsFalseAndUnsubscribes() async {
    let signal = LayoutChangeSignal()
    let arrived = await signal.wait(timeout: .milliseconds(20)) { false }
    XCTAssertFalse(arrived)
    XCTAssertEqual(signal.subscriberCount, 0)
  }

  func testACancelledWaiterReturnsFalseAndUnsubscribes() async {
    let signal = LayoutChangeSignal()
    let waiter = Task { @MainActor in
      await signal.wait(timeout: .seconds(30)) { false }
    }
    while signal.subscriberCount == 0 { await Task.yield() }
    waiter.cancel()
    let arrived = await waiter.value
    XCTAssertFalse(arrived)
    XCTAssertEqual(signal.subscriberCount, 0)
  }
}
