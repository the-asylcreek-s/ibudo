import Bonsplit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage
import Observation
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapTmuxTests {

















  private static func selectedPaletteRowID(_ runtime: IbudoRuntime) -> String? {
    let rows = runtime.commandPaletteController.results.sections.flatMap(\.rows)
    let index = runtime.commandPaletteController.selectedIndex
    guard rows.indices.contains(index) else {
      return nil
    }
    return rows[index].id
  }
}
private struct TmuxPaletteDispatchCase {
  var query: String
  var rowID: (PaneContentID) -> String
  var commandName: String
  var target: String
  var extraActiveWindowPaneID: String?

  init(
    query: String,
    rowID: @escaping (PaneContentID) -> String,
    commandName: String,
    target: String,
    extraActiveWindowPaneID: String? = nil
  ) {
    self.query = query
    self.rowID = rowID
    self.commandName = commandName
    self.target = target
    self.extraActiveWindowPaneID = extraActiveWindowPaneID
  }
}

private final class TmuxTestClock: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Date

  init(now: Date) {
    value = now
  }

  func now() -> Date {
    lock.lock()
    defer { lock.unlock() }
    return value
  }

  func advance(by interval: TimeInterval) {
    lock.lock()
    value = value.addingTimeInterval(interval)
    lock.unlock()
  }
}

extension RuntimeLaunchBootstrapTests {
  fileprivate static func runtime(
    tmuxCommandRunner: any TmuxCommandRunning,
    tmuxNow: @escaping @MainActor @Sendable () -> Date
  ) throws -> IbudoRuntime {
    try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: migratedDatabase(),
      runtimeTraceRecorder: testTraceRecorder(),
      copyToPasteboard: { _ in },
      tmuxCommandRunner: tmuxCommandRunner,
      tmuxNow: tmuxNow
    )
  }
}
